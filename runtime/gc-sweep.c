/*
 * gc-sweep.c — marking, sweeping and verification for the stop-the-world
 * collector.
 *
 * alloc.c owns the heap: chunks, free bins, the young-region log and the
 * thread-local allocation buffers. This file owns everything the collector
 * does between npl_gc_begin_internal and the sweep — the mark worklist, the
 * remembered set, the write barriers and the two sweeps. The block metadata
 * layout and the process-wide counters are shared through heap.h.
 *
 * Every entry runs with the world stopped and the heap lock held, except
 * npl_gc_remember_internal and npl_gc_write_barrier_atomic, which take the
 * heap lock themselves, and npl_gc_minor_due_internal, which only reads two
 * counters.
 */

#include "heap.h"
#include "thread-sched.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static NplAllocMeta *g_mark_stack = NULL;
static int g_minor = 0;
static NplHeader **g_remembered = NULL;
static size_t g_remembered_count = 0;
static size_t g_remembered_capacity = 0;
static int g_poison_freed = 0;

int npl_gc_minor_due_internal(void)
{
    size_t nursery = __atomic_load_n(&g_nursery_bytes, __ATOMIC_RELAXED);
    size_t young = __atomic_load_n(&g_young_bytes, __ATOMIC_RELAXED);
    return nursery != 0 && young >= nursery / 2;
}

void npl_gc_begin_internal(int minor)
{
    /* Chunk walks and the young-region sweep need whole blocks: seal every
     * buffer before the first walk. */
    npl_heap_retire_all_locked();
    __atomic_store_n(&g_gc_running, 1, __ATOMIC_RELAXED);
    g_minor = minor;
    g_mark_stack = NULL;
}

void npl_gc_mark_candidate_internal(NplVal value)
{
    if (!npl_is_ptr(value)) return;
    NplAllocMeta *meta = npl_heap_find_managed_meta(npl_header(value));
    if (!meta || meta->marked) return;
    /* A minor collection neither marks nor traces old objects: their young
     * children are reached through the remembered set. */
    if (g_minor && (((NplHeader *)npl_meta_object(meta))->flags & NPL_FLAG_OLD))
        return;
    meta->marked = 1;
    meta->link.mark_next = g_mark_stack;
    g_mark_stack = meta;
}

/* Mark one thread's registered roots. The collector calls this for every
 * context in the process-wide registry, so a collection triggered on one
 * thread still sees every other thread's root stack. */
static void mark_thread_roots(NplThreadContext *context, void *data)
{
    (void)data;
    if (!context->attached) return;
    for (int i = 0; i < context->root_count; i++) {
        if (context->roots[i])
            npl_gc_mark_candidate_internal(*context->roots[i]);
    }
}

void npl_gc_mark_roots_internal(void)
{
    npl_thread_foreach(mark_thread_roots, NULL);
    npl_control_mark_roots();
    npl_virtual_thread_mark_roots();
    npl_pending_thread_mark_roots();
    if (g_minor) {
        npl_symbol_mark_minor_roots();
        for (size_t i = 0; i < g_remembered_count; i++) {
            npl_parameter_extents_prune(g_remembered[i]);
            npl_gc_visit_children_internal(g_remembered[i],
                                           npl_gc_mark_candidate_internal);
        }
    } else {
        npl_symbol_mark_roots();
        npl_keyword_mark_roots();
    }
}

void npl_gc_drain_internal(void)
{
    while (g_mark_stack) {
        NplAllocMeta *meta = g_mark_stack;
        g_mark_stack = meta->link.mark_next;
        npl_parameter_extents_prune((NplHeader *)npl_meta_object(meta));
        npl_gc_visit_children_internal((NplHeader *)npl_meta_object(meta),
                       npl_gc_mark_candidate_internal);
    }
}

/* ---- Generations: remembered set and barrier verification ----
 *
 * An object that survives a collection is old (NPL_FLAG_OLD, set by sweep).
 * npl_gc_write_barrier (npl.h) records an old object that receives a
 * pointer to a young one; the set is empty again after each collection. */

/* The write barrier for compiled code, which stores into a field inline
 * (compiler backend/inline.scm): holder is a tagged heap value. */
void npl_gc_write_barrier_value(NplVal holder, NplVal value)
{
    npl_gc_write_barrier(npl_header(holder), value);
}

/* Caller holds the heap lock. Two mutators can pass an unlocked flag check
 * for the same object; re-check here so it is enqueued at most once. */
static void remember_locked(NplHeader *object)
{
    if (__atomic_load_n(&object->flags, __ATOMIC_RELAXED) &
        NPL_FLAG_REMEMBERED)
        return;
    if (g_remembered_count == g_remembered_capacity) {
        size_t capacity = g_remembered_capacity ? g_remembered_capacity * 2
                                                : 1024;
        NplHeader **grown = (NplHeader **)realloc(
            g_remembered, capacity * sizeof(NplHeader *));
        if (!grown) npl_runtime_oom_internal();
        g_remembered = grown;
        g_remembered_capacity = capacity;
    }
    __atomic_fetch_or(&object->flags, NPL_FLAG_REMEMBERED, __ATOMIC_RELAXED);
    g_remembered[g_remembered_count++] = object;
}

