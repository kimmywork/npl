/*
 * arena.c — Unmanaged C-heap bump arena and fixed-size pool allocators.
 *
 * Completely independent of NPL's GC-managed heap: all backing blocks live
 * on the raw OS/C heap (malloc/free) with deterministic lifecycle (reset,
 * mark/rewind, destroy), serving as a building block for a future GC-free
 * subset of NPL.
 */
#include "npl.h"
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

/* ---- Bump Arena (chained unmanaged OS blocks) ---- */

typedef struct NplArenaChunk {
    struct NplArenaChunk *prev;
    size_t capacity;
    size_t used;
    uint8_t *data;
} NplArenaChunk;

typedef struct {
    NplArenaChunk *head;
    size_t default_chunk_size;
    size_t total_used;
    size_t total_capacity;
    int growable;
    int destroyed;
} NplArena;

static size_t align_up(size_t n, size_t align)
{
    return (n + align - 1) & ~(align - 1);
}

static size_t align_offset_for_ptr(const uint8_t *base, size_t used, size_t align)
{
    uintptr_t cur = (uintptr_t)(base + used);
    uintptr_t aligned = (cur + (uintptr_t)(align - 1)) & ~((uintptr_t)(align - 1));
    return used + (size_t)(aligned - cur);
}

static NplArenaChunk *arena_new_chunk(size_t capacity, NplArenaChunk *prev)
{
    NplArenaChunk *chunk = (NplArenaChunk *)malloc(sizeof(NplArenaChunk));
    if (!chunk) return NULL;
    chunk->data = (uint8_t *)calloc(1, capacity);
    if (!chunk->data) {
        free(chunk);
        return NULL;
    }
    chunk->prev = prev;
    chunk->capacity = capacity;
    chunk->used = 0;
    return chunk;
}

static NplArena *require_arena(NplVal val, const char *who)
{
    void *ptr = npl_pointer_address(val, who);
    if (!ptr) npl_primitive_error(who, "null arena pointer", val);
    NplArena *a = (NplArena *)ptr;
    if (a->destroyed) npl_primitive_error(who, "arena already destroyed", val);
    return a;
}

NplVal npl_arena_create(NplVal cap_val, NplVal grow_val)
{
    int64_t cap = npl_ffi_to_int64(cap_val, 16, 1LL << 30, "int64", "make-arena");
    int growable = (grow_val != npl_false());
    NplArena *a = (NplArena *)malloc(sizeof(NplArena));
    if (!a) npl_primitive_error("make-arena", "out of memory", cap_val);
    NplArenaChunk *chunk = arena_new_chunk((size_t)cap, NULL);
    if (!chunk) {
        free(a);
        npl_primitive_error("make-arena", "out of memory", cap_val);
    }
    a->head = chunk;
    a->default_chunk_size = (size_t)cap;
    a->total_used = 0;
    a->total_capacity = (size_t)cap;
    a->growable = growable;
    a->destroyed = 0;
    return npl_pointer(a);
}

NplVal npl_arena_alloc(NplVal arena_val, NplVal size_val, NplVal align_val)
{
    NplArena *a = require_arena(arena_val, "arena-alloc");
    int64_t sz = npl_ffi_to_int64(size_val, 0, 1LL << 30, "int64", "arena-alloc");
    int64_t al = npl_ffi_to_int64(align_val, 1, 4096, "int64", "arena-alloc");
    if ((al & (al - 1)) != 0)
        npl_primitive_error("arena-alloc", "alignment must be a power of 2", align_val);
    size_t size = (size_t)sz;
    size_t align = (size_t)al;

    NplArenaChunk *c = a->head;
    size_t aligned_off = align_offset_for_ptr(c->data, c->used, align);
    if (size > c->capacity || aligned_off > c->capacity - size) {
        if (!a->growable)
            return npl_false();
        size_t need = size + (align - 1);
        size_t next_cap = a->default_chunk_size;
        while (next_cap < need) next_cap *= 2;
        NplArenaChunk *nc = arena_new_chunk(next_cap, c);
        if (!nc) npl_primitive_error("arena-alloc", "out of memory", size_val);
        a->head = nc;
        a->total_capacity += next_cap;
        c = nc;
        aligned_off = align_offset_for_ptr(c->data, c->used, align);
    }
    uint8_t *ptr = c->data + aligned_off;
    size_t delta = (aligned_off + size) - c->used;
    c->used = aligned_off + size;
    a->total_used += delta;
    return npl_pointer(ptr);
}

