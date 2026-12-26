/*
 * heap.h — allocator metadata shared by alloc.c and gc-sweep.c.
 *
 * alloc.c owns the chunks, the free bins, the young-region log and the
 * thread-local allocation buffers. gc-sweep.c owns marking, sweeping and
 * verification. Both need the block metadata layout and the process-wide
 * counters, so those are declared here instead of behind a wider API.
 *
 * Every entry ending in _locked requires the heap lock (npl_heap_lock,
 * coordinator.c). No entry polls a safepoint or takes the coordinator lock:
 * the collector calls them with the world stopped.
 */
#ifndef NPL_HEAP_H
#define NPL_HEAP_H

#include "npl.h"
#include "thread.h"
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#define NPL_ALIGN 16u
#define NPL_CHUNK_SIZE (1024u * 1024u)
#define NPL_CHUNK_INDEX_SHIFT 20
#define NPL_CHUNK_INDEX_BUCKETS 65536
/* Exact bins cover 16 B .. 2 KiB. Everything larger lands in a log bin, so a
 * TLAB-sized request never walks a list of blocks that are all too small:
 * with one overflow bin, every minor collection's survivors fragmented it
 * and each refill scanned the whole list. */
#define NPL_FREE_EXACT_BINS 128
#define NPL_FREE_LOG_BINS 10   /* 2-4K, 4-8K, ... 512K-1M, >= 1M */
#define NPL_FREE_BIN_COUNT (NPL_FREE_EXACT_BINS + NPL_FREE_LOG_BINS)
#define NPL_FREE_MASK_WORDS ((NPL_FREE_BIN_COUNT + 63) / 64)

#define NPL_META_MAGIC_LIVE UINT64_C(0x4e504c4d45544131)
#define NPL_META_MAGIC_FREE UINT64_C(0x4e504c4d45544130)

/* No buffer is attached to a context. */
#define NPL_TLAB_NONE ((size_t)-1)

typedef struct NplChunk NplChunk;
typedef struct NplAllocMeta NplAllocMeta;
typedef struct NplYoungRegion NplYoungRegion;

/* OS virtual memory page size (e.g. 4096 on Linux/x86_64, 16384 on Apple Silicon). */
size_t npl_os_page_size(void);
/* Report a broken heap invariant on stderr and exit. Never returns. */
void npl_heap_fail_internal(const char *message);

struct NplChunk {
    NplChunk *next;
    size_t map_size;
    size_t used;
    size_t live_blocks;
    uint8_t decommitted;
    unsigned char data[];
};

/*
 * Private allocator metadata, immediately before the public NplHeader.
 *
 * The 64-bit magic is what lets find_managed_meta reject the arbitrary
 * interior addresses a conservative stack scan produces, so it stays even
 * though every other field could be narrower.
 *
 * `link` is shared on purpose: a free block sits on a size bin and a live
 * block sits on the mark stack, and find_managed_meta only ever returns a
 * block whose magic says LIVE, so a block is never on both. Folding the two
 * links together takes the record from 56 to 44 bytes, which the 16-byte
 * alignment rounds to 48 instead of 64 -- a quarter of the per-object
 * metadata, and a fifth of the footprint of a 16-byte object.
 *
 * 48 is where this stops. Reaching 32 would mean dropping `owner` and
 * `size` together (either alone lands back on 48 after alignment): `owner`
 * would become a chunk-index lookup on the allocation path, and `size` is
 * what keeps g_allocated from drifting by every tail a buffer absorbs.
 */
struct NplAllocMeta {
    uint64_t magic;
    union {
        NplAllocMeta *free_next;
        NplAllocMeta *mark_next;
    } link;
    NplChunk *owner;
    size_t size;
    size_t capacity;
    uint32_t marked;
};

/* A contiguous run of blocks carved for one thread-local buffer. `end`
 * shrinks to the used cursor when the buffer is sealed, so a region only
 * ever covers whole live blocks and the minor sweep can walk it linearly. */
struct NplYoungRegion {
    unsigned char *begin;
    unsigned char *end;
};

#define NPL_META_SIZE \
    ((sizeof(NplAllocMeta) + NPL_ALIGN - 1) & ~(NPL_ALIGN - 1))

/* The first block of a chunk starts after its aligned header. */
#define NPL_CHUNK_HEADER \
    ((sizeof(NplChunk) + NPL_ALIGN - 1) & ~(NPL_ALIGN - 1))

static inline void *npl_meta_object(NplAllocMeta *meta)
{
    return (unsigned char *)meta + NPL_META_SIZE;
}

/* ---- process-wide heap state, defined in alloc.c ---- */
extern NplChunk *g_chunks;
extern NplAllocMeta *g_free_bins[NPL_FREE_BIN_COUNT];
/* Bit b is set when g_free_bins[b] is non-empty. */
extern uint64_t g_free_bin_mask[NPL_FREE_MASK_WORDS];
extern NplYoungRegion *g_young_regions;
extern size_t g_young_region_count;

extern size_t g_allocated;
extern size_t g_threshold;
extern size_t g_min_threshold;
extern size_t g_max_headroom;
extern size_t g_old_promoted_since_full;
extern int g_gc_requested;
extern size_t g_chunk_reclaimed_bytes;
extern size_t g_live_objects;
extern size_t g_collections;
extern size_t g_minor_collections;
extern size_t g_young_bytes;
extern size_t g_nursery_bytes;
/* The configured starting size, which adaptation never goes below. */
extern size_t g_nursery_floor;
extern int g_nursery_fixed;
extern int g_gc_running;

/* Mapped chunks in the heap. A diagnostic: a workload that frees and
 * reallocates the same large size must not grow this. */
size_t npl_heap_chunk_count(void);
/* Bytes mapped for chunks. Diagnostic. */
size_t npl_heap_chunk_bytes(void);
/* Put a free block on its size bin. Heap lock held. */
void npl_heap_add_free_block(NplAllocMeta *meta);
/* The metadata of a live managed object, or NULL. Allocates nothing. */
NplAllocMeta *npl_heap_find_managed_meta(const void *object);
/* 1 when `address` falls inside a mapped chunk's used extent. */
int npl_heap_address_in_chunk(uintptr_t address);
/* 1 when `object` is a live managed object in either BIBOP size-class pages or chunks. */
int npl_heap_is_managed_object(const void *object);
/* 1 when `address` falls inside any mapped BIBOP size-class page or chunk extent. */
int npl_heap_address_in_managed(uintptr_t address);
/* Seal one context's buffer and flush its pending counters. Heap lock held. */
void npl_heap_retire_locked(NplThreadContext *context);
/* Seal every registered context's buffer. Heap lock held, world stopped. */
void npl_heap_retire_all_locked(void);
/* Seal the calling context's buffer outside a collection. Takes the heap
 * lock; the caller must still be registered so the collector can see it. */
void npl_heap_retire_current(void);

#endif /* NPL_HEAP_H */
