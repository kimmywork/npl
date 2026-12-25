/*
 * bibop.c — 64 KiB aligned BIBOP pages for 16-byte headerless NplPair cells
 * and mostly-copying nursery collection.
 */

#include "bibop.h"
#include "bibop-boxed.h"
#include "diag.h"
#include "heap.h"
#include "thread.h"
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifdef _WIN32
#include "os-win32.h"
#else
#include <sys/mman.h>
#ifndef MAP_ANONYMOUS
#define MAP_ANONYMOUS MAP_ANON
#endif
#endif

#define NPL_STATIC_ASSERT(name, cond) typedef char npl_sa_##name[(cond) ? 1 : -1]
NPL_STATIC_ASSERT(bibop_is_old, offsetof(NplBibopPage, is_old) == 8);
NPL_STATIC_ASSERT(bibop_live_count, offsetof(NplBibopPage, live_count) == 10);
NPL_STATIC_ASSERT(bibop_bump_idx, offsetof(NplBibopPage, bump_idx) == 12);
NPL_STATIC_ASSERT(bibop_alloc_bits, offsetof(NplBibopPage, alloc_bits) == 40);
NPL_STATIC_ASSERT(bibop_literal_bits, offsetof(NplBibopPage, literal_bits) == 1576);
NPL_STATIC_ASSERT(ctx_bibop_page, offsetof(NplThreadContext, bibop_page) == 40);

#define BIBOP_SUPERBLOCK_PAGES 16u
#define BIBOP_SUPERBLOCK_BYTES (BIBOP_SUPERBLOCK_PAGES * NPL_BIBOP_PAGE_SIZE)

/* Forward hooks implemented in gc-sweep.c / alloc.c. */
void npl_gc_mark_child_internal(NplVal value);
void npl_gc_forward_all_slots_internal(void);
void npl_gc_forward_all_full_slots_internal(void);
void npl_gc_maybe_collect_bytes_internal(size_t size);

static NplBibopPage *g_bibop_pages = NULL;
static NplBibopPage *g_bibop_free_pages = NULL;
static NplBibopPage *g_bibop_old_avail_pages = NULL;
static NplBibopPage *g_bibop_locked_young_page = NULL;
static NplBibopPage *g_bibop_young_pages = NULL;
static NplBibopPage *g_bibop_rem_pages = NULL;
static size_t g_bibop_mapped_pages = 0;
static size_t g_bibop_reclaimed_bytes = 0;

/* Keep up to 4 MiB (64 x 64 KiB) of free BIBOP pages committed for fast
 * reuse; decommit excess free pages' bodies past the OS page containing the
 * header back to the OS on full sweep so long-running processes release
 * physical memory safely on both 4 KiB and 16 KiB (Apple Silicon) hosts. */
#define BIBOP_MAX_WARM_FREE_PAGES 64u

static void bibop_decommit_page_tail(NplBibopPage *page)
{
    if (page->decommitted) return;
    size_t page_size = npl_os_page_size();
    if (NPL_BIBOP_PAGE_SIZE <= page_size) return;
    unsigned char *tail = (unsigned char *)page + page_size;
    size_t len = (NPL_BIBOP_PAGE_SIZE - page_size) & ~(page_size - 1u);
    if (len == 0) return;
#ifdef _WIN32
    npl_win32_decommit(tail, len);
#elif defined(__APPLE__)
    (void)madvise(tail, len, MADV_FREE);
#else
    (void)madvise(tail, len, MADV_DONTNEED);
#endif
    page->decommitted = 1;
    (void)__atomic_fetch_add(&g_bibop_reclaimed_bytes, len, __ATOMIC_RELAXED);
}

static void bibop_recommit_page_tail(NplBibopPage *page)
{
    if (!page->decommitted) return;
#ifdef _WIN32
    size_t page_size = npl_os_page_size();
    if (NPL_BIBOP_PAGE_SIZE > page_size) {
        unsigned char *tail = (unsigned char *)page + page_size;
        size_t len = (NPL_BIBOP_PAGE_SIZE - page_size) & ~(page_size - 1u);
        if (len > 0 && !npl_win32_recommit(tail, len))
            npl_runtime_oom_internal();
    }
#endif
    page->decommitted = 0;
}

/* Writers hold the heap lock. Readers may still be probing an older table
 * after publication, including on GC-excluded threads. Keep generations for
 * the lifetime of the registered pages. Doubling bounds all retired slots
 * together to fewer than the current capacity. */
typedef struct PageTable {
    struct PageTable *previous;
    size_t capacity;
    uintptr_t slots[];
} PageTable;

static PageTable *g_page_table;
static size_t g_page_table_len = 0;

/* Mark stack and evacuation buffer (used only during STW). */
static NplPair **g_pair_mark_buf = NULL;
static size_t g_pair_mark_len = 0;
static size_t g_pair_mark_cap = 0;

static NplPair **g_evac_buf = NULL;
static size_t g_evac_len = 0;
static size_t g_evac_cap = 0;

static int g_bibop_minor = 0;
static int g_bibop_had_pinned_young = 0;
uint32_t npl_bibop_move_epoch = 1;

int npl_bibop_has_pinned_young_internal(void)
{
    return g_bibop_had_pinned_young;
}

static void reclaim_retired_page_tables(void)
{
    PageTable *cur = g_page_table;
    if (!cur || !cur->previous || !cur->previous->previous) return;
    PageTable *stale = cur->previous->previous;
    cur->previous->previous = NULL;
    while (stale) {
        PageTable *next = stale->previous;
        free(stale);
        stale = next;
    }
}

static inline size_t page_hash(uintptr_t base)
{
    uint64_t x = (uint64_t)(base >> NPL_BIBOP_PAGE_SHIFT);
    x ^= x >> 33;
    x *= UINT64_C(0xff51afd7ed558ccd);
    x ^= x >> 33;
    return (size_t)x;
}

/* Slots only transition from empty to a permanent page address. The heap
 * lock serializes insertions, so the first empty slot belongs to the writer. */