NplVal npl_arena_mark(NplVal arena_val)
{
    NplArena *a = require_arena(arena_val, "arena-mark");
    NplVal items[3];
    items[0] = npl_pointer(a->head);
    items[1] = npl_ffi_from_int64((int64_t)a->head->used);
    items[2] = npl_ffi_from_int64((int64_t)a->total_used);
    return npl_make_vector(3, items);
}

NplVal npl_arena_rewind(NplVal arena_val, NplVal mark_val)
{
    NplArena *a = require_arena(arena_val, "arena-rewind!");
    if (!npl_is_boxed(mark_val) || npl_header(mark_val)->tag != BOX_VECTOR)
        npl_primitive_error("arena-rewind!", "invalid arena mark", mark_val);
    NplVector *v = (NplVector *)npl_header(mark_val);
    if (v->length != 3)
        npl_primitive_error("arena-rewind!", "invalid arena mark", mark_val);
    NplArenaChunk *target = (NplArenaChunk *)npl_pointer_address(v->data[0], "arena-rewind!");
    size_t saved_used = (size_t)npl_ffi_to_int64(v->data[1], 0, 1LL << 30, "int64", "arena-rewind!");
    size_t saved_total = (size_t)npl_ffi_to_int64(v->data[2], 0, 1LL << 40, "int64", "arena-rewind!");

    /* Phase 1: read-only validation before mutating or freeing any chunk. */
    NplArenaChunk *scan = a->head;
    while (scan && scan != target) {
        scan = scan->prev;
    }
    if (!scan)
        npl_primitive_error("arena-rewind!", "mark does not belong to this arena", mark_val);
    if (saved_used > target->used || saved_used > target->capacity ||
        saved_total > a->total_used)
        npl_primitive_error("arena-rewind!", "invalid mark position", mark_val);

    /* Phase 2: free overflow chunks allocated after the mark and rewind. */
    while (a->head != target) {
        NplArenaChunk *old = a->head;
        a->head = old->prev;
        a->total_capacity -= old->capacity;
        free(old->data);
        free(old);
    }
    if (saved_used < a->head->used)
        memset(a->head->data + saved_used, 0, a->head->used - saved_used);
    a->head->used = saved_used;
    a->total_used = saved_total;
    return npl_unspecified();
}

NplVal npl_arena_reset(NplVal arena_val)
{
    NplArena *a = require_arena(arena_val, "arena-reset!");
    /* Keep the oldest base chunk and release any overflow chunks. */
    while (a->head && a->head->prev) {
        NplArenaChunk *old = a->head;
        a->head = old->prev;
        a->total_capacity -= old->capacity;
        free(old->data);
        free(old);
    }
    if (a->head) {
        memset(a->head->data, 0, a->head->used);
        a->head->used = 0;
    }
    a->total_used = 0;
    return npl_unspecified();
}

NplVal npl_arena_destroy(NplVal arena_val)
{
    void *ptr = npl_pointer_address(arena_val, "arena-destroy!");
    if (!ptr) return npl_unspecified();
    NplArena *a = (NplArena *)ptr;
    if (a->destroyed) return npl_unspecified();
    NplArenaChunk *c = a->head;
    while (c) {
        NplArenaChunk *prev = c->prev;
        free(c->data);
        free(c);
        c = prev;
    }
    a->head = NULL;
    a->total_used = 0;
    a->total_capacity = 0;
    a->destroyed = 1;
    free(a);
    return npl_unspecified();
}

