/*
 * alloc.c — heap chunks, free bins, young regions and thread-local
 * allocation buffers.
 *
 * Managed objects live in mmap chunks. Each object has private allocator
 * metadata immediately before its public NplHeader. A chunk is a sequence of
 * blocks (metadata, then capacity bytes) from its header to chunk->used, so
 * sweep walks each chunk in address order, merges each run of dead and free
 * blocks into one free block, and rebuilds the free bins from those runs.
 * Chunks remain mapped for the process life.
 *
 * Generations: objects allocated since the last collection are young. A
 * minor collection marks from the roots and the remembered set, follows
 * young objects only, and sweeps only the young regions, so its cost follows
 * the nursery, not the heap. Young survivors are promoted in place
 * (NPL_FLAG_OLD); objects never move. A full collection, run when the whole
 * heap reaches the threshold, coalesces every chunk.
 *
 * Thread-local allocation buffers: an ordinary mutator carves one region of
 * a chunk (NPL_TLAB_BYTES, 64 KiB by default) under the heap lock, then
 * bumps a private cursor through it with no lock and no shared counter. The
 * region is appended to the young-region log when it is carved, so the minor
 * sweep walks regions instead of a per-object log. Every buffer is sealed
 * before any chunk walk: at refill, at every collection, and at thread
 * detach. Sealing shrinks the region to its used extent and returns the
 * unused tail to the free bins, which keeps chunk walks whole-block.
 *
 * A mutator that is GC-excluded or blocked in a runtime-managed wait keeps
 * running during a collection, so it never bumps a buffer: it carves and
 * seals a region under the heap lock per allocation, exactly as before
 * buffers existed.
 */

#include "diag.h"
#include "bibop.h"
#include "bibop-boxed.h"
#include "heap.h"
#include "thread.h"
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <errno.h>
#include <string.h>
#ifdef _WIN32
#include "os-win32.h"
#else
#include <unistd.h>
#include <sys/mman.h>
#ifndef MAP_ANONYMOUS
#define MAP_ANONYMOUS MAP_ANON
#endif
#endif

#define NPL_STATIC_ASSERT(name, cond) typedef char npl_sa_##name[(cond) ? 1 : -1]
NPL_STATIC_ASSERT(ctx_tlab_cursor, offsetof(NplThreadContext, tlab_cursor) == 0);
NPL_STATIC_ASSERT(ctx_tlab_limit, offsetof(NplThreadContext, tlab_limit) == 8);
NPL_STATIC_ASSERT(ctx_tlab_chunk, offsetof(NplThreadContext, tlab_chunk) == 16);
NPL_STATIC_ASSERT(ctx_tlab_bytes, offsetof(NplThreadContext, tlab_bytes) == 24);
NPL_STATIC_ASSERT(ctx_tlab_objects, offsetof(NplThreadContext, tlab_objects) == 32);
NPL_STATIC_ASSERT(meta_size, NPL_META_SIZE == 48);
NPL_STATIC_ASSERT(meta_magic, offsetof(NplAllocMeta, magic) == 0);
NPL_STATIC_ASSERT(meta_link, offsetof(NplAllocMeta, link) == 8);
NPL_STATIC_ASSERT(meta_owner, offsetof(NplAllocMeta, owner) == 16);
NPL_STATIC_ASSERT(meta_size_field, offsetof(NplAllocMeta, size) == 24);
NPL_STATIC_ASSERT(meta_capacity, offsetof(NplAllocMeta, capacity) == 32);
NPL_STATIC_ASSERT(meta_marked, offsetof(NplAllocMeta, marked) == 40);
NPL_STATIC_ASSERT(closure_function, offsetof(NplClosure, function) == 8);
NPL_STATIC_ASSERT(closure_env, offsetof(NplClosure, environment) == 16);
NPL_STATIC_ASSERT(closure_arity, offsetof(NplClosure, arity) == 24);
NPL_STATIC_ASSERT(closure_count, offsetof(NplClosure, capture_count) == 32);
NPL_STATIC_ASSERT(closure_direct, offsetof(NplClosure, direct) == 40);
NPL_STATIC_ASSERT(closure_captures, offsetof(NplClosure, captures) == 48);
NPL_STATIC_ASSERT(float_size, sizeof(NplFloat) == 16);

#define CTX npl_ctx()

#ifndef NPL_GC_MIN_THRESHOLD
#define NPL_GC_MIN_THRESHOLD (128u * 1024u * 1024u)
#endif
#ifndef NPL_GC_MAX_HEADROOM_DEFAULT
#define NPL_GC_MAX_HEADROOM_DEFAULT (256u * 1024u * 1024u)
#endif
#ifndef NPL_GC_PROMO_BUDGET_MIN
#define NPL_GC_PROMO_BUDGET_MIN (64u * 1024u * 1024u)
#endif
#define NPL_CHUNK_SIZE (1024u * 1024u)
#ifndef NPL_GC_NURSERY_DEFAULT
#define NPL_GC_NURSERY_DEFAULT (1024u * 1024u)
#endif
#ifndef NPL_TLAB_DEFAULT
#define NPL_TLAB_DEFAULT (64u * 1024u)
#endif
/* A refill accepts a buffer down to this size rather than mapping a new
 * chunk, so a fragmented heap still reuses its 4 KiB..64 KiB holes. */