void npl_gc_remember_internal(NplHeader *object)
{
    /* Remembered-set writes are process-wide heap metadata. The lock is
     * only taken on the slow barrier path, never while a poll parks. */
    npl_heap_lock();
    remember_locked(object);
    npl_heap_unlock();
}

/* Multi-writer atomic stores cannot copy the inline barrier's unlocked
 * header-flag precheck: heap generation flags and the remembered set are
 * heap metadata. Take the heap lock and decide under it. The atomic-domain
 * lock (atomic.c) is always held before this one; no path takes them in the
 * other order or polls while either is held. */
void npl_gc_write_barrier_atomic(void *object, NplVal value)
{
    if (!npl_is_ptr(value)) return;
    NplHeader *holder = (NplHeader *)object;
    npl_heap_lock();
    if ((holder->flags & NPL_FLAG_OLD) &&
        !(npl_header(value)->flags & NPL_FLAG_OLD))
        remember_locked(holder);
    npl_heap_unlock();
}

static NplHeader *g_verify_holder = NULL;
static size_t g_verify_missed = 0;
static int g_verify_report = 0;

static void verify_child(NplVal value)
{
    if (!npl_is_ptr(value)) return;
    NplHeader *child = npl_header(value);
    if (!npl_heap_find_managed_meta(child) || (child->flags & NPL_FLAG_OLD))
        return;
    if (g_verify_report && g_verify_missed < 8)
        fprintf(stderr, "npl gc verify: old tag %u holds young tag %u "
                "without a barrier\n", g_verify_holder->tag, child->tag);
    g_verify_missed++;
}

/* Count old, unremembered objects holding a pointer to a young object: each
 * is a store that skipped npl_gc_write_barrier. */
size_t npl_gc_verify_barriers(int report)
{
    npl_heap_retire_all_locked();  /* chunk walks need whole blocks */
    g_verify_missed = 0;
    g_verify_report = report;
    for (NplChunk *chunk = g_chunks; chunk; chunk = chunk->next) {
        unsigned char *cursor = (unsigned char *)chunk + NPL_CHUNK_HEADER;
        unsigned char *end = (unsigned char *)chunk + chunk->used;
        while (cursor < end) {
            NplAllocMeta *meta = (NplAllocMeta *)cursor;
            cursor += NPL_META_SIZE + meta->capacity;
            if (meta->magic != NPL_META_MAGIC_LIVE) continue;
            NplHeader *header = (NplHeader *)npl_meta_object(meta);
            if ((header->flags & (NPL_FLAG_OLD | NPL_FLAG_REMEMBERED)) !=
                NPL_FLAG_OLD)
                continue;
            g_verify_holder = header;
            npl_gc_visit_children_internal(header, verify_child);
        }
    }
    return g_verify_missed;
}

/* Walk one chunk in address order. Unmarked live objects become free; each
 * run of adjacent free blocks merges into its first block, which is binned
 * once the run ends. */
static void sweep_chunk(NplChunk *chunk)
{
    unsigned char *cursor = (unsigned char *)chunk + NPL_CHUNK_HEADER;
    unsigned char *end = (unsigned char *)chunk + chunk->used;
    NplAllocMeta *run = NULL;
    while (cursor < end) {
        NplAllocMeta *meta = (NplAllocMeta *)cursor;
        cursor += NPL_META_SIZE + meta->capacity;
        if (meta->magic == NPL_META_MAGIC_LIVE) {
            if (meta->marked) {
                NplHeader *header = (NplHeader *)npl_meta_object(meta);
                header->flags = (header->flags | NPL_FLAG_OLD) &
                                ~(uint32_t)NPL_FLAG_REMEMBERED;
                meta->marked = 0;
                meta->link.mark_next = NULL;
                if (run) {
                    npl_heap_add_free_block(run);
                    run = NULL;
                }
                continue;
            }
            if (chunk->live_blocks == 0) npl_runtime_oom_internal();
            chunk->live_blocks--;
            (void)__atomic_fetch_sub(&g_allocated, meta->size,
                                     __ATOMIC_RELAXED);
            g_live_objects--;
            /* Poison every freed block, in the full sweep as well as the
             * minor one. A full collection that frees a still-referenced
             * object used to go unnoticed; with this in place the first
             * dangling read fails loudly. */
            if (g_poison_freed)
                memset(npl_meta_object(meta), 0xdb, meta->capacity);
        }
        meta->magic = NPL_META_MAGIC_FREE;
        if (run) {
            run->capacity += NPL_META_SIZE + meta->capacity;
        } else {
            run = meta;
            run->link.mark_next = NULL;
        }
    }
    if (run) npl_heap_add_free_block(run);
}