NplVal npl_arena_stats(NplVal arena_val)
{
    NplArena *a = require_arena(arena_val, "arena-stats");
    NplVal items[2];
    items[0] = npl_ffi_from_int64((int64_t)a->total_used);
    items[1] = npl_ffi_from_int64((int64_t)a->total_capacity);
    return npl_make_vector(2, items);
}

/* ---- Direct Unmanaged Typed Accessors ---- */

static uint8_t *require_raw_ptr(NplVal ptr_val, NplVal off_val, int64_t width,
                                int64_t limit, const char *who)
{
    uint8_t *base = (uint8_t *)npl_pointer_address(ptr_val, who);
    if (!base) npl_primitive_error(who, "null unmanaged pointer", ptr_val);
    int64_t off = npl_ffi_to_int64(off_val, 0, limit, "int64", who);
    if (off + width > limit)
        npl_primitive_error(who, "unmanaged slice offset out of bounds", off_val);
    return base + off;
}

NplVal npl_unmanaged_u8_ref(NplVal ptr_val, NplVal off_val, NplVal limit_val)
{
    int64_t lim = npl_ffi_to_int64(limit_val, 0, 1LL << 30, "int64", "arena-u8-ref");
    uint8_t *p = require_raw_ptr(ptr_val, off_val, 1, lim, "arena-u8-ref");
    return npl_fixnum((int64_t)(*p));
}

NplVal npl_unmanaged_u8_set(NplVal ptr_val, NplVal off_val, NplVal limit_val, NplVal val)
{
    int64_t lim = npl_ffi_to_int64(limit_val, 0, 1LL << 30, "int64", "arena-u8-set!");
    int64_t v = npl_ffi_to_int64(val, 0, 255, "uint8", "arena-u8-set!");
    uint8_t *p = require_raw_ptr(ptr_val, off_val, 1, lim, "arena-u8-set!");
    *p = (uint8_t)v;
    return npl_unspecified();
}

NplVal npl_unmanaged_i32_ref(NplVal ptr_val, NplVal off_val, NplVal limit_val)
{
    int64_t lim = npl_ffi_to_int64(limit_val, 0, 1LL << 30, "int64", "arena-i32-ref");
    uint8_t *p = require_raw_ptr(ptr_val, off_val, 4, lim, "arena-i32-ref");
    int32_t v = 0;
    memcpy(&v, p, sizeof(v));
    return npl_fixnum((int64_t)v);
}

NplVal npl_unmanaged_i32_set(NplVal ptr_val, NplVal off_val, NplVal limit_val, NplVal val)
{
    int64_t lim = npl_ffi_to_int64(limit_val, 0, 1LL << 30, "int64", "arena-i32-set!");
    int64_t v64 = npl_ffi_to_int64(val, INT32_MIN, INT32_MAX, "int32", "arena-i32-set!");
    uint8_t *p = require_raw_ptr(ptr_val, off_val, 4, lim, "arena-i32-set!");
    int32_t v = (int32_t)v64;
    memcpy(p, &v, sizeof(v));
    return npl_unspecified();
}

NplVal npl_unmanaged_i64_ref(NplVal ptr_val, NplVal off_val, NplVal limit_val)
{
    int64_t lim = npl_ffi_to_int64(limit_val, 0, 1LL << 30, "int64", "arena-i64-ref");
    uint8_t *p = require_raw_ptr(ptr_val, off_val, 8, lim, "arena-i64-ref");
    int64_t v = 0;
    memcpy(&v, p, sizeof(v));
    return npl_ffi_from_int64(v);
}

NplVal npl_unmanaged_i64_set(NplVal ptr_val, NplVal off_val, NplVal limit_val, NplVal val)
{
    int64_t lim = npl_ffi_to_int64(limit_val, 0, 1LL << 30, "int64", "arena-i64-set!");
    int64_t v = npl_ffi_to_int64(val, INT64_MIN, INT64_MAX, "int64", "arena-i64-set!");
    uint8_t *p = require_raw_ptr(ptr_val, off_val, 8, lim, "arena-i64-set!");
    memcpy(p, &v, sizeof(v));
    return npl_unspecified();
}