#define NPL_TLAB_MIN_BYTES (4u * 1024u)

/* ---- process-wide heap state (declared in heap.h) ---- */
NplChunk *g_chunks = NULL;
NplAllocMeta *g_free_bins[NPL_FREE_BIN_COUNT];
uint64_t g_free_bin_mask[NPL_FREE_MASK_WORDS];
NplYoungRegion *g_young_regions = NULL;
size_t g_young_region_count = 0;
size_t g_allocated = 0;
size_t g_threshold = NPL_GC_MIN_THRESHOLD;
size_t g_min_threshold = NPL_GC_MIN_THRESHOLD;
size_t g_max_headroom = NPL_GC_MAX_HEADROOM_DEFAULT;
size_t g_old_promoted_since_full = 0;
int g_gc_requested = 0;
size_t g_chunk_reclaimed_bytes = 0;
size_t g_live_objects = 0;
size_t npl_heap_chunk_count(void)
{
    size_t count = 0;
    for (NplChunk *chunk = g_chunks; chunk; chunk = chunk->next) count++;
    return count;
}

size_t npl_heap_chunk_bytes(void)
{
    size_t bytes = 0;
    for (NplChunk *chunk = g_chunks; chunk; chunk = chunk->next)
        bytes += chunk->map_size;
    return bytes;
}

size_t g_collections = 0;
size_t g_minor_collections = 0;
size_t g_young_bytes = 0;
size_t g_nursery_bytes = NPL_GC_NURSERY_DEFAULT;
/* The configured starting size. Adaptation grows above it to hold the
 * survivor share at about a quarter, but never shrinks below it: a smaller
 * nursery than the user asked for only adds collection frequency. */
size_t g_nursery_floor = NPL_GC_NURSERY_DEFAULT;
int g_nursery_fixed = 0;
int g_gc_running = 0;

typedef struct NplChunkIndexEntry NplChunkIndexEntry;

struct NplChunkIndexEntry {
    NplChunkIndexEntry *next;
    NplChunk *chunk;
};

static NplChunkIndexEntry *g_chunk_index[NPL_CHUNK_INDEX_BUCKETS];
static size_t g_young_region_capacity = 0;
static size_t g_tlab_bytes = NPL_TLAB_DEFAULT;
/* g_runtime_initialized is published only after one-time init COMPLETES;
 * other threads reaching the allocator before then wait in pthread_once.
 * The initializer thread is identified so its own recursive allocations do
 * not deadlock on pthread_once. Access is acquire/release atomic. */
static int g_runtime_initialized = 0;
static pthread_t g_init_thread;
static int g_init_thread_valid = 0;

static size_t align_up(size_t n, size_t alignment)
{
    return (n + alignment - 1) & ~(alignment - 1);
}

size_t npl_os_page_size(void)
{
    static size_t cached = 0;
    size_t v = __atomic_load_n(&cached, __ATOMIC_RELAXED);
    if (v) return v;
#ifdef _WIN32
    v = npl_win32_page_size();
#else
    long p = sysconf(_SC_PAGESIZE);
    v = (p > 0) ? (size_t)p : 4096u;
#endif
    if (v < 4096u) v = 4096u;
    __atomic_store_n(&cached, v, __ATOMIC_RELAXED);
    return v;
}

void npl_heap_fail_internal(const char *message)
{
#ifdef _WIN32
    npl_win32_write_stderr(message, strlen(message));
#else
    ssize_t written = write(STDERR_FILENO, message, strlen(message));
    (void)written;
#endif
    _Exit(1);
}

void npl_runtime_oom_internal(void)
{
    npl_heap_fail_internal("npl runtime: out of memory\n");
}

/* ---- chunks ---- */

static size_t chunk_index_bucket(uintptr_t address)
{
    return (size_t)((address >> NPL_CHUNK_INDEX_SHIFT) &
                     (NPL_CHUNK_INDEX_BUCKETS - 1));
}

static void index_chunk(NplChunk *chunk)
{
    uintptr_t begin = (uintptr_t)chunk;
    uintptr_t end = begin + chunk->map_size - 1;
    uintptr_t first = begin >> NPL_CHUNK_INDEX_SHIFT;
    uintptr_t last = end >> NPL_CHUNK_INDEX_SHIFT;
    for (uintptr_t page = first; page <= last; page++) {
        size_t bucket = chunk_index_bucket(page << NPL_CHUNK_INDEX_SHIFT);
        NplChunkIndexEntry *entry =
            (NplChunkIndexEntry *)malloc(sizeof(NplChunkIndexEntry));
        if (!entry) npl_runtime_oom_internal();
        entry->chunk = chunk;
        entry->next = g_chunk_index[bucket];
        g_chunk_index[bucket] = entry;
    }
}

