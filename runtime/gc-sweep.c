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

#include "diag.h"
#include "bibop.h"
#include "bibop-boxed.h"
#include "heap.h"
#include "thread-sched.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifdef _WIN32
#include "os-win32.h"
#else
#include <sys/mman.h>
#include <unistd.h>
#if defined(__APPLE__) || defined(__GLIBC__)
#include <execinfo.h>
#endif
#endif

typedef void (*NplSlotVisitor)(NplVal *slot);
void npl_gc_visit_slots_internal(NplHeader *header, NplSlotVisitor visit_slot);
void npl_gc_forward_handles_internal(void);
void npl_gc_mark_child_internal(NplVal value);

int npl_gc_try_parallel_drain_internal(void);
size_t npl_gc_parallel_mark_threshold_internal(void);
size_t npl_bibop_mark_len_internal(void);
size_t npl_bibop_take_mark_buf_internal(NplPair ***out_buf);

static NplAllocMeta *g_mark_stack = NULL;
static size_t g_mark_stack_count = 0;
static uintptr_t *g_parallel_init_buf = NULL;
static size_t g_parallel_init_cap = 0;
static int g_minor = 0;
/* Entries handed over by a thread that detached with a non-empty set. The
 * collector drains them like any other remembered set. */
static NplHeader **g_orphans = NULL;
static size_t g_orphan_count = 0;
static size_t g_orphan_capacity = 0;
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
    g_mark_stack_count = 0;
    npl_bibop_gc_begin(minor);
    npl_boxed_gc_begin(minor);
}

static void mark_value_internal(NplVal value, int pin)
{
    if (!npl_is_ptr(value)) return;
    if (npl_is_pair(value)) {
        npl_bibop_mark_pair(value, pin);
        return;
    }
    NplHeader *hdr = npl_header(value);
    if (npl_boxed_mark_serial(hdr, g_minor)) return;
    NplAllocMeta *meta = npl_heap_find_managed_meta(hdr);
    if (!meta || meta->marked) return;
    /* A minor collection neither marks nor traces old objects: their young
     * children are reached through the remembered set. */
    if (g_minor && (((NplHeader *)npl_meta_object(meta))->flags & NPL_FLAG_OLD))
        return;
    meta->marked = 1;
    meta->link.mark_next = g_mark_stack;
    g_mark_stack = meta;
    g_mark_stack_count++;
}

void npl_gc_mark_candidate_internal(NplVal value)
{
    mark_value_internal(value, 1);
}

void npl_gc_mark_child_internal(NplVal value)
{
    mark_value_internal(value, 0);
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
            npl_gc_mark_child_internal(*context->roots[i]);
    }
}

static void count_remembered_context(NplThreadContext *context, void *data)
{
    size_t *total = (size_t *)data;
    *total += context->remembered_count;
}

/* Scan one thread's remembered set. The world is stopped, so no mutator can
 * add to it while this runs. */
static void mark_children(NplHeader *object)
{
    npl_gc_visit_children_internal(object, npl_gc_mark_child_internal);
    if (object->tag != BOX_CAPTURED_STACK) return;
    NplCapturedStack *cap = (NplCapturedStack *)object;
    uintptr_t registers = (uintptr_t)&cap->regs;
    npl_gc_mark_heap_words_internal(registers, registers + sizeof(cap->regs));
    if (!npl_is_nil(cap->stack_bv)) {
        NplBytevector *stack = (NplBytevector *)npl_header(cap->stack_bv);
        uintptr_t begin = (uintptr_t)stack->data;
        npl_gc_mark_heap_words_internal(begin, begin + cap->used_bytes);
    }
}

static void mark_remembered_context(NplThreadContext *context, void *data)
{
    (void)data;
    for (size_t i = 0; i < context->remembered_count; i++) {
        NplHeader *object = context->remembered[i];
        npl_parameter_extents_prune(object);
        mark_children(object);
    }
}

static void mark_global_root(NplVal *slot)
{
    npl_gc_mark_child_internal(*slot);
}