static void insert_page(PageTable *table, uintptr_t base)
{
    size_t mask = table->capacity - 1u;
    size_t slot = page_hash(base) & mask;
    while (table->slots[slot]) slot = (slot + 1u) & mask;
    __atomic_store_n(&table->slots[slot], base, __ATOMIC_RELEASE);
}

static PageTable *page_table_grow(PageTable *old)
{
    size_t cap = old ? old->capacity * 2u : 1024u;
    PageTable *next = calloc(1, sizeof(*next) + cap * sizeof(uintptr_t));
    if (!next) npl_runtime_oom_internal();
    next->capacity = cap;
    next->previous = old;
    if (old) {
        for (size_t i = 0; i < old->capacity; i++) {
            uintptr_t entry = old->slots[i];
            if (entry) insert_page(next, entry);
        }
    }
    __atomic_store_n(&g_page_table, next, __ATOMIC_RELEASE);
    return next;
}

static void page_table_insert(uintptr_t base)
{
    PageTable *table = g_page_table;
    if (!table || (g_page_table_len + 1u) * 2u >= table->capacity)
        table = page_table_grow(table);
    insert_page(table, base);
    g_page_table_len++; /* map_superblock_locked registers each page once */
}

NplBibopPage *npl_bibop_find_page(const void *ptr)
{
    if (!ptr || (((uintptr_t)ptr & 0xfu) != 0)) return NULL;
    uintptr_t base = (uintptr_t)ptr & NPL_BIBOP_PAGE_MASK;
    PageTable *table = __atomic_load_n(&g_page_table, __ATOMIC_ACQUIRE);
    if (!table || !base) return NULL;
    size_t mask = table->capacity - 1u;
    size_t slot = page_hash(base) & mask;
    for (;;) {
        uintptr_t entry = __atomic_load_n(&table->slots[slot], __ATOMIC_ACQUIRE);
        if (!entry) return NULL;
        if (entry == base) return (NplBibopPage *)base;
        slot = (slot + 1u) & mask;
    }
}

NplBibopPage *npl_bibop_find_live_pair(const void *ptr, uint16_t *out_idx)
{
    NplBibopPage *page = npl_bibop_find_page(ptr);
    if (!page) return NULL;
    uint16_t idx = npl_bibop_slot_index(ptr);
    if (idx < NPL_BIBOP_FIRST_SLOT || idx >= page->bump_idx) return NULL;
    if (!npl_bibop_bit_test(page->alloc_bits, idx)) return NULL;
    if (out_idx) *out_idx = idx;
    return page;
}

static void init_page_fields(NplBibopPage *page, uint8_t is_old)
{
    memset(page, 0, sizeof(*page));
    page->magic = NPL_BIBOP_MAGIC;
    page->is_old = is_old;
    page->bump_idx = NPL_BIBOP_FIRST_SLOT;
    page->free_head = NPL_BIBOP_NONE;
}