static NplChunkIndexEntry *chunks_for_address(uintptr_t address)
{
    return g_chunk_index[chunk_index_bucket(address)];
}

static NplChunk *map_chunk(size_t need)
{
    size_t map_size = NPL_CHUNK_SIZE;
    while (map_size < NPL_CHUNK_HEADER + need) map_size += NPL_CHUNK_SIZE;

#ifdef _WIN32
    void *mem = npl_win32_map_chunk(map_size);
    if (!mem) npl_runtime_oom_internal();
#else
    void *mem = mmap(NULL, map_size, PROT_READ | PROT_WRITE,
                     MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (mem == MAP_FAILED) npl_runtime_oom_internal();
#endif

    NPL_DIAG_ADD(chunk_maps, 1);
    NplChunk *chunk = (NplChunk *)mem;
    chunk->next = g_chunks;
    chunk->map_size = map_size;
    chunk->used = NPL_CHUNK_HEADER;
    chunk->live_blocks = 0;
    chunk->decommitted = 0;
    g_chunks = chunk;
    index_chunk(chunk);
    return chunk;
}

NplAllocMeta *npl_heap_find_managed_meta(const void *object)
{
    uintptr_t address = (uintptr_t)object;
    if ((address & (NPL_ALIGN - 1)) != 0) return NULL;
    for (NplChunkIndexEntry *entry = chunks_for_address(address);
         entry; entry = entry->next) {
        NplChunk *chunk = entry->chunk;
        uintptr_t begin = (uintptr_t)chunk;
        uintptr_t end = begin + chunk->used;
        if (address < begin + NPL_META_SIZE || address >= end) continue;
        NplAllocMeta *meta = (NplAllocMeta *)(address - NPL_META_SIZE);
        if (meta->magic == NPL_META_MAGIC_LIVE && npl_meta_object(meta) == object)
            return meta;
    }
    return NULL;
}

int npl_heap_address_in_chunk(uintptr_t address)
{
    for (NplChunkIndexEntry *entry = chunks_for_address(address);
         entry; entry = entry->next) {
        uintptr_t begin = (uintptr_t)entry->chunk;
        if (address >= begin && address < begin + entry->chunk->used)
            return 1;
    }
    return 0;
}

int npl_heap_is_managed_object(const void *object)
{
    return npl_boxed_find_live(object, NULL) != NULL ||
           npl_heap_find_managed_meta(object) != NULL;
}

int npl_heap_address_in_managed(uintptr_t address)
{
    return npl_boxed_address_in_page(address) ||
           npl_heap_address_in_chunk(address);
}

/* ---- free bins ---- */

static size_t free_bin_index(size_t capacity)
{
    size_t units = capacity / NPL_ALIGN;
    if (units == 0) units = 1;
    if (units <= NPL_FREE_EXACT_BINS) return units - 1;
    size_t bin = NPL_FREE_EXACT_BINS;
    size_t lower = (size_t)NPL_FREE_EXACT_BINS * NPL_ALIGN;   /* 2 KiB */
    while (bin + 1 < NPL_FREE_BIN_COUNT && capacity >= lower * 2) {
        lower *= 2;
        bin++;
    }
    return bin;
}

/* The smallest capacity a block in `bin` can have. */
static size_t free_bin_lower_bound(size_t bin)
{
    if (bin < NPL_FREE_EXACT_BINS) return (bin + 1) * NPL_ALIGN;
    size_t lower = (size_t)NPL_FREE_EXACT_BINS * NPL_ALIGN;
    for (size_t i = NPL_FREE_EXACT_BINS; i < bin; i++) lower *= 2;
    return lower;
}

/* One past the largest capacity a block in `bin` can have. */
static size_t free_bin_upper_bound(size_t bin)
{
    if (bin + 1 >= NPL_FREE_BIN_COUNT) return SIZE_MAX;
    return bin < NPL_FREE_EXACT_BINS ? (bin + 2) * NPL_ALIGN
                                     : free_bin_lower_bound(bin) * 2;
}

void npl_heap_add_free_block(NplAllocMeta *meta)
{
    size_t bin = free_bin_index(meta->capacity);
    meta->link.free_next = g_free_bins[bin];
    g_free_bins[bin] = meta;
    g_free_bin_mask[bin / 64] |= UINT64_C(1) << (bin % 64);
}

static unsigned lowest_set_bit(uint64_t word)
{
#if defined(__GNUC__) || defined(__clang__)
    return (unsigned)__builtin_ctzll(word);
#else
    unsigned bit = 0;
    while (!(word & 1)) {
        word >>= 1;
        bit++;
    }
    return bit;
#endif
}

/* The first non-empty bin at or after first, or NPL_FREE_BIN_COUNT. */
static size_t next_free_bin(size_t first)
{
    size_t word = first / 64;
    if (word >= NPL_FREE_MASK_WORDS) return NPL_FREE_BIN_COUNT;
    uint64_t bits = g_free_bin_mask[word] & (~UINT64_C(0) << (first % 64));
    for (;;) {
        if (bits) {
            size_t bin = word * 64 + lowest_set_bit(bits);
            return bin < NPL_FREE_BIN_COUNT ? bin : NPL_FREE_BIN_COUNT;
        }
        if (++word >= NPL_FREE_MASK_WORDS) return NPL_FREE_BIN_COUNT;
        bits = g_free_bin_mask[word];
    }
}

/* First block in bin with capacity >= size, unlinked; NULL when none. */
static NplAllocMeta *take_from_bin(size_t bin, size_t size)
{
    NplAllocMeta **link = &g_free_bins[bin];
    while (*link && (*link)->capacity < size)
        link = &(*link)->link.free_next;
    if (!*link) return NULL;
    NplAllocMeta *meta = *link;
    *link = meta->link.free_next;
    if (!g_free_bins[bin])
        g_free_bin_mask[bin / 64] &= ~(UINT64_C(1) << (bin % 64));
    return meta;
}

/* The largest free block with capacity >= floor, or NULL. Scanning downward
 * over the bin bitmap keeps this O(bins) instead of O(blocks). */
static NplAllocMeta *take_largest_free_block(size_t floor)
{
    size_t steps = 0;
    for (size_t bin = NPL_FREE_BIN_COUNT; bin-- > 0; ) {
        steps++;
        if (free_bin_upper_bound(bin) <= floor) break;  /* all smaller too */
        if (!g_free_bins[bin]) continue;
        NplAllocMeta *meta = take_from_bin(bin, floor);
        if (meta) {
            NPL_DIAG_ADD(free_bin_steps, steps);
            NPL_DIAG_MAX(free_bin_steps_max, steps);
            return meta;
        }
    }
    NPL_DIAG_ADD(free_bin_steps, steps);
    NPL_DIAG_MAX(free_bin_steps_max, steps);
    return NULL;
}

static NplAllocMeta *take_free_block(size_t size)
{
    size_t first = free_bin_index(size);
    /* A log bin holds a capacity range, so blocks in the bin containing
     * `size` may be smaller than `size`. Start one bin up, where every block
     * is guaranteed large enough, and pop the head: no linear walk. The top
     * bin is the exception: free_bin_index already returns it for a request
     * of 1 MiB or more, and there is no bin above it, so skipping would
     * leave every freed block that large unusable and force a fresh chunk on
     * each request. */
    if (first >= NPL_FREE_EXACT_BINS && first + 1 < NPL_FREE_BIN_COUNT)
        first++;
    size_t steps = 0;
    for (size_t bin = next_free_bin(first);
         bin < NPL_FREE_BIN_COUNT; bin = next_free_bin(bin + 1)) {
        steps++;
        NplAllocMeta *meta = take_from_bin(bin, size);
        if (!meta) continue;
        if (meta->capacity >= size + NPL_META_SIZE + NPL_ALIGN) {
            NplAllocMeta *remainder = (NplAllocMeta *)(
                (unsigned char *)meta + NPL_META_SIZE + size);
            memset(remainder, 0, NPL_META_SIZE);
            remainder->magic = NPL_META_MAGIC_FREE;
            remainder->owner = meta->owner;
            remainder->capacity = meta->capacity - size - NPL_META_SIZE;
            npl_heap_add_free_block(remainder);
            meta->capacity = size;
        }
        NPL_DIAG_ADD(free_bin_steps, steps);
        NPL_DIAG_MAX(free_bin_steps_max, steps);
        return meta;
    }
    NPL_DIAG_ADD(free_bin_steps, steps);
    NPL_DIAG_MAX(free_bin_steps_max, steps);
    return NULL;
}

/* ---- regions and thread-local buffers ---- */

typedef struct {
    NplChunk *chunk;
    unsigned char *begin;
    unsigned char *end;
} NplRegion;

/* Carve one region of at least `want` bytes. Heap lock held. The newest
 * chunk's tail keeps new objects contiguous; a free run large enough is
 * reused next, and only then is a chunk mapped. */
static void recommit_chunk_if_needed(NplChunk *chunk)
{
    if (!chunk->decommitted) return;
#ifdef _WIN32
    size_t page_size = npl_os_page_size();
    if (chunk->map_size > page_size) {
        size_t len = (chunk->map_size - page_size) & ~(page_size - 1u);
        if (len > 0 &&
            !npl_win32_recommit((unsigned char *)chunk + page_size, len))
            npl_runtime_oom_internal();
    }
#endif
    chunk->decommitted = 0;
}

static NplChunk *find_empty_chunk_locked(size_t need)
{
    for (NplChunk *chunk = g_chunks; chunk; chunk = chunk->next) {
        if (chunk->live_blocks == 0 && chunk->used == NPL_CHUNK_HEADER &&
            chunk->used + need <= chunk->map_size) {
            recommit_chunk_if_needed(chunk);
            return chunk;
        }
    }
    return NULL;
}

static void carve_region_locked(size_t want, NplRegion *out)
{
    NplChunk *chunk = g_chunks;
    if (chunk && chunk->used + want <= chunk->map_size) {
        recommit_chunk_if_needed(chunk);
        out->chunk = chunk;
        out->begin = (unsigned char *)chunk + chunk->used;
        out->end = out->begin + want;
        chunk->used += want;
        return;
    }
    NplAllocMeta *block = take_free_block(want - NPL_META_SIZE);
    if (block) {
        out->chunk = block->owner;
        out->begin = (unsigned char *)block;
        out->end = out->begin + NPL_META_SIZE + block->capacity;
        return;
    }
    chunk = find_empty_chunk_locked(want);
    if (!chunk) chunk = map_chunk(want);
    out->chunk = chunk;
    out->begin = (unsigned char *)chunk + chunk->used;
    out->end = out->begin + want;
    chunk->used += want;
}

static void record_young_region_locked(const NplRegion *region, size_t *index)
{
    if (g_young_region_count == g_young_region_capacity) {
        size_t capacity = g_young_region_capacity ? g_young_region_capacity * 2
                                                  : 256;
        NplYoungRegion *grown = (NplYoungRegion *)realloc(
            g_young_regions, capacity * sizeof(NplYoungRegion));
        if (!grown) npl_runtime_oom_internal();
        g_young_regions = grown;
        g_young_region_capacity = capacity;
    }
    g_young_regions[g_young_region_count].begin = region->begin;
    g_young_regions[g_young_region_count].end = region->end;
    *index = g_young_region_count++;
}

/* Hand out one live block from the context's buffer. The caller guarantees
 * (limit - cursor) >= NPL_META_SIZE + size. A tail too small to hold a free
 * block's metadata is absorbed into this block, so the buffer always ends on
 * a block boundary. */
static NplAllocMeta *tlab_take(NplThreadContext *context, size_t size,
                               int zero_payload)
{
    unsigned char *cursor = context->tlab_cursor;
    size_t total = NPL_META_SIZE + size;
    size_t left = (size_t)(context->tlab_limit - cursor) - total;
    size_t capacity = size;
    if (left < NPL_META_SIZE) capacity += left;
    context->tlab_cursor = cursor + NPL_META_SIZE + capacity;
    /* Count the payload, which is what the sweep subtracts from
     * g_allocated; counting the block capacity instead drifts by every
     * absorbed tail. */
    context->tlab_bytes += size;
    context->tlab_objects++;
    NplAllocMeta *meta = (NplAllocMeta *)(void *)cursor;
    memset(meta, 0, NPL_META_SIZE);
    meta->capacity = capacity;
    meta->owner = context->tlab_chunk;
    meta->magic = NPL_META_MAGIC_LIVE;
    meta->size = size;
    if (zero_payload) memset(npl_meta_object(meta), 0, capacity);
    return meta;
}

/* Seal the context's buffer and flush its pending counters. Heap lock held.
 * Sealing shrinks the young region to the used extent and returns the unused
 * tail to the free bins, so every later chunk walk sees whole blocks. */
void npl_heap_retire_locked(NplThreadContext *context)
{
    npl_bibop_retire_thread_page(context);
    npl_boxed_retire_thread_pages(context);
    if (context->tlab_cursor) {
        unsigned char *cursor = context->tlab_cursor;
        size_t unused = (size_t)(context->tlab_limit - cursor);
        /* tlab_take absorbs any tail smaller than a metadata block, so
         * `unused` is either zero or at least NPL_META_SIZE. */
        if (unused >= NPL_META_SIZE) {
            NplAllocMeta *rest = (NplAllocMeta *)(void *)cursor;
            memset(rest, 0, NPL_META_SIZE);
            rest->magic = NPL_META_MAGIC_FREE;
            rest->owner = context->tlab_chunk;
            rest->capacity = unused - NPL_META_SIZE;
            npl_heap_add_free_block(rest);
        }
        g_young_regions[context->tlab_region].end = cursor;
        (void)__atomic_fetch_sub(&g_young_bytes, unused, __ATOMIC_RELAXED);
        context->tlab_cursor = NULL;
        context->tlab_limit = NULL;
    }
    if (context->tlab_objects) {
        ((NplChunk *)context->tlab_chunk)->live_blocks += context->tlab_objects;
        (void)__atomic_fetch_add(&g_live_objects, context->tlab_objects,
                                 __ATOMIC_RELAXED);
        (void)__atomic_fetch_add(&g_allocated, context->tlab_bytes,
                                 __ATOMIC_RELAXED);
        context->tlab_objects = 0;
        context->tlab_bytes = 0;
    }
    context->tlab_chunk = NULL;
    context->tlab_region = NPL_TLAB_NONE;
}

static void retire_visitor(NplThreadContext *context, void *data)
{
    (void)data;
    if (context->attached) npl_heap_retire_locked(context);
}

void npl_heap_retire_all_locked(void)
{
    npl_thread_foreach(retire_visitor, NULL);
}

void npl_heap_retire_current(void)
{
    npl_heap_lock();
    npl_heap_retire_locked(CTX);
    npl_heap_unlock();
}

/* Only an ordinary counted mutator may bump its own buffer: a GC-excluded
 * or blocked thread keeps running while the collector sweeps. */
static int tlab_usable(const NplThreadContext *context)
{
    return context->attached && !context->gc_excluded && !context->blocked &&
           !__atomic_load_n(&g_gc_running, __ATOMIC_RELAXED);
}

/* Collection triggers run outside the heap lock. The counter loads are
 * relaxed atomics plus this context's not-yet-flushed bytes, so a stale
 * value only shifts a trigger slightly. */
static void maybe_collect(const NplThreadContext *context, size_t size)
{
    if (__atomic_load_n(&g_gc_running, __ATOMIC_RELAXED)) return;
    size_t allocated = __atomic_load_n(&g_allocated, __ATOMIC_RELAXED) +
                       context->tlab_bytes;
    size_t threshold = __atomic_load_n(&g_threshold, __ATOMIC_RELAXED);
    /* g_young_bytes already counts the whole carved region, so this
     * context's handed-out bytes are part of it, not on top of it. */
    size_t young = __atomic_load_n(&g_young_bytes, __ATOMIC_RELAXED);
    size_t nursery = __atomic_load_n(&g_nursery_bytes, __ATOMIC_RELAXED);
    size_t promoted = __atomic_load_n(&g_old_promoted_since_full,
                                      __ATOMIC_RELAXED);
    size_t promo_budget = allocated / 2u;
    if (promo_budget < NPL_GC_PROMO_BUDGET_MIN)
        promo_budget = NPL_GC_PROMO_BUDGET_MIN;
    if (allocated + size >= threshold || promoted >= promo_budget)
        npl_gc_collect();
    else if (nursery != 0 && young + size >= nursery)
        npl_gc_collect_minor_internal();
}

void npl_gc_maybe_collect_bytes_internal(size_t size)
{
    maybe_collect(CTX, size);
}

/* Carve a region under the heap lock and take one block from it. `keep`
 * leaves the rest of the region as the context's buffer; otherwise the
 * region is sealed again at once, for a thread that must not hold one. */
/* Carve a buffer for `context`. Prefers a full-size region from the newest
 * chunk's tail, then whatever tail is left if it is still worth having, then
 * the largest free block that can serve one, and only then a fresh chunk.
 * Refusing to wait for a full-size region is what keeps a fragmented heap
 * from mapping chunk after chunk. */
static void carve_buffer_locked(size_t total, size_t tlab, NplRegion *out)
{
    /* The floor is the smallest region still worth carving. It must never
     * exceed the configured buffer size: with NPL_TLAB_BYTES set below
     * NPL_TLAB_MIN_BYTES, a floor of NPL_TLAB_MIN_BYTES would accept a tail
     * larger than the buffer the caller asked for, and would search the free
     * bins for a block bigger than anything it can use. */
    size_t min_tlab = tlab < NPL_TLAB_MIN_BYTES ? tlab : NPL_TLAB_MIN_BYTES;
    size_t floor = total > min_tlab ? total : min_tlab;
    NplChunk *chunk = g_chunks;
    if (chunk) {
        size_t room = chunk->map_size - chunk->used;
        if (room >= tlab) {
            recommit_chunk_if_needed(chunk);
            out->chunk = chunk;
            out->begin = (unsigned char *)chunk + chunk->used;
            out->end = out->begin + tlab;
            chunk->used += tlab;
            return;
        }
        if (room >= floor) {
            recommit_chunk_if_needed(chunk);
            out->chunk = chunk;
            out->begin = (unsigned char *)chunk + chunk->used;
            out->end = out->begin + room;
            chunk->used += room;
            return;
        }
    }
    NplAllocMeta *block = take_largest_free_block(floor);
    if (block) {
        out->chunk = block->owner;
        out->begin = (unsigned char *)block;
        size_t capacity = block->capacity;
        if (capacity >= tlab + NPL_META_SIZE + NPL_ALIGN) {
            /* Take a full-size buffer and hand the rest back. */
            NplAllocMeta *rest = (NplAllocMeta *)(
                (unsigned char *)block + NPL_META_SIZE + tlab);
            memset(rest, 0, NPL_META_SIZE);
            rest->magic = NPL_META_MAGIC_FREE;
            rest->owner = block->owner;
            rest->capacity = capacity - tlab - NPL_META_SIZE;
            npl_heap_add_free_block(rest);
            capacity = tlab;
        }
        out->end = out->begin + NPL_META_SIZE + capacity;
        return;
    }
    chunk = find_empty_chunk_locked(tlab);
    if (!chunk) chunk = map_chunk(tlab);
    out->chunk = chunk;
    out->begin = (unsigned char *)chunk + chunk->used;
    out->end = out->begin + tlab;
    chunk->used += tlab;
}

static void *alloc_under_lock(NplThreadContext *context, size_t size, int keep,
                              int zero_payload)
{
    size_t total = NPL_META_SIZE + size;
    size_t tlab = __atomic_load_n(&g_tlab_bytes, __ATOMIC_RELAXED);
    if (!(keep && total < tlab)) {
        /* A dedicated region for a large object, or for a thread that must
         * not hold a buffer. The current buffer is left alone: retiring it
         * here would fragment a working TLAB for no reason. */
        NPL_DIAG_ADD(large_allocations, 1);
        NplRegion region;
        carve_region_locked(total, &region);
        size_t index;
        record_young_region_locked(&region, &index);
        unsigned char *save_cursor = context->tlab_cursor;
        unsigned char *save_limit = context->tlab_limit;
        void *save_chunk = context->tlab_chunk;
        size_t save_region = context->tlab_region;
        size_t save_bytes = context->tlab_bytes;
        size_t save_objects = context->tlab_objects;
        context->tlab_chunk = region.chunk;
        context->tlab_cursor = region.begin;
        context->tlab_limit = region.end;
        context->tlab_region = index;
        context->tlab_bytes = 0;
        context->tlab_objects = 0;
        (void)__atomic_fetch_add(&g_young_bytes,
                                 (size_t)(region.end - region.begin),
                                 __ATOMIC_RELAXED);
        NplAllocMeta *meta = tlab_take(context, size, zero_payload);
        void *object = npl_meta_object(meta);
        npl_heap_retire_locked(context);   /* seals just this region */
        context->tlab_cursor = save_cursor;
        context->tlab_limit = save_limit;
        context->tlab_chunk = save_chunk;
        context->tlab_region = save_region;
        context->tlab_bytes = save_bytes;
        context->tlab_objects = save_objects;
        return object;
    }

    npl_heap_retire_locked(context);
    NPL_DIAG_ADD(tlab_refills, 1);
    NplRegion region;
    carve_buffer_locked(total, tlab, &region);
    record_young_region_locked(&region, &context->tlab_region);
    context->tlab_chunk = region.chunk;
    context->tlab_cursor = region.begin;
    context->tlab_limit = region.end;
    (void)__atomic_fetch_add(&g_young_bytes,
                             (size_t)(region.end - region.begin),
                             __ATOMIC_RELAXED);
    return npl_meta_object(tlab_take(context, size, zero_payload));
}

/* Allocate an object whose constructor writes every field. Skipping the
 * payload clear saves a write of the block on every allocation; it is only
 * correct where no field can stay unset, so the zeroing default stays for
 * everything else. */
void *npl_alloc_object_uninit(size_t size)
{
    if (!__atomic_load_n(&g_runtime_initialized, __ATOMIC_ACQUIRE)) {
        int valid = __atomic_load_n(&g_init_thread_valid, __ATOMIC_ACQUIRE);
        if (!(valid && pthread_equal(g_init_thread, pthread_self())))
            npl_runtime_init();
    }
    npl_safepoint_poll_inline();
    size = align_up(size, NPL_ALIGN);
    if (size <= NPL_BOXED_MAX_BYTES)
        return npl_boxed_alloc(size, 0);
    NplThreadContext *context = npl_ctx();
    if (tlab_usable(context) && context->tlab_cursor &&
        (size_t)(context->tlab_limit - context->tlab_cursor) >=
            NPL_META_SIZE + size)
        return npl_meta_object(tlab_take(context, size, 0));

    int keep = tlab_usable(context);
    maybe_collect(context, size);
    npl_heap_lock();
    void *object = alloc_under_lock(context, size, keep, 0);
    npl_heap_unlock();
    return object;
}

void *npl_alloc_object(size_t size)
{
    if (!__atomic_load_n(&g_runtime_initialized, __ATOMIC_ACQUIRE)) {
        /* The initializer thread may allocate while init is still running;
         * every other thread waits in pthread_once for full initialization. */
        int valid = __atomic_load_n(&g_init_thread_valid, __ATOMIC_ACQUIRE);
        if (!(valid && pthread_equal(g_init_thread, pthread_self())))
            npl_runtime_init();
    }
    /* Poll before touching the heap: the collector waits for mutators to
     * park while holding neither the heap nor the coordinator lock that a
     * poll needs. The inline filter keeps the common case to two loads. */
    npl_safepoint_poll_inline();
    size = align_up(size, NPL_ALIGN);
    if (size <= NPL_BOXED_MAX_BYTES)
        return npl_boxed_alloc(size, 1);
    NplThreadContext *context = npl_ctx();
    if (tlab_usable(context) && context->tlab_cursor &&
        (size_t)(context->tlab_limit - context->tlab_cursor) >=
            NPL_META_SIZE + size)
        return npl_meta_object(tlab_take(context, size, 1));

    int keep = tlab_usable(context);
    maybe_collect(context, size);
    npl_heap_lock();
    void *object = alloc_under_lock(context, size, keep, 1);
    npl_heap_unlock();
    return object;
}

/* A byte count from the environment, or fallback when unset or malformed;
 * zero is accepted only when allow_zero. */
static size_t env_bytes(const char *name, size_t fallback, int allow_zero)
{
    const char *text = getenv(name);
    if (!text || !*text) return fallback;
    char *end = NULL;
    /* strtoull reports overflow only through errno; without this check a value
     * above ULLONG_MAX clamps to ULLONG_MAX, and on a 64-bit target SIZE_MAX
     * equals ULLONG_MAX so the `value > SIZE_MAX` test cannot catch it. */
    errno = 0;
    unsigned long long value = strtoull(text, &end, 10);
    if (errno != 0 || *end != '\0' || (value == 0 && !allow_zero) ||
        value > SIZE_MAX)
        return fallback;
    return (size_t)value;
}

static void runtime_init_once(void)
{
    uintptr_t marker = 0;
    g_init_thread = pthread_self();
    __atomic_store_n(&g_init_thread_valid, 1, __ATOMIC_RELEASE);
    NplThreadContext *context = npl_thread_init_internal(
        (uintptr_t)(void *)&marker + sizeof(marker));
    npl_stack_init_internal(context->stack_bottom);
    /* NPL_GC_THRESHOLD_BYTES: minimum heap size for a full collection;
     * NPL_GC_NURSERY_BYTES: young bytes per minor collection, 0 = none;
     * NPL_TLAB_BYTES: bytes per thread-local buffer, 0 = none. */
    g_min_threshold = env_bytes("NPL_GC_THRESHOLD_BYTES",
                                NPL_GC_MIN_THRESHOLD, 0);
    g_max_headroom = env_bytes("NPL_GC_MAX_HEADROOM",
                               NPL_GC_MAX_HEADROOM_DEFAULT, 1);
    g_nursery_floor = env_bytes("NPL_GC_NURSERY_BYTES",
                                NPL_GC_NURSERY_DEFAULT, 1);
    g_nursery_fixed = env_bytes("NPL_GC_NURSERY_FIXED", 0, 1) == 1;
    __atomic_store_n(&g_nursery_bytes, g_nursery_floor, __ATOMIC_RELAXED);
    __atomic_store_n(&g_tlab_bytes,
                     env_bytes("NPL_TLAB_BYTES", NPL_TLAB_DEFAULT, 1),
                     __ATOMIC_RELAXED);
    __atomic_store_n(&g_threshold, g_min_threshold, __ATOMIC_RELAXED);
    /* The thread's three dynamic-state roots are registered at attach; the
     * control and io/port initializers add the process-wide roots on top. */
    npl_control_init();
    npl_io_init();
    /* A test program bounded itself before it started running anything. */
    npl_test_arm_deadline();
    /* Install the diagnostics the environment asks for (see diag.h). */
    npl_diag_init();
    /* Publish only now: a second thread that skipped the guard in
     * npl_alloc_object must see a fully configured heap and roots. */
    __atomic_store_n(&g_runtime_initialized, 1, __ATOMIC_RELEASE);
}

void npl_runtime_init(void)
{
    /* pthread_once replaces the T1.1 spin: one-time and safe against
     * concurrent entry, with the wait delegated to libc rather than a busy
     * loop. T1.3's coordinator lock is separate from this guard. */
    static pthread_once_t once = PTHREAD_ONCE_INIT;
    pthread_once(&once, runtime_init_once);
}

size_t npl_gc_allocated(void)
{ return __atomic_load_n(&g_allocated, __ATOMIC_RELAXED); }
size_t npl_gc_threshold(void)
{ return __atomic_load_n(&g_threshold, __ATOMIC_RELAXED); }
size_t npl_gc_live_objects(void)
{ return __atomic_load_n(&g_live_objects, __ATOMIC_RELAXED); }
size_t npl_gc_collections(void)
{ return __atomic_load_n(&g_collections, __ATOMIC_RELAXED); }
size_t npl_gc_minor_collections(void)
{ return __atomic_load_n(&g_minor_collections, __ATOMIC_RELAXED); }
size_t npl_gc_promoted_since_full(void)
{ return __atomic_load_n(&g_old_promoted_since_full, __ATOMIC_RELAXED); }
size_t npl_gc_reclaimed_bytes(void)
{
    NplBibopDiagStats bs;
    npl_bibop_diag_stats(&bs);
    return bs.reclaimed_bytes +
           __atomic_load_n(&g_chunk_reclaimed_bytes, __ATOMIC_RELAXED);
}
void npl_gc_hint_idle(void)
{
    if (__atomic_load_n(&g_gc_running, __ATOMIC_RELAXED)) return;
    size_t promoted = __atomic_load_n(&g_old_promoted_since_full,
                                      __ATOMIC_RELAXED);
    if (promoted >= (16u * 1024u * 1024u))
        npl_gc_collect();
}