void npl_gc_mark_roots_internal(void)
{
    npl_gc_visit_global_roots_internal(mark_global_root);
    npl_thread_foreach(mark_thread_roots, NULL);
    npl_gc_mark_handles_and_pins_internal();
    npl_control_mark_roots();
    npl_virtual_thread_mark_roots();
    npl_pending_thread_mark_roots();
    if (g_minor) {
        if (npl_diag_stats) {
            size_t peak = 0;
            npl_thread_foreach(count_remembered_context, &peak);
            NPL_DIAG_MAX(remembered_peak, peak + g_orphan_count);
        }
        npl_symbol_mark_minor_roots();
        npl_bibop_mark_remembered();
        npl_thread_foreach(mark_remembered_context, NULL);
        for (size_t i = 0; i < g_orphan_count; i++) {
            npl_parameter_extents_prune(g_orphans[i]);
            mark_children(g_orphans[i]);
        }
    } else {
        npl_symbol_mark_roots();
        npl_keyword_mark_roots();
    }
}

int npl_gc_is_minor_internal(void) { return g_minor; }

void npl_gc_pop_initial_work_internal(uintptr_t **out_items, size_t *out_count)
{
    size_t pair_len = npl_bibop_mark_len_internal();
    size_t boxed_len = npl_boxed_mark_len_internal();
    size_t total = g_mark_stack_count + pair_len + boxed_len;
    size_t thresh = npl_gc_parallel_mark_threshold_internal();
    if (total == 0 || (total < thresh && (g_minor || g_live_objects < thresh * 4u))) {
        *out_items = NULL;
        *out_count = 0;
        return;
    }
    if (total > g_parallel_init_cap) {
        size_t cap = g_parallel_init_cap ? g_parallel_init_cap * 2u : 2048u;
        while (cap < total) cap *= 2u;
        uintptr_t *grown =
            (uintptr_t *)realloc(g_parallel_init_buf, cap * sizeof(uintptr_t));
        if (!grown) npl_runtime_oom_internal();
        g_parallel_init_buf = grown;
        g_parallel_init_cap = cap;
    }
    size_t pos = 0;
    while (g_mark_stack) {
        NplAllocMeta *meta = g_mark_stack;
        g_mark_stack = meta->link.mark_next;
        meta->link.mark_next = NULL;
        g_parallel_init_buf[pos++] = (uintptr_t)meta;
    }
    g_mark_stack_count = 0;
    NplPair **pairs = NULL;
    size_t taken = npl_bibop_take_mark_buf_internal(&pairs);
    for (size_t i = 0; i < taken; i++)
        g_parallel_init_buf[pos++] = (uintptr_t)pairs[i] | (uintptr_t)1u;
    NplHeader **bheaders = NULL;
    size_t btaken = npl_boxed_take_mark_buf_internal(&bheaders);
    for (size_t i = 0; i < btaken; i++)
        g_parallel_init_buf[pos++] = (uintptr_t)bheaders[i] | (uintptr_t)2u;
    *out_items = g_parallel_init_buf;
    *out_count = pos;
}

void npl_gc_drain_internal(void)
{
    if (npl_gc_try_parallel_drain_internal())
        return;
    while (g_mark_stack || npl_bibop_drain_step() || npl_boxed_drain_step()) {
        while (g_mark_stack) {
            NplAllocMeta *meta = g_mark_stack;
            g_mark_stack = meta->link.mark_next;
            g_mark_stack_count--;
            npl_parameter_extents_prune((NplHeader *)npl_meta_object(meta));
            mark_children((NplHeader *)npl_meta_object(meta));
        }
    }
}

/* ---- Generations: remembered set and barrier verification ----
 *
 * An object that survives a collection is old (NPL_FLAG_OLD, set by sweep).
 * npl_gc_write_barrier (npl.h) records an old object that receives a
 * pointer to a young one; the set is empty again after each collection. */

/* The write barrier for compiled code, which stores into a field inline
 * (compiler backend/inline.scm): holder is a tagged heap value. */