NplVal npl_unmanaged_f64_ref(NplVal ptr_val, NplVal off_val, NplVal limit_val)
{
    int64_t lim = npl_ffi_to_int64(limit_val, 0, 1LL << 30, "int64", "arena-f64-ref");
    uint8_t *p = require_raw_ptr(ptr_val, off_val, 8, lim, "arena-f64-ref");
    double v = 0.0;
    memcpy(&v, p, sizeof(v));
    return npl_float(v);
}

NplVal npl_unmanaged_f64_set(NplVal ptr_val, NplVal off_val, NplVal limit_val, NplVal val)
{
    int64_t lim = npl_ffi_to_int64(limit_val, 0, 1LL << 30, "int64", "arena-f64-set!");
    double v = npl_ffi_to_double(val, "arena-f64-set!");
    uint8_t *p = require_raw_ptr(ptr_val, off_val, 8, lim, "arena-f64-set!");
    memcpy(p, &v, sizeof(v));
    return npl_unspecified();
}

NplVal npl_unmanaged_copy_in(NplVal ptr_val, NplVal off_val, NplVal limit_val, NplVal bv_val)
{
    if (!npl_is_boxed(bv_val) || npl_header(bv_val)->tag != BOX_BYTEVECTOR)
        npl_primitive_error("arena-copy-in!", "expected bytevector", bv_val);
    const NplString *bv = (const NplString *)npl_header(bv_val);
    int64_t lim = npl_ffi_to_int64(limit_val, 0, 1LL << 30, "int64", "arena-copy-in!");
    uint8_t *dst = require_raw_ptr(ptr_val, off_val, (int64_t)bv->length, lim, "arena-copy-in!");
    if (bv->length > 0) memcpy(dst, bv->data, bv->length);
    return npl_fixnum((int64_t)bv->length);
}

NplVal npl_unmanaged_copy_out(NplVal ptr_val, NplVal off_val, NplVal limit_val, NplVal len_val)
{
    int64_t lim = npl_ffi_to_int64(limit_val, 0, 1LL << 30, "int64", "arena-copy-out");
    int64_t len = npl_ffi_to_int64(len_val, 0, lim, "int64", "arena-copy-out");
    uint8_t *src = require_raw_ptr(ptr_val, off_val, len, lim, "arena-copy-out");
    return npl_box_bytes_internal((const char *)src, (uint32_t)len, BOX_BYTEVECTOR);
}

/* ---- Fixed-Size Unmanaged Object Pool (O(1) slab free-list + bitmap) ---- */

typedef struct {
    uint8_t *buffer;
    uint8_t *alloc_bitmap;
    void *free_head;
    size_t block_size;
    size_t capacity;
    size_t used;
    int destroyed;
} NplPool;

static void pool_init_freelist(NplPool *p)
{
    p->free_head = NULL;
    for (size_t i = p->capacity; i > 0; i--) {
        uint8_t *slot = p->buffer + (i - 1) * p->block_size;
        memcpy(slot, &p->free_head, sizeof(void *));
        p->free_head = slot;
    }
    memset(p->alloc_bitmap, 0, (p->capacity + 7) / 8);
    p->used = 0;
}

static NplPool *require_pool(NplVal val, const char *who)
{
    void *ptr = npl_pointer_address(val, who);
    if (!ptr) npl_primitive_error(who, "null pool pointer", val);
    NplPool *p = (NplPool *)ptr;
    if (p->destroyed) npl_primitive_error(who, "pool already destroyed", val);
    return p;
}