static void map_superblock_locked(void)
{
#ifdef _WIN32
    void *raw = npl_win32_map_aligned(BIBOP_SUPERBLOCK_BYTES, NPL_BIBOP_PAGE_SIZE);
    if (!raw) npl_runtime_oom_internal();
    uintptr_t aligned = (uintptr_t)raw;
    for (size_t i = 0; i < BIBOP_SUPERBLOCK_PAGES; i++) {
        NplBibopPage *page =
            (NplBibopPage *)(aligned + i * NPL_BIBOP_PAGE_SIZE);
        init_page_fields(page, 0);
        page->next = __atomic_load_n(&g_bibop_pages, __ATOMIC_RELAXED);
        __atomic_store_n(&g_bibop_pages, page, __ATOMIC_RELEASE);
        page->avail_next = g_bibop_free_pages;
        g_bibop_free_pages = page;
        page_table_insert((uintptr_t)page);
    }
    __atomic_add_fetch(&g_bibop_mapped_pages, BIBOP_SUPERBLOCK_PAGES, __ATOMIC_RELAXED);
#else
    size_t total = BIBOP_SUPERBLOCK_BYTES + NPL_BIBOP_PAGE_SIZE;
    void *raw = mmap(NULL, total, PROT_READ | PROT_WRITE,
                     MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (raw == MAP_FAILED) npl_runtime_oom_internal();
    uintptr_t raw_addr = (uintptr_t)raw;
    uintptr_t aligned = (raw_addr + NPL_BIBOP_PAGE_SIZE - 1u) & NPL_BIBOP_PAGE_MASK;
    size_t prefix = (size_t)(aligned - raw_addr);
    size_t suffix = total - prefix - BIBOP_SUPERBLOCK_BYTES;
    if (prefix > 0) munmap(raw, prefix);
    if (suffix > 0) munmap((void *)(aligned + BIBOP_SUPERBLOCK_BYTES), suffix);
    for (size_t i = 0; i < BIBOP_SUPERBLOCK_PAGES; i++) {
        NplBibopPage *page =
            (NplBibopPage *)(aligned + i * NPL_BIBOP_PAGE_SIZE);
        init_page_fields(page, 0);
        page->next = __atomic_load_n(&g_bibop_pages, __ATOMIC_RELAXED);
        __atomic_store_n(&g_bibop_pages, page, __ATOMIC_RELEASE);
        page->avail_next = g_bibop_free_pages;
        g_bibop_free_pages = page;
        page_table_insert((uintptr_t)page);
    }
    __atomic_add_fetch(&g_bibop_mapped_pages, BIBOP_SUPERBLOCK_PAGES, __ATOMIC_RELAXED);
#endif
}

static NplBibopPage *take_free_page_locked(uint8_t is_old)
{
    if (!g_bibop_free_pages) map_superblock_locked();
    NplBibopPage *page = g_bibop_free_pages;
    g_bibop_free_pages = page->avail_next;
    page->avail_next = NULL;
    bibop_recommit_page_tail(page);
    page->is_old = is_old;
    page->has_pinned = 0;
    page->live_count = 0;
    page->accounted_live = 0;
    page->bump_idx = NPL_BIBOP_FIRST_SLOT;
    page->free_head = NPL_BIBOP_NONE;
    page->in_rem_list = 0;
    page->rem_next = NULL;
    if (!is_old) {
        page->young_next = g_bibop_young_pages;
        g_bibop_young_pages = page;
    } else {
        page->young_next = NULL;
    }
    return page;
}

static void flush_page_counters(NplBibopPage *page)
{
    if (!page || page->live_count <= page->accounted_live) return;
    uint16_t delta = (uint16_t)(page->live_count - page->accounted_live);
    page->accounted_live = page->live_count;
    (void)__atomic_fetch_add(&g_live_objects, delta, __ATOMIC_RELAXED);
    (void)__atomic_fetch_add(&g_allocated, (size_t)delta * sizeof(NplPair),
                             __ATOMIC_RELAXED);
}

void npl_bibop_retire_thread_page(NplThreadContext *ctx)
{
    NplBibopPage *page = (NplBibopPage *)ctx->bibop_page;
    if (!page) return;
    uint16_t unused = (uint16_t)(NPL_BIBOP_SLOTS - page->bump_idx);
    if (unused > 0) {
        (void)__atomic_fetch_sub(&g_young_bytes,
                                 (size_t)unused * sizeof(NplPair),
                                 __ATOMIC_RELAXED);
    }
    /* Return partially-used young page? Keep bump_idx as-is so sweep walks it;
     * if it still has free bump slots, just clear ctx->bibop_page. */
    ctx->bibop_page = NULL;
    flush_page_counters(page);
}

static NplPair *alloc_from_page(NplBibopPage *page)
{
    if (page->free_head != NPL_BIBOP_NONE) {
        uint16_t idx = page->free_head;
        NplPair *p = npl_bibop_slot_ptr(page, idx);
        page->free_head = (uint16_t)p->car;
        npl_bibop_bit_set(page->alloc_bits, idx);
        page->live_count++;
        return p;
    }
    if (page->bump_idx < NPL_BIBOP_SLOTS) {
        uint16_t idx = page->bump_idx++;
        npl_bibop_bit_set(page->alloc_bits, idx);
        page->live_count++;
        return npl_bibop_slot_ptr(page, idx);
    }
    return NULL;
}

static NplPair *bibop_alloc_old_pair_locked(void)
{
    while (g_bibop_old_avail_pages) {
        NplBibopPage *page = g_bibop_old_avail_pages;
        NplPair *p = alloc_from_page(page);
        if (p) {
            page->accounted_live = page->live_count;
            (void)__atomic_fetch_add(&g_live_objects, 1u, __ATOMIC_RELAXED);
            (void)__atomic_fetch_add(&g_allocated, sizeof(NplPair),
                                     __ATOMIC_RELAXED);
            return p;
        }
        g_bibop_old_avail_pages = page->avail_next;
        page->avail_next = NULL;
    }
    NplBibopPage *page = take_free_page_locked(1);
    page->avail_next = g_bibop_old_avail_pages;
    g_bibop_old_avail_pages = page;
    NplPair *p = alloc_from_page(page);
    page->accounted_live = page->live_count;
    (void)__atomic_fetch_add(&g_live_objects, 1u, __ATOMIC_RELAXED);
    (void)__atomic_fetch_add(&g_allocated, sizeof(NplPair), __ATOMIC_RELAXED);
    return p;
}

NplPair *npl_bibop_alloc_pair(void)
{
    NplThreadContext *ctx = npl_ctx();
    int usable = !ctx->gc_excluded && !ctx->blocked &&
                 !__atomic_load_n(&g_gc_running, __ATOMIC_RELAXED);
    if (usable) {
        NplBibopPage *page = (NplBibopPage *)ctx->bibop_page;
        if (page && page->bump_idx < NPL_BIBOP_SLOTS) {
            uint16_t idx = page->bump_idx++;
            npl_bibop_bit_set(page->alloc_bits, idx);
            page->live_count++;
            return npl_bibop_slot_ptr(page, idx);
        }
        npl_gc_maybe_collect_bytes_internal(sizeof(NplPair));
    }

    npl_heap_lock();
    usable = !ctx->gc_excluded && !ctx->blocked &&
             !__atomic_load_n(&g_gc_running, __ATOMIC_RELAXED);
    if (usable) {
        npl_bibop_retire_thread_page(ctx);
        NplBibopPage *page = take_free_page_locked(0);
        size_t cap_bytes =
            (size_t)(NPL_BIBOP_SLOTS - NPL_BIBOP_FIRST_SLOT) * sizeof(NplPair);
        (void)__atomic_fetch_add(&g_young_bytes, cap_bytes, __ATOMIC_RELAXED);
        ctx->bibop_page = page;
        uint16_t idx = page->bump_idx++;
        npl_bibop_bit_set(page->alloc_bits, idx);
        page->live_count++;
        npl_heap_unlock();
        return npl_bibop_slot_ptr(page, idx);
    }

    NplBibopPage *page = g_bibop_locked_young_page;
    if (!page || page->bump_idx >= NPL_BIBOP_SLOTS) {
        page = take_free_page_locked(0);
        g_bibop_locked_young_page = page;
    }
    NplPair *p = alloc_from_page(page);
    size_t young = __atomic_add_fetch(&g_young_bytes, sizeof(NplPair),
                                      __ATOMIC_RELAXED);
    (void)__atomic_fetch_add(&g_live_objects, 1u, __ATOMIC_RELAXED);
    size_t allocated = __atomic_add_fetch(&g_allocated, sizeof(NplPair),
                                          __ATOMIC_RELAXED);
    size_t threshold = __atomic_load_n(&g_threshold, __ATOMIC_RELAXED);
    size_t nursery = __atomic_load_n(&g_nursery_bytes, __ATOMIC_RELAXED);
    if (allocated >= threshold || (nursery != 0 && young >= nursery))
        __atomic_store_n(&g_gc_requested, 1, __ATOMIC_RELEASE);
    npl_heap_unlock();
    return p;
}

int npl_bibop_pair_is_literal(const NplPair *pair)
{
    NplBibopPage *page = npl_bibop_find_page(pair);
    if (!page) return 1; /* static data-segment pair */
    uint16_t idx = npl_bibop_slot_index(pair);
    return npl_bibop_bit_test_atomic(page->literal_bits, idx);
}

void npl_bibop_pair_set_literal(NplPair *pair)
{
    NplBibopPage *page = npl_bibop_find_page(pair);
    if (!page) return;
    uint16_t idx = npl_bibop_slot_index(pair);
    npl_bibop_bit_set_atomic(page->literal_bits, idx);
}

void npl_bibop_pair_remember(NplBibopPage *page, uint16_t idx)
{
    npl_bibop_bit_set_atomic(page->remembered_bits, idx);
    if (__atomic_exchange_n(&page->in_rem_list, 1u, __ATOMIC_ACQ_REL) == 0u) {
        NplBibopPage *head =
            __atomic_load_n(&g_bibop_rem_pages, __ATOMIC_RELAXED);
        do {
            page->rem_next = head;
        } while (!__atomic_compare_exchange_n(&g_bibop_rem_pages, &head, page,
                                              1, __ATOMIC_RELEASE,
                                              __ATOMIC_RELAXED));
    }
}

void npl_bibop_pair_write_barrier(NplPair *pair, NplVal value)
{
    if (!npl_is_ptr(value)) return;
    NplBibopPage *page = npl_bibop_find_page(pair);
    if (!page || !page->is_old) return;
    uint16_t idx = npl_bibop_slot_index(pair);
    if (npl_gc_is_young_value_internal(value))
        npl_bibop_pair_remember(page, idx);
}

/* ---- GC integration ---- */

static void push_pair_mark(NplPair *p)
{
    if (g_pair_mark_len == g_pair_mark_cap) {
        size_t cap = g_pair_mark_cap ? g_pair_mark_cap * 2u : 1024u;
        NplPair **grown = (NplPair **)realloc(g_pair_mark_buf,
                                             cap * sizeof(NplPair *));
        if (!grown) npl_runtime_oom_internal();
        g_pair_mark_buf = grown;
        g_pair_mark_cap = cap;
    }
    g_pair_mark_buf[g_pair_mark_len++] = p;
}

static void push_evac_pair(NplPair *p)
{
    if (g_evac_len == g_evac_cap) {
        size_t cap = g_evac_cap ? g_evac_cap * 2u : 1024u;
        NplPair **grown = (NplPair **)realloc(g_evac_buf,
                                             cap * sizeof(NplPair *));
        if (!grown) npl_runtime_oom_internal();
        g_evac_buf = grown;
        g_evac_cap = cap;
    }
    g_evac_buf[g_evac_len++] = p;
}

void npl_bibop_gc_begin(int minor)
{
    g_bibop_minor = minor;
    g_bibop_had_pinned_young = 0;
    g_pair_mark_len = 0;
    g_evac_len = 0;
    g_bibop_locked_young_page = NULL;
    reclaim_retired_page_tables();
    for (NplBibopPage *page = g_bibop_young_pages; page;
         page = page->young_next) {
        page->has_pinned = 0;
        memset(page->pin_bits, 0, sizeof(page->pin_bits));
    }
}

void npl_bibop_mark_pair(NplVal value, int pin)
{
    uint16_t idx;
    NplPair *p = npl_pair_ptr(value);
    NplBibopPage *page = npl_bibop_find_live_pair(p, &idx);
    if (!page) return;
    if (g_bibop_minor && page->is_old) return;
    if (pin) {
        npl_bibop_bit_set_atomic(page->pin_bits, idx);
        __atomic_store_n(&page->has_pinned, 1u, __ATOMIC_RELAXED);
    }
    if (!npl_bibop_bit_test(page->mark_bits, idx)) {
        npl_bibop_bit_set(page->mark_bits, idx);
        push_pair_mark(p);
    }
}

int npl_bibop_claim_pair_atomic(NplVal value, int pin, NplPair **out_pair)
{
    uint16_t idx;
    NplPair *p = npl_pair_ptr(value);
    NplBibopPage *page = npl_bibop_find_live_pair(p, &idx);
    if (!page) return 0;
    if (g_bibop_minor && page->is_old) return 0;
    if (pin) {
        npl_bibop_bit_set_atomic(page->pin_bits, idx);
        __atomic_store_n(&page->has_pinned, 1u, __ATOMIC_RELAXED);
    }
    if (npl_bibop_bit_test_atomic(page->mark_bits, idx)) return 0;
    if (!npl_bibop_bit_set_atomic(page->mark_bits, idx)) {
        *out_pair = p;
        return 1;
    }
    return 0;
}

size_t npl_bibop_mark_len_internal(void)
{
    return g_pair_mark_len;
}

size_t npl_bibop_take_mark_buf_internal(NplPair ***out_buf)
{
    size_t len = g_pair_mark_len;
    *out_buf = g_pair_mark_buf;
    g_pair_mark_len = 0;
    return len;
}

int npl_bibop_drain_step(void)
{
    if (g_pair_mark_len == 0) return 0;
    while (g_pair_mark_len > 0) {
        NplPair *p = g_pair_mark_buf[--g_pair_mark_len];
        npl_gc_mark_child_internal(p->car);
        npl_gc_mark_child_internal(p->cdr);
    }
    return 1;
}

void npl_bibop_mark_remembered(void)
{
    NplBibopPage *head =
        __atomic_load_n(&g_bibop_rem_pages, __ATOMIC_ACQUIRE);
    for (NplBibopPage *page = head; page; page = page->rem_next) {
        if (!page->is_old) continue;
        for (size_t w = 0; w < NPL_BIBOP_WORDS; w++) {
            uint64_t bits = page->remembered_bits[w];
            while (bits) {
                unsigned bit = (unsigned)__builtin_ctzll(bits);
                bits &= bits - 1u;
                uint16_t idx = (uint16_t)(w * 64u + bit);
                if (!npl_bibop_bit_test(page->alloc_bits, idx)) continue;
                NplPair *p = npl_bibop_slot_ptr(page, idx);
                npl_gc_mark_child_internal(p->car);
                npl_gc_mark_child_internal(p->cdr);
            }
        }
    }
}

void npl_bibop_forward_slot(NplVal *slot)
{
    NplVal v = *slot;
    if (!npl_is_pair(v)) return;
    NplPair *p = npl_pair_ptr(v);
    uint16_t idx;
    NplBibopPage *page = npl_bibop_find_live_pair(p, &idx);
    if (!page) return;
    if (g_bibop_minor && page->is_old) return;
    if (npl_bibop_bit_test(page->forwarded_bits, idx)) {
        *slot = p->car;
    }
}

void npl_bibop_minor_evacuate_and_sweep(size_t *out_survivor_bytes)
{
    size_t survivors = 0;
    g_bibop_had_pinned_young = 0;

    /* 1. Evacuate unpinned live young pairs to old BIBOP pages (O(young_pages)). */
    for (NplBibopPage *page = g_bibop_young_pages; page; page = page->young_next) {
        if (page->is_old || page->live_count == 0) continue;
        if (page->has_pinned) g_bibop_had_pinned_young = 1;
        for (size_t w = 0; w < NPL_BIBOP_WORDS; w++) {
            uint64_t bits = page->mark_bits[w] & page->alloc_bits[w];
            while (bits) {
                unsigned bit = (unsigned)__builtin_ctzll(bits);
                bits &= bits - 1u;
                uint16_t idx = (uint16_t)(w * 64u + bit);
                NplPair *p = npl_bibop_slot_ptr(page, idx);
                if (npl_bibop_bit_test(page->pin_bits, idx)) {
                    survivors += sizeof(NplPair);
                } else {
                    NplPair *dst = bibop_alloc_old_pair_locked();
                    *dst = *p;
                    if (npl_bibop_bit_test(page->literal_bits, idx)) {
                        uint16_t dst_idx = npl_bibop_slot_index(dst);
                        npl_bibop_bit_set(npl_bibop_page_base(dst)->literal_bits,
                                          dst_idx);
                    }
                    npl_bibop_bit_set(page->forwarded_bits, idx);
                    p->car = npl_make_pair_val(dst);
                    push_evac_pair(dst);
                    survivors += sizeof(NplPair);
                }
            }
        }
    }

    if (g_evac_len > 0) {
        uint32_t next = npl_bibop_move_epoch + 1u;
        __atomic_store_n(&npl_bibop_move_epoch, next ? next : 1u, __ATOMIC_RELAXED);
    }
    /* 2. Forward all pointers in roots, handles, boxed objects, and pairs. */
    npl_gc_forward_all_slots_internal();

    /* 2a. Forward remembered old pairs (O(remembered_pages)) and drain rem_list. */
    NplBibopPage *rem_page =
        __atomic_exchange_n(&g_bibop_rem_pages, NULL, __ATOMIC_ACQ_REL);
    while (rem_page) {
        NplBibopPage *next_rem = rem_page->rem_next;
        rem_page->rem_next = NULL;
        __atomic_store_n(&rem_page->in_rem_list, 0u, __ATOMIC_RELEASE);
        if (rem_page->is_old) {
            int keep_rem = 0;
            for (size_t w = 0; w < NPL_BIBOP_WORDS; w++) {
                uint64_t bits = rem_page->remembered_bits[w];
                uint64_t kept_bits = 0ULL;
                while (bits) {
                    unsigned bit = (unsigned)__builtin_ctzll(bits);
                    bits &= bits - 1u;
                    uint16_t idx = (uint16_t)(w * 64u + bit);
                    if (!npl_bibop_bit_test(rem_page->alloc_bits, idx)) continue;
                    NplPair *p = npl_bibop_slot_ptr(rem_page, idx);
                    npl_bibop_forward_slot(&p->car);
                    npl_bibop_forward_slot(&p->cdr);
                    if (g_bibop_had_pinned_young &&
                        (npl_gc_is_young_value_internal(p->car) ||
                         npl_gc_is_young_value_internal(p->cdr))) {
                        kept_bits |= UINT64_C(1) << bit;
                        keep_rem = 1;
                    }
                }
                __atomic_store_n(&rem_page->remembered_bits[w], kept_bits,
                                 __ATOMIC_RELAXED);
            }
            if (keep_rem &&
                __atomic_exchange_n(&rem_page->in_rem_list, 1u,
                                    __ATOMIC_ACQ_REL) == 0u) {
                NplBibopPage *head =
                    __atomic_load_n(&g_bibop_rem_pages, __ATOMIC_RELAXED);
                do {
                    rem_page->rem_next = head;
                } while (!__atomic_compare_exchange_n(
                    &g_bibop_rem_pages, &head, rem_page, 1, __ATOMIC_RELEASE,
                    __ATOMIC_RELAXED));
            }
        }
        rem_page = next_rem;
    }

    for (NplBibopPage *page = g_bibop_young_pages; page; page = page->young_next) {
        if (page->is_old || !page->has_pinned) continue;
        for (size_t w = 0; w < NPL_BIBOP_WORDS; w++) {
            uint64_t bits = page->pin_bits[w] & page->alloc_bits[w];
            while (bits) {
                unsigned bit = (unsigned)__builtin_ctzll(bits);
                bits &= bits - 1u;
                uint16_t idx = (uint16_t)(w * 64u + bit);
                NplPair *p = npl_bibop_slot_ptr(page, idx);
                npl_bibop_forward_slot(&p->car);
                npl_bibop_forward_slot(&p->cdr);
            }
        }
    }

    for (size_t i = 0; i < g_evac_len; i++) {
        NplPair *p = g_evac_buf[i];
        npl_bibop_forward_slot(&p->car);
        npl_bibop_forward_slot(&p->cdr);
        if (g_bibop_had_pinned_young &&
            (npl_gc_is_young_value_internal(p->car) ||
             npl_gc_is_young_value_internal(p->cdr))) {
            npl_bibop_pair_remember(npl_bibop_page_base(p),
                                    npl_bibop_slot_index(p));
        }
    }

    /* 3. Reclaim empty young pages; keep pinned young pages quarantined in
     * g_bibop_young_pages (no whole-page promotion to old_avail_pages). */
    NplBibopPage *yp = g_bibop_young_pages;
    NplBibopPage *pinned_young_head = NULL;
    g_bibop_young_pages = NULL;
    while (yp) {
        NplBibopPage *page = yp;
        yp = page->young_next;
        page->young_next = NULL;
        if (page->is_old) continue;
        if (page->bump_idx == NPL_BIBOP_FIRST_SLOT && page->live_count == 0) {
            page->avail_next = g_bibop_free_pages;
            g_bibop_free_pages = page;
            continue;
        }
        uint16_t old_live = page->live_count;
        if (!page->has_pinned) {
            if (old_live > 0) {
                (void)__atomic_fetch_sub(&g_live_objects, old_live,
                                         __ATOMIC_RELAXED);
                (void)__atomic_fetch_sub(&g_allocated,
                                         (size_t)old_live * sizeof(NplPair),
                                         __ATOMIC_RELAXED);
            }
            page->live_count = 0;
            page->accounted_live = 0;
            page->bump_idx = NPL_BIBOP_FIRST_SLOT;
            page->free_head = NPL_BIBOP_NONE;
            memset(page->alloc_bits, 0, sizeof(page->alloc_bits));
            memset(page->mark_bits, 0, sizeof(page->mark_bits));
            memset(page->pin_bits, 0, sizeof(page->pin_bits));
            memset(page->literal_bits, 0, sizeof(page->literal_bits));
            memset(page->remembered_bits, 0, sizeof(page->remembered_bits));
            memset(page->forwarded_bits, 0, sizeof(page->forwarded_bits));
            page->avail_next = g_bibop_free_pages;
            g_bibop_free_pages = page;
        } else {
            uint16_t new_live = 0;
            for (uint16_t idx = NPL_BIBOP_FIRST_SLOT; idx < page->bump_idx; idx++) {
                if (npl_bibop_bit_test(page->alloc_bits, idx) &&
                    npl_bibop_bit_test(page->pin_bits, idx)) {
                    new_live++;
                } else {
                    npl_bibop_bit_clear(page->alloc_bits, idx);
                    npl_bibop_bit_clear(page->literal_bits, idx);
                    NplPair *p = npl_bibop_slot_ptr(page, idx);
                    p->car = npl_nil();
                    p->cdr = npl_nil();
                }
            }
            if (old_live > new_live) {
                uint16_t freed = (uint16_t)(old_live - new_live);
                (void)__atomic_fetch_sub(&g_live_objects, freed,
                                         __ATOMIC_RELAXED);
                (void)__atomic_fetch_sub(&g_allocated,
                                         (size_t)freed * sizeof(NplPair),
                                         __ATOMIC_RELAXED);
            }
            if (new_live == 0) {
                page->has_pinned = 0;
                page->live_count = 0;
                page->accounted_live = 0;
                page->bump_idx = NPL_BIBOP_FIRST_SLOT;
                page->free_head = NPL_BIBOP_NONE;
                memset(page->mark_bits, 0, sizeof(page->mark_bits));
                memset(page->pin_bits, 0, sizeof(page->pin_bits));
                memset(page->remembered_bits, 0, sizeof(page->remembered_bits));
                memset(page->forwarded_bits, 0, sizeof(page->forwarded_bits));
                page->avail_next = g_bibop_free_pages;
                g_bibop_free_pages = page;
            } else {
                /* Keep quarantined in young generation (is_old = 0) so no new
                 * objects fill this page; reclaimed on the next minor GC once
                 * the conservative stack pin disappears. */
                page->is_old = 0;
                page->has_pinned = 1;
                page->live_count = new_live;
                page->accounted_live = new_live;
                page->free_head = NPL_BIBOP_NONE;
                memset(page->mark_bits, 0, sizeof(page->mark_bits));
                memset(page->pin_bits, 0, sizeof(page->pin_bits));
                memset(page->remembered_bits, 0, sizeof(page->remembered_bits));
                memset(page->forwarded_bits, 0, sizeof(page->forwarded_bits));
                page->young_next = pinned_young_head;
                pinned_young_head = page;
            }
        }
    }
    g_bibop_young_pages = pinned_young_head;

    *out_survivor_bytes += survivors;
}

static unsigned bibop_compact_threshold_percent(void)
{
    static int cached = -1;
    if (cached < 0) {
        const char *env = getenv("NPL_GC_COMPACT_THRESHOLD");
        if (env && *env) {
            char *end = NULL;
            errno = 0;
            long val = strtol(env, &end, 10);
            if (errno == 0 && end != env && *end == '\0' && val >= 0 && val <= 99)
                cached = (int)val;
            else
                cached = 50;
        } else {
            cached = 50;
        }
    }
    return (unsigned)cached;
}

static void reset_free_bibop_page(NplBibopPage *page)
{
    page->is_old = 0;
    page->has_pinned = 0;
    page->live_count = 0;
    page->accounted_live = 0;
    page->bump_idx = NPL_BIBOP_FIRST_SLOT;
    page->free_head = NPL_BIBOP_NONE;
    page->in_rem_list = 0;
    page->young_next = NULL;
    page->rem_next = NULL;
    memset(page->alloc_bits, 0, sizeof(page->alloc_bits));
    memset(page->mark_bits, 0, sizeof(page->mark_bits));
    memset(page->pin_bits, 0, sizeof(page->pin_bits));
    memset(page->literal_bits, 0, sizeof(page->literal_bits));
    memset(page->remembered_bits, 0, sizeof(page->remembered_bits));
    memset(page->forwarded_bits, 0, sizeof(page->forwarded_bits));
}

void npl_bibop_full_sweep(void)
{
    const size_t usable_slots = (size_t)(NPL_BIBOP_SLOTS - NPL_BIBOP_FIRST_SLOT);
    const unsigned threshold_pct = bibop_compact_threshold_percent();

    g_bibop_old_avail_pages = NULL;
    g_bibop_free_pages = NULL;
    g_bibop_young_pages = NULL;
    __atomic_store_n(&g_bibop_rem_pages, NULL, __ATOMIC_RELAXED);

    NplBibopPage *sparse_pages = NULL;
    size_t sparse_count = 0;
    size_t sparse_live_total = 0;
    size_t dense_free_slots = 0;

    /* Pass 1: sweep unmarked pairs and classify sparse unpinned old pages. */
    for (NplBibopPage *page = g_bibop_pages; page; page = page->next) {
        page->young_next = NULL;
        page->rem_next = NULL;
        page->avail_next = NULL;
        page->in_rem_list = 0;
        memset(page->remembered_bits, 0, sizeof(page->remembered_bits));
        memset(page->forwarded_bits, 0, sizeof(page->forwarded_bits));

        if (page->bump_idx == NPL_BIBOP_FIRST_SLOT && page->live_count == 0) {
            page->is_old = 0;
            page->has_pinned = 0;
            page->avail_next = g_bibop_free_pages;
            g_bibop_free_pages = page;
            continue;
        }
        uint16_t old_live = page->live_count;
        uint16_t new_live = 0;
        uint16_t free_head = NPL_BIBOP_NONE;
        for (uint16_t idx = NPL_BIBOP_FIRST_SLOT; idx < page->bump_idx; idx++) {
            if (npl_bibop_bit_test(page->alloc_bits, idx) &&
                npl_bibop_bit_test(page->mark_bits, idx)) {
                new_live++;
            } else {
                npl_bibop_bit_clear(page->alloc_bits, idx);
                npl_bibop_bit_clear(page->literal_bits, idx);
                NplPair *p = npl_bibop_slot_ptr(page, idx);
                p->car = (NplVal)free_head;
                p->cdr = npl_nil();
                free_head = idx;
            }
        }
        if (old_live > new_live) {
            uint16_t freed = (uint16_t)(old_live - new_live);
            (void)__atomic_fetch_sub(&g_live_objects, freed, __ATOMIC_RELAXED);
            (void)__atomic_fetch_sub(&g_allocated,
                                     (size_t)freed * sizeof(NplPair),
                                     __ATOMIC_RELAXED);
        }
        if (new_live == 0) {
            reset_free_bibop_page(page);
            page->avail_next = g_bibop_free_pages;
            g_bibop_free_pages = page;
            continue;
        }
        page->is_old = 1;
        page->live_count = new_live;
        page->accounted_live = new_live;
        page->free_head = free_head;

        if (threshold_pct > 0 && !page->has_pinned &&
            (size_t)new_live * 100u < usable_slots * (size_t)threshold_pct) {
            page->in_rem_list = 2u; /* tag as compaction source */
            page->young_next = sparse_pages;
            sparse_pages = page;
            sparse_count++;
            sparse_live_total += new_live;
        } else {
            memset(page->mark_bits, 0, sizeof(page->mark_bits));
            memset(page->pin_bits, 0, sizeof(page->pin_bits));
            page->has_pinned = 0;
            if (free_head != NPL_BIBOP_NONE || page->bump_idx < NPL_BIBOP_SLOTS) {
                page->avail_next = g_bibop_old_avail_pages;
                g_bibop_old_avail_pages = page;
                dense_free_slots += usable_slots - (size_t)new_live;
            }
        }
    }

    /* Pass 2: compact sparse unpinned old pages only when page count strictly drops. */
    size_t overflow = sparse_live_total > dense_free_slots
                          ? (sparse_live_total - dense_free_slots)
                          : 0;
    size_t needed_new_pages =
        overflow ? (overflow + usable_slots - 1u) / usable_slots : 0;

    if (sparse_count > 0 && sparse_count > needed_new_pages) {
        size_t evacuated_pairs = 0;
        for (NplBibopPage *page = sparse_pages; page; page = page->young_next) {
            for (size_t w = NPL_BIBOP_FIRST_SLOT / 64u;
                 w < (page->bump_idx + 63u) / 64u; w++) {
                uint64_t bits = page->alloc_bits[w];
                while (bits) {
                    unsigned bit = (unsigned)__builtin_ctzll(bits);
                    bits &= bits - 1u;
                    uint16_t idx = (uint16_t)(w * 64u + bit);
                    NplPair *p = npl_bibop_slot_ptr(page, idx);
                    NplPair *dst = bibop_alloc_old_pair_locked();
                    *dst = *p;
                    if (npl_bibop_bit_test(page->literal_bits, idx)) {
                        uint16_t dst_idx = npl_bibop_slot_index(dst);
                        npl_bibop_bit_set(npl_bibop_page_base(dst)->literal_bits,
                                          dst_idx);
                    }
                    npl_bibop_bit_set(page->forwarded_bits, idx);
                    p->car = npl_make_pair_val(dst);
                    evacuated_pairs++;
                }
            }
        }
        if (evacuated_pairs > 0) {
            uint32_t next = npl_bibop_move_epoch + 1u;
            __atomic_store_n(&npl_bibop_move_epoch, next ? next : 1u,
                             __ATOMIC_RELAXED);
            npl_gc_forward_all_full_slots_internal();
            for (NplBibopPage *page = g_bibop_pages; page; page = page->next) {
                if (page->in_rem_list == 2u || page->live_count == 0) continue;
                for (size_t w = NPL_BIBOP_FIRST_SLOT / 64u;
                     w < (page->bump_idx + 63u) / 64u; w++) {
                    uint64_t bits = page->alloc_bits[w];
                    while (bits) {
                        unsigned bit = (unsigned)__builtin_ctzll(bits);
                        bits &= bits - 1u;
                        NplPair *p =
                            npl_bibop_slot_ptr(page, (uint16_t)(w * 64u + bit));
                        npl_bibop_forward_slot(&p->car);
                        npl_bibop_forward_slot(&p->cdr);
                    }
                }
            }
        }
        /* Reclaim every evacuated sparse page. */
        while (sparse_pages) {
            NplBibopPage *page = sparse_pages;
            sparse_pages = page->young_next;
            uint16_t old_live = page->live_count;
            if (old_live > 0) {
                (void)__atomic_fetch_sub(&g_live_objects, old_live,
                                         __ATOMIC_RELAXED);
                (void)__atomic_fetch_sub(&g_allocated,
                                         (size_t)old_live * sizeof(NplPair),
                                         __ATOMIC_RELAXED);
            }
            reset_free_bibop_page(page);
            page->avail_next = g_bibop_free_pages;
            g_bibop_free_pages = page;
        }
        NPL_DIAG_ADD(bibop_compacted_pages, sparse_count);
        NPL_DIAG_ADD(bibop_compacted_pairs, evacuated_pairs);
    } else {
        while (sparse_pages) {
            NplBibopPage *page = sparse_pages;
            sparse_pages = page->young_next;
            page->young_next = NULL;
            page->in_rem_list = 0;
            memset(page->mark_bits, 0, sizeof(page->mark_bits));
            memset(page->pin_bits, 0, sizeof(page->pin_bits));
            page->has_pinned = 0;
            if (page->free_head != NPL_BIBOP_NONE ||
                page->bump_idx < NPL_BIBOP_SLOTS) {
                page->avail_next = g_bibop_old_avail_pages;
                g_bibop_old_avail_pages = page;
            }
        }
    }

    /* Pass 3: decommit free BIBOP pages past the warm pool. */
    size_t warm_free = 0;
    for (NplBibopPage *page = g_bibop_free_pages; page;
         page = page->avail_next) {
        if (warm_free < BIBOP_MAX_WARM_FREE_PAGES) {
            warm_free++;
        } else {
            bibop_decommit_page_tail(page);
        }
    }
}

size_t npl_bibop_verify_barriers(int report)
{
    size_t missed = 0;
    for (NplBibopPage *page = g_bibop_pages; page; page = page->next) {
        if (!page->is_old || page->live_count == 0) continue;
        /* Verify runs with mutators stopped. Allocation bits are set only
         * for occupied payload slots and cleared when slots are freed. */
        for (size_t w = NPL_BIBOP_FIRST_SLOT / 64u;
             w < (page->bump_idx + 63u) / 64u; w++) {
            uint64_t bits = page->alloc_bits[w] & ~page->remembered_bits[w];
            while (bits) {
                unsigned bit = (unsigned)__builtin_ctzll(bits);
                bits &= bits - 1u;
                NplPair *p = npl_bibop_slot_ptr(page, (uint16_t)(w * 64u + bit));
                if ((npl_is_ptr(p->car) && npl_gc_is_young_value_internal(p->car)) ||
                    (npl_is_ptr(p->cdr) && npl_gc_is_young_value_internal(p->cdr))) {
                    if (report && missed < 8)
                        fprintf(stderr, "npl gc verify: old BIBOP pair holds young "
                                "value without a barrier\n");
                    missed++;
                }
            }
        }
    }
    return missed;
}

static int verify_pair_child(NplVal v)
{
    if (!npl_is_ptr(v)) return 1;
    if (npl_is_pair(v)) {
        NplPair *p = npl_pair_ptr(v);
        if (npl_bibop_find_live_pair(p, NULL)) return 1;
        /* Static pairs live outside any mapped BIBOP page. */
        return npl_bibop_find_page(p) == NULL;
    }
    NplHeader *child = npl_header(v);
    return npl_heap_is_managed_object(child) ||
           !npl_heap_address_in_managed((uintptr_t)child);
}

size_t npl_bibop_verify_heap(int report)
{
    size_t dangling = 0;
    for (NplBibopPage *page = g_bibop_pages; page; page = page->next) {
        if (page->live_count == 0) continue;
        for (size_t w = NPL_BIBOP_FIRST_SLOT / 64u;
             w < (page->bump_idx + 63u) / 64u; w++) {
            uint64_t bits = page->alloc_bits[w];
            while (bits) {
                unsigned bit = (unsigned)__builtin_ctzll(bits);
                bits &= bits - 1u;
                NplPair *p = npl_bibop_slot_ptr(page, (uint16_t)(w * 64u + bit));
                if (!verify_pair_child(p->car) || !verify_pair_child(p->cdr)) {
                    if (report && dangling < 8)
                        fprintf(stderr, "npl gc verify: BIBOP pair holds freed object\n");
                    dangling++;
                }
            }
        }
    }
    return dangling;
}

void npl_bibop_diag_stats(NplBibopDiagStats *out)
{
    memset(out, 0, sizeof(*out));
    out->mapped_bytes =
        __atomic_load_n(&g_bibop_mapped_pages, __ATOMIC_RELAXED) * NPL_BIBOP_PAGE_SIZE;
    out->reclaimed_bytes =
        __atomic_load_n(&g_bibop_reclaimed_bytes, __ATOMIC_RELAXED);
    for (NplBibopPage *page = __atomic_load_n(&g_bibop_pages, __ATOMIC_ACQUIRE);
         page; page = page->next) {
        if (page->decommitted) {
            out->committed_bytes += npl_os_page_size();
            out->free_pages++;
            continue;
        }
        out->committed_bytes += NPL_BIBOP_PAGE_SIZE;
        if (page->is_old) {
            out->old_pages++;
            if (__atomic_load_n(&page->in_rem_list, __ATOMIC_RELAXED))
                out->remembered_pages++;
        } else if (page->live_count > 0 ||
                   page->bump_idx > NPL_BIBOP_FIRST_SLOT) {
            out->young_pages++;
            if (page->has_pinned) out->pinned_pages++;
        } else {
            out->free_pages++;
        }
    }
    npl_boxed_diag_accumulate(out);
}