int npl_gc_is_young_value_internal(NplVal value)
{
    if (!npl_is_ptr(value)) return 0;
    if (npl_is_pair(value)) {
        NplBibopPage *page = npl_bibop_find_page(npl_pair_ptr(value));
        return page && !page->is_old;
    }
    return !(__atomic_load_n(&npl_header(value)->flags, __ATOMIC_RELAXED) &
             (NPL_FLAG_OLD | NPL_FLAG_STATIC));
}

void npl_gc_pair_write_barrier_internal(NplPair *pair, NplVal value)
{
    npl_bibop_pair_write_barrier(pair, value);
}

void npl_gc_write_barrier_value(NplVal holder, NplVal value)
{
    if (npl_is_pair(holder))
        npl_gc_pair_write_barrier(npl_pair_ptr(holder), value);
    else if (npl_is_boxed(holder))
        npl_gc_write_barrier(npl_header(holder), value);
}

/* Lock-free thread-local remembered-set push. Atomically claims the
 * NPL_FLAG_REMEMBERED bit on `object`: only the single winning thread pushes
 * `object` into its own thread-local `context->remembered` array, with zero
 * contention on g_heap_lock. The collector drains every thread's array during
 * STW, and detaching threads hand theirs over under g_heap_lock. */
void npl_gc_remember_internal(NplHeader *object)
{
    if (__atomic_fetch_or(&object->flags, NPL_FLAG_REMEMBERED,
                          __ATOMIC_RELAXED) & NPL_FLAG_REMEMBERED)
        return;
    NplThreadContext *context = npl_ctx();
    if (context->remembered_count == context->remembered_capacity) {
        size_t capacity = context->remembered_capacity
                              ? context->remembered_capacity * 2
                              : 64;
        NplHeader **grown = (NplHeader **)realloc(
            context->remembered, capacity * sizeof(NplHeader *));
        if (!grown) npl_runtime_oom_internal();
        context->remembered = grown;
        context->remembered_capacity = capacity;
    }
    context->remembered[context->remembered_count] = object;
    __atomic_store_n(&context->remembered_count, context->remembered_count + 1,
                     __ATOMIC_RELEASE);
}

/* A detaching thread hands its entries over instead of dropping them: the
 * REMEMBERED flag stays set on those objects, so a later store would skip
 * them and leave a young child unscanned. Caller holds the heap lock. */
void npl_gc_take_remembered_internal(NplHeader **entries, size_t count)
{
    if (count == 0) return;
    if (g_orphan_count + count > g_orphan_capacity) {
        size_t capacity = g_orphan_capacity ? g_orphan_capacity * 2 : 64;
        while (capacity < g_orphan_count + count) capacity *= 2;
        NplHeader **grown = (NplHeader **)realloc(
            g_orphans, capacity * sizeof(NplHeader *));
        if (!grown) npl_runtime_oom_internal();
        g_orphans = grown;
        g_orphan_capacity = capacity;
    }
    memcpy(g_orphans + g_orphan_count, entries,
           count * sizeof(NplHeader *));
    g_orphan_count += count;
}

static void sum_remembered_context(NplThreadContext *context, void *data)
{
    size_t *total = (size_t *)data;
    *total += __atomic_load_n(&context->remembered_count, __ATOMIC_ACQUIRE);
}

size_t npl_gc_remembered_count(void)
{
    size_t total = 0;
    npl_heap_lock();
    npl_thread_foreach(sum_remembered_context, &total);
    total += g_orphan_count;
    npl_heap_unlock();
    return total;
}

/* Multi-writer atomic write barrier: lock-free using atomic flag loads and
 * atomic NPL_FLAG_REMEMBERED claim into the storing thread's local buffer. */
void npl_gc_write_barrier_atomic(void *object, NplVal value)
{
    if (!npl_is_ptr(value)) return;
    NplHeader *holder = (NplHeader *)object;
    uint32_t hflags = npl_header_flags_load(holder);
    if ((hflags & (NPL_FLAG_OLD | NPL_FLAG_REMEMBERED)) == NPL_FLAG_OLD &&
        npl_gc_is_young_value_internal(value))
        npl_gc_remember_internal(holder);
}