NplVal npl_pool_create(NplVal bsize_val, NplVal cap_val)
{
    int64_t bs = npl_ffi_to_int64(bsize_val, 1, 1LL << 26, "int64", "make-pool");
    int64_t cap = npl_ffi_to_int64(cap_val, 1, 1LL << 24, "int64", "make-pool");
    size_t block_size = align_up((size_t)bs, sizeof(void *));
    if (block_size < sizeof(void *)) block_size = sizeof(void *);

    NplPool *p = (NplPool *)malloc(sizeof(NplPool));
    if (!p) npl_primitive_error("make-pool", "out of memory", cap_val);
    p->buffer = (uint8_t *)calloc((size_t)cap, block_size);
    if (!p->buffer) {
        free(p);
        npl_primitive_error("make-pool", "out of memory", cap_val);
    }
    p->alloc_bitmap = (uint8_t *)calloc(((size_t)cap + 7) / 8, 1);
    if (!p->alloc_bitmap) {
        free(p->buffer);
        free(p);
        npl_primitive_error("make-pool", "out of memory", cap_val);
    }
    p->block_size = block_size;
    p->capacity = (size_t)cap;
    p->destroyed = 0;
    pool_init_freelist(p);
    return npl_pointer(p);
}

NplVal npl_pool_alloc(NplVal pool_val)
{
    NplPool *p = require_pool(pool_val, "pool-alloc");
    if (!p->free_head) return npl_false();
    uint8_t *slot = (uint8_t *)p->free_head;
    void *next = NULL;
    memcpy(&next, slot, sizeof(void *));
    p->free_head = next;
    memset(slot, 0, p->block_size);
    size_t idx = (size_t)(slot - p->buffer) / p->block_size;
    p->alloc_bitmap[idx >> 3] |= (uint8_t)(1u << (idx & 7));
    p->used++;
    return npl_pointer(slot);
}

NplVal npl_pool_free(NplVal pool_val, NplVal ptr_val)
{
    NplPool *p = require_pool(pool_val, "pool-free!");
    uint8_t *slot = (uint8_t *)npl_pointer_address(ptr_val, "pool-free!");
    if (!slot) npl_primitive_error("pool-free!", "null block pointer", ptr_val);
    uintptr_t base = (uintptr_t)p->buffer;
    uintptr_t end = base + p->capacity * p->block_size;
    uintptr_t addr = (uintptr_t)slot;
    if (addr < base || addr >= end || ((addr - base) % p->block_size) != 0)
        npl_primitive_error("pool-free!", "pointer does not belong to pool", ptr_val);
    size_t idx = (size_t)((addr - base) / p->block_size);
    uint8_t mask = (uint8_t)(1u << (idx & 7));
    if ((p->alloc_bitmap[idx >> 3] & mask) == 0)
        npl_primitive_error("pool-free!", "double free or unallocated pool block", ptr_val);
    p->alloc_bitmap[idx >> 3] &= (uint8_t)~mask;
    memcpy(slot, &p->free_head, sizeof(void *));
    p->free_head = slot;
    p->used--;
    return npl_unspecified();
}

NplVal npl_pool_reset(NplVal pool_val)
{
    NplPool *p = require_pool(pool_val, "pool-reset!");
    memset(p->buffer, 0, p->capacity * p->block_size);
    pool_init_freelist(p);
    return npl_unspecified();
}

NplVal npl_pool_destroy(NplVal pool_val)
{
    void *ptr = npl_pointer_address(pool_val, "pool-destroy!");
    if (!ptr) return npl_unspecified();
    NplPool *p = (NplPool *)ptr;
    if (p->destroyed) return npl_unspecified();
    free(p->buffer);
    free(p->alloc_bitmap);
    p->buffer = NULL;
    p->alloc_bitmap = NULL;
    p->free_head = NULL;
    p->used = 0;
    p->capacity = 0;
    p->destroyed = 1;
    free(p);
    return npl_unspecified();
}

NplVal npl_pool_stats(NplVal pool_val)
{
    NplPool *p = require_pool(pool_val, "pool-stats");
    NplVal items[3];
    items[0] = npl_ffi_from_int64((int64_t)p->used);
    items[1] = npl_ffi_from_int64((int64_t)p->capacity);
    items[2] = npl_ffi_from_int64((int64_t)p->block_size);
    return npl_make_vector(3, items);
}