/* Every survivor is now old: no remembered entries and no young regions. */
static void end_young_generation(void)
{
    for (size_t i = 0; i < g_remembered_count; i++)
        g_remembered[i]->flags &= ~(uint32_t)NPL_FLAG_REMEMBERED;
    g_remembered_count = 0;
    g_young_region_count = 0;
    __atomic_store_n(&g_young_bytes, 0, __ATOMIC_RELAXED);
}

/* Minor sweep over the young regions. A region is one thread-local buffer's
 * used extent, so every block in it is young and the walk is linear in the
 * nursery rather than in the heap. Adjacent dead blocks merge into one free
 * block; `run` survives across region boundaries so two buffers carved back
 * to back still coalesce. */
void npl_gc_sweep_minor_internal(void)
{
    NplAllocMeta *run = NULL;
    for (size_t index = 0; index < g_young_region_count; index++) {
        unsigned char *cursor = g_young_regions[index].begin;
        unsigned char *end = g_young_regions[index].end;
        while (cursor < end) {
            NplAllocMeta *meta = (NplAllocMeta *)(void *)cursor;
            if (meta->magic != NPL_META_MAGIC_LIVE)
                npl_heap_fail_internal("young region holds a non-live block\n");
            cursor += NPL_META_SIZE + meta->capacity;
            NplHeader *header = (NplHeader *)npl_meta_object(meta);
            if (meta->marked) {
                header->flags |= NPL_FLAG_OLD;
                meta->marked = 0;
                meta->link.mark_next = NULL;
                if (run) {
                    npl_heap_add_free_block(run);
                    run = NULL;
                }
                continue;
            }
            NplChunk *owner = meta->owner;
            if (!owner || owner->live_blocks == 0) npl_runtime_oom_internal();
            owner->live_blocks--;
            (void)__atomic_fetch_sub(&g_allocated, meta->size,
                                     __ATOMIC_RELAXED);
            g_live_objects--;
            if (g_poison_freed) memset(header, 0xdb, meta->capacity);
            meta->magic = NPL_META_MAGIC_FREE;
            meta->link.mark_next = NULL;
            if (run && (unsigned char *)run + NPL_META_SIZE + run->capacity ==
                           (unsigned char *)meta) {
                run->capacity += NPL_META_SIZE + meta->capacity;
                continue;
            }
            if (run) npl_heap_add_free_block(run);
            run = meta;
        }
    }
    if (run) npl_heap_add_free_block(run);
    end_young_generation();
    g_minor_collections++;
    g_minor = 0;
    __atomic_store_n(&g_gc_running, 0, __ATOMIC_RELAXED);
}

void npl_gc_set_poison_internal(int enabled) { g_poison_freed = enabled; }

static size_t g_dangling = 0;

static void verify_live_child(NplVal value)
{
    if (!npl_is_ptr(value)) return;
    NplHeader *child = npl_header(value);
    if (npl_heap_find_managed_meta(child) ||
        !npl_heap_address_in_chunk((uintptr_t)child))
        return;
    if (g_dangling < 8)
        fprintf(stderr, "npl gc verify: tag %u holds a freed object\n",
                g_verify_holder->tag);
    g_dangling++;
}

/* After a collection every field of a live object must reach a live object
 * (or memory outside the heap, such as a static literal). */
size_t npl_gc_verify_heap_internal(void)
{
    npl_heap_retire_all_locked();  /* chunk walks need whole blocks */
    g_dangling = 0;
    for (NplChunk *chunk = g_chunks; chunk; chunk = chunk->next) {
        unsigned char *cursor = (unsigned char *)chunk + NPL_CHUNK_HEADER;
        unsigned char *end = (unsigned char *)chunk + chunk->used;
        while (cursor < end) {
            NplAllocMeta *meta = (NplAllocMeta *)cursor;
            cursor += NPL_META_SIZE + meta->capacity;
            if (meta->magic != NPL_META_MAGIC_LIVE) continue;
            g_verify_holder = (NplHeader *)npl_meta_object(meta);
            npl_gc_visit_children_internal(g_verify_holder,
                                           verify_live_child);
        }
    }
    return g_dangling;
}

void npl_gc_sweep_internal(void)
{
    memset(g_free_bins, 0, sizeof(g_free_bins));
    memset(g_free_bin_mask, 0, sizeof(g_free_bin_mask));
    for (NplChunk *chunk = g_chunks; chunk; chunk = chunk->next)
        sweep_chunk(chunk);
    end_young_generation();

    size_t allocated = __atomic_load_n(&g_allocated, __ATOMIC_RELAXED);
    size_t next = allocated * 2;
    if (next < g_min_threshold) next = g_min_threshold;
    __atomic_store_n(&g_threshold, next, __ATOMIC_RELAXED);
    g_collections++;
    __atomic_store_n(&g_gc_running, 0, __ATOMIC_RELAXED);
}