static NplHeader *g_verify_holder = NULL;
static size_t g_verify_missed = 0;
static int g_verify_report = 0;

static void verify_child(NplVal value)
{
    if (!npl_is_ptr(value)) return;
    if (npl_is_pair(value)) {
        if (!npl_gc_is_young_value_internal(value)) return;
        if (g_verify_report && g_verify_missed < 8)
            fprintf(stderr, "npl gc verify: old tag %u holds young pair "
                    "without a barrier\n", g_verify_holder->tag);
        g_verify_missed++;
        return;
    }
    NplHeader *child = npl_header(value);
    if (!npl_heap_is_managed_object(child) ||
        (npl_header_flags_load(child) & (NPL_FLAG_OLD | NPL_FLAG_STATIC)))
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
    g_verify_missed += npl_bibop_verify_barriers(report);
    g_verify_missed += npl_boxed_verify_barriers(report);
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
                npl_header_set_flag(header, NPL_FLAG_OLD);
                npl_header_clear_flag(header, NPL_FLAG_REMEMBERED);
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

static void clear_remembered_context(NplThreadContext *context, void *data)
{
    (void)data;
    for (size_t i = 0; i < context->remembered_count; i++)
        npl_header_clear_flag(context->remembered[i], NPL_FLAG_REMEMBERED);
    context->remembered_count = 0;
}

static void forget_remembered_context(NplThreadContext *context, void *data)
{
    (void)data;
    context->remembered_count = 0;
}

/* Every survivor is now old: no remembered entries and no young regions.
 *
 * A minor sweep runs while its entries are still live, so it clears their
 * flags. A full sweep has already released and poisoned the dead objects, so
 * touching ->flags on any entry would write freed memory; sweep_chunk has
 * already cleared REMEMBERED on every survivor, so only the counts have to
 * go. */
static NplHeader **g_keep_rem_buf = NULL;
static size_t g_keep_rem_len = 0;
static size_t g_keep_rem_cap = 0;
static int g_found_young_edge = 0;

static void check_young_edge_child(NplVal v)
{
    if (!g_found_young_edge && npl_is_ptr(v) &&
        npl_gc_is_young_value_internal(v))
        g_found_young_edge = 1;
}

static int scan_raw_words_for_young(uintptr_t begin, uintptr_t end)
{
    if (begin > end) { uintptr_t t = begin; begin = end; end = t; }
    begin = (begin + sizeof(uintptr_t) - 1u) & ~(sizeof(uintptr_t) - 1u);
    for (uintptr_t a = begin; a + sizeof(uintptr_t) <= end; a += sizeof(uintptr_t)) {
        uintptr_t cand;
        memcpy(&cand, (const void *)a, sizeof(cand));
        if (npl_is_pair((NplVal)cand) && npl_gc_is_young_value_internal((NplVal)cand))
            return 1;
    }
    return 0;
}

void npl_gc_keep_remembered_if_young_internal(NplHeader *hdr)
{
    g_found_young_edge = 0;
    npl_gc_visit_children_internal(hdr, check_young_edge_child);
    if (!g_found_young_edge && hdr->tag == BOX_CAPTURED_STACK) {
        NplCapturedStack *cap = (NplCapturedStack *)hdr;
        uintptr_t regs = (uintptr_t)&cap->regs;
        if (scan_raw_words_for_young(regs, regs + sizeof(cap->regs)))
            g_found_young_edge = 1;
        else if (!npl_is_nil(cap->stack_bv)) {
            NplBytevector *stack = (NplBytevector *)npl_header(cap->stack_bv);
            uintptr_t b = (uintptr_t)stack->data;
            if (scan_raw_words_for_young(b, b + cap->used_bytes))
                g_found_young_edge = 1;
        }
    }
    if (!g_found_young_edge) return;
    if (g_keep_rem_len == g_keep_rem_cap) {
        size_t cap = g_keep_rem_cap ? g_keep_rem_cap * 2u : 64u;
        NplHeader **grown =
            (NplHeader **)realloc(g_keep_rem_buf, cap * sizeof(NplHeader *));
        if (!grown) npl_runtime_oom_internal();
        g_keep_rem_buf = grown;
        g_keep_rem_cap = cap;
    }
    g_keep_rem_buf[g_keep_rem_len++] = hdr;
}

static void collect_pinned_rem_context(NplThreadContext *context, void *data)
{
    (void)data;
    for (size_t i = 0; i < context->remembered_count; i++)
        npl_gc_keep_remembered_if_young_internal(context->remembered[i]);
}

static void end_young_generation(int clear_flags)
{
    if (clear_flags) {
        if (npl_bibop_has_pinned_young_internal()) {
            npl_thread_foreach(collect_pinned_rem_context, NULL);
            for (size_t i = 0; i < g_orphan_count; i++)
                npl_gc_keep_remembered_if_young_internal(g_orphans[i]);
        }
        npl_thread_foreach(clear_remembered_context, NULL);
        for (size_t i = 0; i < g_orphan_count; i++)
            npl_header_clear_flag(g_orphans[i], NPL_FLAG_REMEMBERED);
    } else {
        npl_thread_foreach(forget_remembered_context, NULL);
        g_keep_rem_len = 0;
    }
    g_orphan_count = 0;
    g_young_region_count = 0;
    __atomic_store_n(&g_young_bytes, 0, __ATOMIC_RELAXED);
    if (clear_flags && g_keep_rem_len > 0) {
        for (size_t i = 0; i < g_keep_rem_len; i++)
            npl_gc_remember_internal(g_keep_rem_buf[i]);
        g_keep_rem_len = 0;
    }
}

/* Minor sweep over the young regions. A region is one thread-local buffer's
 * used extent, so every block in it is young and the walk is linear in the
 * nursery rather than in the heap. Adjacent dead blocks merge into one free
 * block; `run` survives across region boundaries so two buffers carved back
 * to back still coalesce. */
/* Nursery sizing. A minor collection costs one walk of the nursery, and what
 * it reclaims is the difference between what was allocated and what survived.
 * Keeping the nursery at four times the survivors aims for roughly three
 * quarters garbage per cycle: a much smaller nursery collects too often, a
 * much larger one copies work forward for nothing. The bounds and the factor
 * of two of hysteresis keep it from oscillating between cycles.
 *
 * NPL_GC_NURSERY_BYTES sets the starting point; NPL_GC_NURSERY_FIXED=1
 * disables adaptation for deterministic stress runs. A zero nursery always
 * disables minor collection. */
#define NPL_NURSERY_MIN_BYTES (256u * 1024u)
#define NPL_NURSERY_MAX_BYTES (64u * 1024u * 1024u)

static void adapt_nursery(size_t survivors)
{
    size_t current = __atomic_load_n(&g_nursery_bytes, __ATOMIC_RELAXED);
    if (current == 0 || g_nursery_fixed) return;
    size_t target = survivors > SIZE_MAX / 4 ? SIZE_MAX : survivors * 4;
    size_t floor = __atomic_load_n(&g_nursery_floor, __ATOMIC_RELAXED);
    if (target < floor) target = floor;
    if (target < NPL_NURSERY_MIN_BYTES) target = NPL_NURSERY_MIN_BYTES;
    if (target > NPL_NURSERY_MAX_BYTES) target = NPL_NURSERY_MAX_BYTES;
    if (target > current && target < current * 2) return;
    if (target <= current && current < target * 2) return;
    __atomic_store_n(&g_nursery_bytes, target, __ATOMIC_RELAXED);
}

size_t npl_gc_nursery_bytes(void)
{
    return __atomic_load_n(&g_nursery_bytes, __ATOMIC_RELAXED);
}

static void forward_thread_roots(NplThreadContext *context, void *data)
{
    (void)data;
    if (!context->attached) return;
    for (int i = 0; i < context->root_count; i++) {
        if (context->roots[i])
            npl_bibop_forward_slot(context->roots[i]);
    }
    for (size_t i = 0; i < context->remembered_count; i++) {
        npl_gc_visit_slots_internal(context->remembered[i],
                                    npl_bibop_forward_slot);
    }
}

static void forward_thread_roots_full(NplThreadContext *context, void *data)
{
    (void)data;
    if (!context->attached) return;
    for (int i = 0; i < context->root_count; i++) {
        if (context->roots[i])
            npl_bibop_forward_slot(context->roots[i]);
    }
}

void npl_gc_forward_all_full_slots_internal(void)
{
    npl_gc_visit_global_roots_internal(npl_bibop_forward_slot);
    npl_thread_foreach(forward_thread_roots_full, NULL);
    npl_gc_forward_handles_internal();
    for (NplChunk *chunk = g_chunks; chunk; chunk = chunk->next) {
        if (chunk->decommitted) continue;
        unsigned char *cursor = (unsigned char *)chunk + NPL_CHUNK_HEADER;
        unsigned char *end = (unsigned char *)chunk + chunk->used;
        while (cursor < end) {
            NplAllocMeta *meta = (NplAllocMeta *)(void *)cursor;
            cursor += NPL_META_SIZE + meta->capacity;
            if (meta->magic == NPL_META_MAGIC_LIVE) {
                npl_gc_visit_slots_internal((NplHeader *)npl_meta_object(meta),
                                            npl_bibop_forward_slot);
            }
        }
    }
    npl_boxed_visit_all_live(npl_bibop_forward_slot);
}

void npl_gc_forward_all_slots_internal(void)
{
    npl_gc_visit_global_roots_internal(npl_bibop_forward_slot);
    npl_thread_foreach(forward_thread_roots, NULL);
    npl_gc_forward_handles_internal();
    for (size_t i = 0; i < g_orphan_count; i++) {
        npl_gc_visit_slots_internal(g_orphans[i], npl_bibop_forward_slot);
    }
    for (size_t index = 0; index < g_young_region_count; index++) {
        unsigned char *cursor = g_young_regions[index].begin;
        unsigned char *end = g_young_regions[index].end;
        while (cursor < end) {
            NplAllocMeta *meta = (NplAllocMeta *)(void *)cursor;
            cursor += NPL_META_SIZE + meta->capacity;
            if (meta->magic == NPL_META_MAGIC_LIVE && meta->marked) {
                npl_gc_visit_slots_internal((NplHeader *)npl_meta_object(meta),
                                            npl_bibop_forward_slot);
            }
        }
    }
    npl_boxed_visit_young_survivors(npl_bibop_forward_slot);
}

static const char *magic_hint(uint64_t magic)
{
    if (magic == 0u) return "ZEROED (unretired TLAB tail or decommitted page)";
    if (magic == NPL_META_MAGIC_FREE) return "FREE (double-sweep or overlapping region)";
    if (magic == 0xdbdbdbdbdbdbdbdbULL) return "POISONED (freed memory)";
    return "CORRUPT (possible buffer overflow from preceding block)";
}

static void dump_thread_tlab_state(NplThreadContext *context, void *data)
{
    FILE *out = (FILE *)data;
    fprintf(out,
            "  thread id=%llu attached=%d blocked=%d gc_excluded=%d "
            "tlab=[%p..%p) region=%zu\n",
            (unsigned long long)context->id, context->attached,
            context->blocked, context->gc_excluded,
            (void *)context->tlab_cursor, (void *)context->tlab_limit,
            context->tlab_region);
    if (context->vm_state && context->vm_dump_fn) {
        context->vm_dump_fn(context->vm_state);
    }
}

static void dump_young_region_corruption(size_t index,
                                         unsigned char *begin,
                                         unsigned char *cursor,
                                         unsigned char *end,
                                         NplAllocMeta *meta,
                                         NplAllocMeta *prev_meta)
{
    FILE *out = stderr;
    fprintf(out, "\n=== NPL GC PANIC: young region holds a non-live block ===\n");
    fprintf(out, "region: %zu/%zu [%p .. %p) offset=%zu page_size=%zu\n",
            index, g_young_region_count, (void *)begin, (void *)end,
            (size_t)(cursor - begin), npl_os_page_size());
    fprintf(out, "block:  meta=%p magic=0x%016llx (%s) size=%zu capacity=%zu owner=%p\n",
            (void *)meta, (unsigned long long)meta->magic, magic_hint(meta->magic),
            meta->size, meta->capacity, (void *)meta->owner);
    if (prev_meta) {
        NplHeader *ph = (NplHeader *)npl_meta_object(prev_meta);
        fprintf(out, "prev:   meta=%p magic=0x%016llx size=%zu capacity=%zu tag=%u flags=0x%x\n",
                (void *)prev_meta, (unsigned long long)prev_meta->magic,
                prev_meta->size, prev_meta->capacity,
                (unsigned)ph->tag, (unsigned)ph->flags);
    }
    fprintf(out, "gc:     minor=%zu full=%zu allocated=%zu young_bytes=%zu\n",
            g_minor_collections, g_collections,
            __atomic_load_n(&g_allocated, __ATOMIC_RELAXED),
            __atomic_load_n(&g_young_bytes, __ATOMIC_RELAXED));
    unsigned char *win_start = (cursor >= begin + 32u) ? (cursor - 32u) : begin;
    unsigned char *win_end = (cursor + 32u <= end) ? (cursor + 32u) : end;
    fprintf(out, "bytes around cursor (%p .. %p):", (void *)win_start, (void *)win_end);
    for (unsigned char *p = win_start; p < win_end; p++) {
        if ((size_t)(p - win_start) % 16u == 0u) fprintf(out, "\n  %p:", (void *)p);
        fprintf(out, " %02x", (unsigned)*p);
    }
    fprintf(out, "\nthreads:\n");
    npl_thread_foreach(dump_thread_tlab_state, out);
    fflush(out);
#if !defined(_WIN32) && (defined(__APPLE__) || defined(__GLIBC__))
    void *frames[32];
    int nframes = backtrace(frames, 32);
    if (nframes > 0) {
        fprintf(out, "native backtrace:\n");
        fflush(out);
        backtrace_symbols_fd(frames, nframes, STDERR_FILENO);
    }
#endif
}

void npl_gc_sweep_minor_internal(void)
{
    NplAllocMeta *run = NULL;
    size_t survivors = 0;
    g_keep_rem_len = 0;
    npl_bibop_minor_evacuate_and_sweep(&survivors);
    npl_boxed_sweep_minor(&survivors, g_poison_freed);
    int check_pinned = npl_bibop_has_pinned_young_internal();
    for (size_t index = 0; index < g_young_region_count; index++) {
        unsigned char *begin = g_young_regions[index].begin;
        unsigned char *cursor = begin;
        unsigned char *end = g_young_regions[index].end;
        NplAllocMeta *prev_meta = NULL;
        while (cursor < end) {
            NplAllocMeta *meta = (NplAllocMeta *)(void *)cursor;
            if (meta->magic != NPL_META_MAGIC_LIVE) {
                dump_young_region_corruption(index, begin, cursor, end, meta, prev_meta);
                npl_heap_fail_internal("young region holds a non-live block\n");
            }
            prev_meta = meta;
            cursor += NPL_META_SIZE + meta->capacity;
            NplHeader *header = (NplHeader *)npl_meta_object(meta);
            if (meta->marked) {
                npl_header_set_flag(header, NPL_FLAG_OLD);
                if (check_pinned)
                    npl_gc_keep_remembered_if_young_internal(header);
                meta->marked = 0;
                meta->link.mark_next = NULL;
                survivors += NPL_META_SIZE + meta->capacity;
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
    (void)__atomic_fetch_add(&g_old_promoted_since_full, survivors,
                             __ATOMIC_RELAXED);
    adapt_nursery(survivors);
    end_young_generation(1);
    g_minor_collections++;
    g_minor = 0;
    __atomic_store_n(&g_gc_running, 0, __ATOMIC_RELAXED);
}

void npl_gc_set_poison_internal(int enabled) { g_poison_freed = enabled; }

static size_t g_dangling = 0;

static void verify_live_child(NplVal value)
{
    if (!npl_is_ptr(value)) return;
    if (npl_is_pair(value)) {
        NplPair *p = npl_pair_ptr(value);
        if (npl_bibop_find_live_pair(p, NULL) || npl_bibop_find_page(p) == NULL)
            return;
        if (g_dangling < 8)
            fprintf(stderr, "npl gc verify: tag %u holds a freed pair\n",
                    g_verify_holder->tag);
        g_dangling++;
        return;
    }
    NplHeader *child = npl_header(value);
    if (npl_heap_is_managed_object(child) ||
        !npl_heap_address_in_managed((uintptr_t)child))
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
    g_dangling += npl_bibop_verify_heap(1);
    g_dangling += npl_boxed_verify_heap();
    return g_dangling;
}

#define CHUNK_MAX_WARM_EMPTY 4u

static void decommit_empty_chunk(NplChunk *chunk)
{
    chunk->used = NPL_CHUNK_HEADER;
    size_t page_size = npl_os_page_size();
    if (chunk->decommitted || chunk->map_size <= page_size) return;
    unsigned char *tail = (unsigned char *)chunk + page_size;
    size_t len = (chunk->map_size - page_size) & ~(page_size - 1u);
    if (len == 0) return;
#ifdef _WIN32
    npl_win32_decommit(tail, len);
#elif defined(__APPLE__)
    (void)madvise(tail, len, MADV_FREE);
#else
    (void)madvise(tail, len, MADV_DONTNEED);
#endif
    chunk->decommitted = 1;
    (void)__atomic_fetch_add(&g_chunk_reclaimed_bytes, len, __ATOMIC_RELAXED);
}

void npl_gc_sweep_internal(void)
{
    memset(g_free_bins, 0, sizeof(g_free_bins));
    memset(g_free_bin_mask, 0, sizeof(g_free_bin_mask));
    size_t warm_empty = 0;
    int any_decommitted = 0;
    for (NplChunk *chunk = g_chunks; chunk; chunk = chunk->next) {
        if (chunk->decommitted) continue;
        sweep_chunk(chunk);
        if (chunk->live_blocks == 0 && chunk->used > NPL_CHUNK_HEADER) {
            if (warm_empty < CHUNK_MAX_WARM_EMPTY) {
                warm_empty++;
            } else {
                decommit_empty_chunk(chunk);
                any_decommitted = 1;
            }
        }
    }
    if (any_decommitted) {
        memset(g_free_bins, 0, sizeof(g_free_bins));
        memset(g_free_bin_mask, 0, sizeof(g_free_bin_mask));
        for (NplChunk *chunk = g_chunks; chunk; chunk = chunk->next) {
            if (chunk->decommitted || chunk->used == NPL_CHUNK_HEADER) continue;
            unsigned char *cursor = (unsigned char *)chunk + NPL_CHUNK_HEADER;
            unsigned char *end = (unsigned char *)chunk + chunk->used;
            while (cursor < end) {
                NplAllocMeta *meta = (NplAllocMeta *)cursor;
                cursor += NPL_META_SIZE + meta->capacity;
                if (meta->magic == NPL_META_MAGIC_FREE)
                    npl_heap_add_free_block(meta);
            }
        }
    }
    npl_bibop_full_sweep();
    npl_boxed_sweep_full(g_poison_freed);
    end_young_generation(0);

    size_t allocated = __atomic_load_n(&g_allocated, __ATOMIC_RELAXED);
    size_t next = allocated * 2;
    if (g_max_headroom > 0 && allocated <= SIZE_MAX - g_max_headroom &&
        allocated + g_max_headroom < next)
        next = allocated + g_max_headroom;
    if (next < g_min_threshold) next = g_min_threshold;
    __atomic_store_n(&g_threshold, next, __ATOMIC_RELAXED);
    __atomic_store_n(&g_old_promoted_since_full, 0, __ATOMIC_RELAXED);
    __atomic_store_n(&g_gc_requested, 0, __ATOMIC_RELAXED);
    g_collections++;
    __atomic_store_n(&g_gc_running, 0, __ATOMIC_RELAXED);
}
