/*
 * bibop-boxed.c — 64 KiB BIBOP size-class allocator for small TAG_BOXED
 * objects (<= 128 B).
 */

#include "bibop-boxed.h"
#include "diag.h"
#include "heap.h"
#include "thread.h"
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

#define BOXED_SUPERBLOCK_PAGES 16u
#define BOXED_SUPERBLOCK_BYTES (BOXED_SUPERBLOCK_PAGES * NPL_BIBOP_PAGE_SIZE)
#define BOXED_MAX_WARM_FREE_PAGES 32u

#define NPL_BOXED_SA(name, cond) typedef char npl_bsa_##name[(cond) ? 1 : -1]
NPL_BOXED_SA(ctx_boxed_pages, offsetof(NplThreadContext, boxed_pages) == 56);
NPL_BOXED_SA(bp_slot_bytes, offsetof(NplBoxedPage, slot_bytes) == 12);
NPL_BOXED_SA(bp_max_slots, offsetof(NplBoxedPage, max_slots) == 16);
NPL_BOXED_SA(bp_live_count, offsetof(NplBoxedPage, live_count) == 18);
NPL_BOXED_SA(bp_bump_idx, offsetof(NplBoxedPage, bump_idx) == 20);
NPL_BOXED_SA(bp_alloc_bits, offsetof(NplBoxedPage, alloc_bits) == 56);
NPL_BOXED_SA(bp_young_bits, offsetof(NplBoxedPage, young_bits) == 1080);

void npl_gc_mark_child_internal(NplVal value);
void npl_gc_visit_slots_internal(NplHeader *header, NplBoxedSlotVisitor visit);
void npl_gc_visit_children_internal(NplHeader *header, void (*visit)(NplVal));
void npl_gc_mark_heap_words_internal(uintptr_t begin, uintptr_t end);
void npl_gc_maybe_collect_bytes_internal(size_t size);
void npl_gc_keep_remembered_if_young_internal(NplHeader *hdr);

static const uint16_t g_sc_bytes[NPL_BOXED_SC_COUNT] = {
    16u, 32u, 48u, 64u, 96u, 128u
};

/* Maps (aligned_size >> 4) in [0..8] to size class [0..5]. */
static const uint8_t g_units_to_sc[9] = {
    0u, 0u, 1u, 2u, 3u, 4u, 4u, 5u, 5u
};

typedef struct BoxedPageTable {
    struct BoxedPageTable *previous;
    size_t capacity;
    uintptr_t slots[];
} BoxedPageTable;

static BoxedPageTable *g_bpage_table = NULL;
static size_t g_bpage_table_len = 0;

static NplBoxedPage *g_boxed_pages = NULL;
static NplBoxedPage *g_boxed_free_pages = NULL;
static NplBoxedPage *g_boxed_avail[NPL_BOXED_SC_COUNT];
static NplBoxedPage *g_boxed_locked_young[NPL_BOXED_SC_COUNT];
static NplBoxedPage *g_boxed_young_pages = NULL;
static size_t g_boxed_mapped_pages = 0;
static size_t g_boxed_reclaimed_bytes = 0;

static NplHeader **g_boxed_mark_buf = NULL;
static size_t g_boxed_mark_len = 0;
static size_t g_boxed_mark_cap = 0;

static inline size_t bpage_hash(uintptr_t base)
{
    uint64_t x = (uint64_t)(base >> NPL_BIBOP_PAGE_SHIFT);
    x ^= x >> 33;
    x *= UINT64_C(0xff51afd7ed558ccd);
    x ^= x >> 33;
    return (size_t)x;
}

static void bpage_insert_raw(BoxedPageTable *table, uintptr_t base)
{
    size_t mask = table->capacity - 1u;
    size_t slot = bpage_hash(base) & mask;
    while (table->slots[slot]) slot = (slot + 1u) & mask;
    __atomic_store_n(&table->slots[slot], base, __ATOMIC_RELEASE);
}

static BoxedPageTable *bpage_table_grow(BoxedPageTable *old)
{
    size_t cap = old ? old->capacity * 2u : 1024u;
    BoxedPageTable *next =
        (BoxedPageTable *)calloc(1, sizeof(*next) + cap * sizeof(uintptr_t));
    if (!next) npl_runtime_oom_internal();
    next->capacity = cap;
    next->previous = old;
    if (old) {
        for (size_t i = 0; i < old->capacity; i++) {
            if (old->slots[i]) bpage_insert_raw(next, old->slots[i]);
        }
    }
    __atomic_store_n(&g_bpage_table, next, __ATOMIC_RELEASE);
    return next;
}

static void bpage_table_insert(uintptr_t base)
{
    BoxedPageTable *table = g_bpage_table;
    if (!table || (g_bpage_table_len + 1u) * 2u >= table->capacity)
        table = bpage_table_grow(table);
    bpage_insert_raw(table, base);
    g_bpage_table_len++;
}

static void bpage_reclaim_retired_tables(void)
{
    BoxedPageTable *cur = g_bpage_table;
    if (!cur || !cur->previous || !cur->previous->previous) return;
    BoxedPageTable *stale = cur->previous->previous;
    cur->previous->previous = NULL;
    while (stale) {
        BoxedPageTable *next = stale->previous;
        free(stale);
        stale = next;
    }
}

NplBoxedPage *npl_boxed_find_page(const void *ptr)
{
    if (!ptr) return NULL;
    uintptr_t base = (uintptr_t)ptr & NPL_BIBOP_PAGE_MASK;
    BoxedPageTable *table = __atomic_load_n(&g_bpage_table, __ATOMIC_ACQUIRE);
    if (!table || !base) return NULL;
    size_t mask = table->capacity - 1u;
    size_t slot = bpage_hash(base) & mask;
    for (;;) {
        uintptr_t entry = __atomic_load_n(&table->slots[slot], __ATOMIC_ACQUIRE);
        if (!entry) return NULL;
        if (entry == base) return (NplBoxedPage *)base;
        slot = (slot + 1u) & mask;
    }
}

int npl_boxed_address_in_page(uintptr_t address)
{
    return npl_boxed_find_page((const void *)address) != NULL;
}

static inline uint16_t boxed_offset_to_slot(uint8_t sc, size_t off)
{
    switch (sc) {
    case 0: return (uint16_t)(off >> 4);
    case 1: return (uint16_t)(off >> 5);
    case 2: return (uint16_t)((((off >> 4) * 0xaaabu) >> 17));
    case 3: return (uint16_t)(off >> 6);
    case 4: return (uint16_t)((((off >> 5) * 0xaaabu) >> 17));
    default: return (uint16_t)(off >> 7);
    }
}

static inline unsigned char *boxed_slot_ptr(NplBoxedPage *page, uint16_t idx)
{
    return (unsigned char *)page + (size_t)idx * (size_t)page->slot_bytes;
}

NplBoxedPage *npl_boxed_find_live(const void *ptr, uint16_t *out_idx)
{
    if (!ptr || (((uintptr_t)ptr & 0xfu) != 0u)) return NULL;
    NplBoxedPage *page = npl_boxed_find_page(ptr);
    if (!page || page->slot_bytes == 0) return NULL;
    size_t off = (size_t)((uintptr_t)ptr - (uintptr_t)page);
    uint16_t idx = boxed_offset_to_slot(page->size_class, off);
    if ((size_t)idx * (size_t)page->slot_bytes != off) return NULL;
    if (idx < page->first_slot || idx >= page->bump_idx) return NULL;
    if (!npl_bibop_bit_test(page->alloc_bits, idx)) return NULL;
    if (out_idx) *out_idx = idx;
    return page;
}

static void boxed_decommit_tail(NplBoxedPage *page)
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
    (void)__atomic_fetch_add(&g_boxed_reclaimed_bytes, len, __ATOMIC_RELAXED);
}

static void boxed_recommit_tail(NplBoxedPage *page)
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

static void map_boxed_superblock_locked(void)
{
#ifdef _WIN32
    void *raw = npl_win32_map_aligned(BOXED_SUPERBLOCK_BYTES, NPL_BIBOP_PAGE_SIZE);
    if (!raw) npl_runtime_oom_internal();
    uintptr_t aligned = (uintptr_t)raw;
#else
    size_t total = BOXED_SUPERBLOCK_BYTES + NPL_BIBOP_PAGE_SIZE;
    void *raw = mmap(NULL, total, PROT_READ | PROT_WRITE,
                     MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (raw == MAP_FAILED) npl_runtime_oom_internal();
    uintptr_t raw_addr = (uintptr_t)raw;
    uintptr_t aligned = (raw_addr + NPL_BIBOP_PAGE_SIZE - 1u) & NPL_BIBOP_PAGE_MASK;
    size_t prefix = (size_t)(aligned - raw_addr);
    size_t suffix = total - prefix - BOXED_SUPERBLOCK_BYTES;
    if (prefix > 0) munmap(raw, prefix);
    if (suffix > 0) munmap((void *)(aligned + BOXED_SUPERBLOCK_BYTES), suffix);
#endif
    for (size_t i = 0; i < BOXED_SUPERBLOCK_PAGES; i++) {
        NplBoxedPage *page = (NplBoxedPage *)(aligned + i * NPL_BIBOP_PAGE_SIZE);
        memset(page, 0, sizeof(*page));
        page->magic = NPL_BOXED_PAGE_MAGIC;
        page->free_head = NPL_BIBOP_NONE;
        page->next = __atomic_load_n(&g_boxed_pages, __ATOMIC_RELAXED);
        __atomic_store_n(&g_boxed_pages, page, __ATOMIC_RELEASE);
        page->avail_next = g_boxed_free_pages;
        g_boxed_free_pages = page;
        bpage_table_insert((uintptr_t)page);
    }
    __atomic_add_fetch(&g_boxed_mapped_pages, BOXED_SUPERBLOCK_PAGES,
                       __ATOMIC_RELAXED);
}

static void configure_fresh_page(NplBoxedPage *page, uint8_t sc)
{
    uint16_t sb = g_sc_bytes[sc];
    uint16_t first = (uint16_t)((sizeof(NplBoxedPage) + sb - 1u) / sb);
    uint16_t max_s = (uint16_t)(NPL_BIBOP_PAGE_SIZE / sb);
    boxed_recommit_tail(page);
    page->size_class = sc;
    page->in_young_list = 0;
    page->in_avail_list = 0;
    page->slot_bytes = sb;
    page->first_slot = first;
    page->max_slots = max_s;
    page->live_count = 0;
    page->bump_idx = first;
    page->free_head = NPL_BIBOP_NONE;
    page->accounted_live = 0;
    page->young_slots_reserved = 0;
    page->avail_next = NULL;
    page->young_next = NULL;
    memset(page->alloc_bits, 0, sizeof(page->alloc_bits));
    memset(page->mark_bits, 0, sizeof(page->mark_bits));
    memset(page->young_bits, 0, sizeof(page->young_bits));
}

static NplBoxedPage *take_page_for_sc_locked(uint8_t sc)
{
    while (g_boxed_avail[sc]) {
        NplBoxedPage *page = g_boxed_avail[sc];
        g_boxed_avail[sc] = page->avail_next;
        page->avail_next = NULL;
        page->in_avail_list = 0;
        if (page->free_head != NPL_BIBOP_NONE || page->bump_idx < page->max_slots)
            return page;
    }
    if (!g_boxed_free_pages) map_boxed_superblock_locked();
    NplBoxedPage *page = g_boxed_free_pages;
    g_boxed_free_pages = page->avail_next;
    configure_fresh_page(page, sc);
    return page;
}

static inline void link_young_page_locked(NplBoxedPage *page)
{
    if (!page->in_young_list) {
        page->in_young_list = 1;
        page->young_next = g_boxed_young_pages;
        g_boxed_young_pages = page;
    }
}

static inline void *alloc_slot_from_page(NplBoxedPage *page, int zero_payload)
{
    uint16_t idx;
    if (page->free_head != NPL_BIBOP_NONE) {
        idx = page->free_head;
        unsigned char *slot = boxed_slot_ptr(page, idx);
        uint16_t next_free = 0;
        memcpy(&next_free, slot, sizeof(next_free));
        page->free_head = next_free;
        npl_bibop_bit_set(page->alloc_bits, idx);
        npl_bibop_bit_set(page->young_bits, idx);
        page->live_count++;
        if (zero_payload) memset(slot, 0, page->slot_bytes);
        else memset(slot, 0, sizeof(NplHeader));
        return slot;
    }
    if (page->bump_idx < page->max_slots) {
        idx = page->bump_idx++;
        unsigned char *slot = boxed_slot_ptr(page, idx);
        npl_bibop_bit_set(page->alloc_bits, idx);
        npl_bibop_bit_set(page->young_bits, idx);
        page->live_count++;
        if (zero_payload) memset(slot, 0, page->slot_bytes);
        else memset(slot, 0, sizeof(NplHeader));
        return slot;
    }
    return NULL;
}

static void flush_boxed_page_locked(NplBoxedPage *page)
{
    if (!page) return;
    if (page->live_count > page->accounted_live) {
        uint16_t delta = (uint16_t)(page->live_count - page->accounted_live);
        page->accounted_live = page->live_count;
        (void)__atomic_fetch_add(&g_live_objects, delta, __ATOMIC_RELAXED);
        (void)__atomic_fetch_add(&g_allocated,
                                 (size_t)delta * (size_t)page->slot_bytes,
                                 __ATOMIC_RELAXED);
        if (page->young_slots_reserved > delta) {
            uint16_t unused = (uint16_t)(page->young_slots_reserved - delta);
            (void)__atomic_fetch_sub(&g_young_bytes,
                                     (size_t)unused * (size_t)page->slot_bytes,
                                     __ATOMIC_RELAXED);
        }
    } else if (page->young_slots_reserved > 0) {
        (void)__atomic_fetch_sub(
            &g_young_bytes,
            (size_t)page->young_slots_reserved * (size_t)page->slot_bytes,
            __ATOMIC_RELAXED);
    }
    page->young_slots_reserved = 0;
    if (!page->in_avail_list &&
        (page->free_head != NPL_BIBOP_NONE || page->bump_idx < page->max_slots)) {
        uint8_t sc = page->size_class;
        page->in_avail_list = 1;
        page->avail_next = g_boxed_avail[sc];
        g_boxed_avail[sc] = page;
    }
}

void npl_boxed_retire_thread_pages(NplThreadContext *ctx)
{
    for (size_t sc = 0; sc < NPL_BOXED_SC_COUNT; sc++) {
        NplBoxedPage *page = (NplBoxedPage *)ctx->boxed_pages[sc];
        if (page) {
            ctx->boxed_pages[sc] = NULL;
            flush_boxed_page_locked(page);
        }
    }
}

void *npl_boxed_alloc(size_t aligned_size, int zero_payload)
{
    uint8_t sc = g_units_to_sc[aligned_size >> 4];
    uint16_t sb = g_sc_bytes[sc];
    NplThreadContext *ctx = npl_ctx();
    int usable = ctx->attached && !ctx->gc_excluded && !ctx->blocked &&
                 !__atomic_load_n(&g_gc_running, __ATOMIC_RELAXED);
    if (usable) {
        NplBoxedPage *page = (NplBoxedPage *)ctx->boxed_pages[sc];
        if (page) {
            void *obj = alloc_slot_from_page(page, zero_payload);
            if (obj) return obj;
        }
        npl_gc_maybe_collect_bytes_internal(sb);
    }

    npl_heap_lock();
    usable = ctx->attached && !ctx->gc_excluded && !ctx->blocked &&
             !__atomic_load_n(&g_gc_running, __ATOMIC_RELAXED);
    if (usable) {
        NplBoxedPage *old_page = (NplBoxedPage *)ctx->boxed_pages[sc];
        if (old_page) {
            ctx->boxed_pages[sc] = NULL;
            flush_boxed_page_locked(old_page);
        }
        NplBoxedPage *page = take_page_for_sc_locked(sc);
        link_young_page_locked(page);
        NPL_DIAG_ADD(tlab_refills, 1);
        uint16_t cap_slots =
            (uint16_t)((page->max_slots - page->first_slot) - page->live_count);
        page->young_slots_reserved = cap_slots;
        (void)__atomic_fetch_add(&g_young_bytes,
                                 (size_t)cap_slots * (size_t)sb,
                                 __ATOMIC_RELAXED);
        ctx->boxed_pages[sc] = page;
        void *obj = alloc_slot_from_page(page, zero_payload);
        npl_heap_unlock();
        return obj;
    }

    NplBoxedPage *page = g_boxed_locked_young[sc];
    void *obj = page ? alloc_slot_from_page(page, zero_payload) : NULL;
    if (!obj) {
        page = take_page_for_sc_locked(sc);
        link_young_page_locked(page);
        g_boxed_locked_young[sc] = page;
        obj = alloc_slot_from_page(page, zero_payload);
    }
    page->accounted_live = page->live_count;
    size_t young = __atomic_add_fetch(&g_young_bytes, sb, __ATOMIC_RELAXED);
    (void)__atomic_fetch_add(&g_live_objects, 1u, __ATOMIC_RELAXED);
    size_t allocated = __atomic_add_fetch(&g_allocated, sb, __ATOMIC_RELAXED);
    size_t threshold = __atomic_load_n(&g_threshold, __ATOMIC_RELAXED);
    size_t nursery = __atomic_load_n(&g_nursery_bytes, __ATOMIC_RELAXED);
    if (allocated >= threshold || (nursery != 0 && young >= nursery))
        __atomic_store_n(&g_gc_requested, 1, __ATOMIC_RELEASE);
    npl_heap_unlock();
    return obj;
}

/* ---- GC Marking & Sweeping ---- */

static void push_boxed_mark(NplHeader *hdr)
{
    if (g_boxed_mark_len == g_boxed_mark_cap) {
        size_t cap = g_boxed_mark_cap ? g_boxed_mark_cap * 2u : 1024u;
        NplHeader **grown =
            (NplHeader **)realloc(g_boxed_mark_buf, cap * sizeof(NplHeader *));
        if (!grown) npl_runtime_oom_internal();
        g_boxed_mark_buf = grown;
        g_boxed_mark_cap = cap;
    }
    g_boxed_mark_buf[g_boxed_mark_len++] = hdr;
}

void npl_boxed_gc_begin(int minor)
{
    (void)minor;
    g_boxed_mark_len = 0;
    for (size_t sc = 0; sc < NPL_BOXED_SC_COUNT; sc++)
        g_boxed_locked_young[sc] = NULL;
    bpage_reclaim_retired_tables();
}

int npl_boxed_mark_serial(NplHeader *hdr, int minor)
{
    uint16_t idx;
    NplBoxedPage *page = npl_boxed_find_live(hdr, &idx);
    if (!page) return 0;
    if (minor && (hdr->flags & NPL_FLAG_OLD)) return 1;
    if (!npl_bibop_bit_test(page->mark_bits, idx)) {
        npl_bibop_bit_set(page->mark_bits, idx);
        push_boxed_mark(hdr);
    }
    return 1;
}

int npl_boxed_claim_atomic(NplHeader *hdr, int minor)
{
    uint16_t idx;
    NplBoxedPage *page = npl_boxed_find_live(hdr, &idx);
    if (!page) return -1; /* not in a boxed size-class page */
    if (minor && (npl_header_flags_load(hdr) & NPL_FLAG_OLD)) return 0;
    if (npl_bibop_bit_test_atomic(page->mark_bits, idx)) return 0;
    return !npl_bibop_bit_set_atomic(page->mark_bits, idx) ? 1 : 0;
}

size_t npl_boxed_mark_len_internal(void) { return g_boxed_mark_len; }

size_t npl_boxed_take_mark_buf_internal(NplHeader ***out_buf)
{
    size_t len = g_boxed_mark_len;
    *out_buf = g_boxed_mark_buf;
    g_boxed_mark_len = 0;
    return len;
}

int npl_boxed_drain_step(void)
{
    if (g_boxed_mark_len == 0) return 0;
    while (g_boxed_mark_len > 0) {
        NplHeader *object = g_boxed_mark_buf[--g_boxed_mark_len];
        npl_parameter_extents_prune(object);
        npl_gc_visit_children_internal(object, npl_gc_mark_child_internal);
        if (object->tag == BOX_CAPTURED_STACK) {
            NplCapturedStack *cap = (NplCapturedStack *)object;
            uintptr_t regs = (uintptr_t)&cap->regs;
            npl_gc_mark_heap_words_internal(regs, regs + sizeof(cap->regs));
            if (!npl_is_nil(cap->stack_bv)) {
                NplBytevector *stack =
                    (NplBytevector *)npl_header(cap->stack_bv);
                uintptr_t begin = (uintptr_t)stack->data;
                npl_gc_mark_heap_words_internal(begin, begin + cap->used_bytes);
            }
        }
    }
    return 1;
}

void npl_boxed_visit_young_survivors(NplBoxedSlotVisitor visit_slot)
{
    for (NplBoxedPage *page = g_boxed_young_pages; page;
         page = page->young_next) {
        size_t words = ((size_t)page->bump_idx + 63u) / 64u;
        for (size_t w = page->first_slot / 64u; w < words; w++) {
            uint64_t bits =
                page->young_bits[w] & page->alloc_bits[w] & page->mark_bits[w];
            while (bits) {
                unsigned bit = (unsigned)__builtin_ctzll(bits);
                bits &= bits - 1u;
                uint16_t idx = (uint16_t)(w * 64u + bit);
                NplHeader *hdr = (NplHeader *)(void *)boxed_slot_ptr(page, idx);
                npl_gc_visit_slots_internal(hdr, visit_slot);
            }
        }
    }
}

void npl_boxed_visit_all_live(NplBoxedSlotVisitor visit_slot)
{
    for (NplBoxedPage *page = g_boxed_pages; page; page = page->next) {
        if (page->live_count == 0 || page->decommitted) continue;
        size_t words = ((size_t)page->bump_idx + 63u) / 64u;
        for (size_t w = page->first_slot / 64u; w < words; w++) {
            uint64_t bits = page->alloc_bits[w];
            while (bits) {
                unsigned bit = (unsigned)__builtin_ctzll(bits);
                bits &= bits - 1u;
                uint16_t idx = (uint16_t)(w * 64u + bit);
                NplHeader *hdr = (NplHeader *)(void *)boxed_slot_ptr(page, idx);
                npl_gc_visit_slots_internal(hdr, visit_slot);
            }
        }
    }
}

static void push_free_slot(NplBoxedPage *page, uint16_t idx, int poison_freed)
{
    unsigned char *slot = boxed_slot_ptr(page, idx);
    if (poison_freed) memset(slot, 0xdb, page->slot_bytes);
    uint16_t prev = page->free_head;
    memcpy(slot, &prev, sizeof(prev));
    page->free_head = idx;
}

void npl_boxed_sweep_minor(size_t *out_survivor_bytes, int poison_freed)
{
    size_t survivors = 0;
    int check_pinned = npl_bibop_has_pinned_young_internal();
    NplBoxedPage *yp = g_boxed_young_pages;
    g_boxed_young_pages = NULL;
    while (yp) {
        NplBoxedPage *page = yp;
        yp = page->young_next;
        page->young_next = NULL;
        page->in_young_list = 0;
        size_t words = ((size_t)page->bump_idx + 63u) / 64u;
        uint16_t freed = 0;
        for (size_t w = page->first_slot / 64u; w < words; w++) {
            uint64_t y = page->young_bits[w] & page->alloc_bits[w];
            uint64_t surv = y & page->mark_bits[w];
            uint64_t dead = y & ~page->mark_bits[w];
            while (surv) {
                unsigned bit = (unsigned)__builtin_ctzll(surv);
                surv &= surv - 1u;
                uint16_t idx = (uint16_t)(w * 64u + bit);
                NplHeader *hdr = (NplHeader *)(void *)boxed_slot_ptr(page, idx);
                npl_header_set_flag(hdr, NPL_FLAG_OLD);
                if (check_pinned)
                    npl_gc_keep_remembered_if_young_internal(hdr);
                survivors += page->slot_bytes;
            }
            if (dead) {
                page->alloc_bits[w] &= ~dead;
                while (dead) {
                    unsigned bit = (unsigned)__builtin_ctzll(dead);
                    dead &= dead - 1u;
                    uint16_t idx = (uint16_t)(w * 64u + bit);
                    push_free_slot(page, idx, poison_freed);
                    freed++;
                }
            }
            page->young_bits[w] = 0;
            page->mark_bits[w] = 0;
        }
        if (freed > 0) {
            page->live_count = (uint16_t)(page->live_count - freed);
            page->accounted_live = page->live_count;
            (void)__atomic_fetch_sub(&g_live_objects, freed, __ATOMIC_RELAXED);
            (void)__atomic_fetch_sub(&g_allocated,
                                     (size_t)freed * (size_t)page->slot_bytes,
                                     __ATOMIC_RELAXED);
        }
        if (!page->in_avail_list &&
            (page->free_head != NPL_BIBOP_NONE ||
             page->bump_idx < page->max_slots)) {
            uint8_t sc = page->size_class;
            page->in_avail_list = 1;
            page->avail_next = g_boxed_avail[sc];
            g_boxed_avail[sc] = page;
        }
    }
    *out_survivor_bytes += survivors;
}

void npl_boxed_sweep_full(int poison_freed)
{
    for (size_t sc = 0; sc < NPL_BOXED_SC_COUNT; sc++)
        g_boxed_avail[sc] = NULL;
    g_boxed_free_pages = NULL;
    g_boxed_young_pages = NULL;

    for (NplBoxedPage *page = g_boxed_pages; page; page = page->next) {
        page->avail_next = NULL;
        page->young_next = NULL;
        page->in_young_list = 0;
        page->in_avail_list = 0;
        page->young_slots_reserved = 0;

        if (page->slot_bytes == 0 ||
            (page->bump_idx == page->first_slot && page->live_count == 0)) {
            page->slot_bytes = 0;
            page->live_count = 0;
            page->accounted_live = 0;
            page->avail_next = g_boxed_free_pages;
            g_boxed_free_pages = page;
            continue;
        }

        uint16_t old_live = page->live_count;
        uint16_t new_live = 0;
        page->free_head = NPL_BIBOP_NONE;
        for (uint16_t idx = page->first_slot; idx < page->bump_idx; idx++) {
            if (npl_bibop_bit_test(page->alloc_bits, idx) &&
                npl_bibop_bit_test(page->mark_bits, idx)) {
                NplHeader *hdr = (NplHeader *)(void *)boxed_slot_ptr(page, idx);
                npl_header_set_flag(hdr, NPL_FLAG_OLD);
                npl_header_clear_flag(hdr, NPL_FLAG_REMEMBERED);
                new_live++;
            } else {
                int was_live = npl_bibop_bit_test(page->alloc_bits, idx);
                npl_bibop_bit_clear(page->alloc_bits, idx);
                push_free_slot(page, idx, poison_freed && was_live);
            }
        }
        memset(page->mark_bits, 0, sizeof(page->mark_bits));
        memset(page->young_bits, 0, sizeof(page->young_bits));

        if (old_live > new_live) {
            uint16_t freed = (uint16_t)(old_live - new_live);
            (void)__atomic_fetch_sub(&g_live_objects, freed, __ATOMIC_RELAXED);
            (void)__atomic_fetch_sub(&g_allocated,
                                     (size_t)freed * (size_t)page->slot_bytes,
                                     __ATOMIC_RELAXED);
        }
        if (new_live == 0) {
            page->slot_bytes = 0;
            page->live_count = 0;
            page->accounted_live = 0;
            page->free_head = NPL_BIBOP_NONE;
            memset(page->alloc_bits, 0, sizeof(page->alloc_bits));
            page->avail_next = g_boxed_free_pages;
            g_boxed_free_pages = page;
            continue;
        }
        page->live_count = new_live;
        page->accounted_live = new_live;
        if (page->free_head != NPL_BIBOP_NONE ||
            page->bump_idx < page->max_slots) {
            uint8_t sc = page->size_class;
            page->in_avail_list = 1;
            page->avail_next = g_boxed_avail[sc];
            g_boxed_avail[sc] = page;
        }
    }

    size_t warm = 0;
    for (NplBoxedPage *page = g_boxed_free_pages; page;
         page = page->avail_next) {
        if (warm < BOXED_MAX_WARM_FREE_PAGES) warm++;
        else boxed_decommit_tail(page);
    }
}

static size_t g_boxed_verify_missed = 0;
static int g_boxed_verify_report = 0;
static NplHeader *g_boxed_verify_holder = NULL;

static void verify_boxed_barrier_child(NplVal value)
{
    if (!npl_is_ptr(value)) return;
    if (!npl_gc_is_young_value_internal(value)) return;
    if (g_boxed_verify_report && g_boxed_verify_missed < 8)
        fprintf(stderr, "npl gc verify: old boxed-sc tag %u holds young value "
                "without a barrier\n", g_boxed_verify_holder->tag);
    g_boxed_verify_missed++;
}

size_t npl_boxed_verify_barriers(int report)
{
    g_boxed_verify_missed = 0;
    g_boxed_verify_report = report;
    for (NplBoxedPage *page = g_boxed_pages; page; page = page->next) {
        if (page->live_count == 0 || page->decommitted) continue;
        size_t words = ((size_t)page->bump_idx + 63u) / 64u;
        for (size_t w = page->first_slot / 64u; w < words; w++) {
            uint64_t bits = page->alloc_bits[w];
            while (bits) {
                unsigned bit = (unsigned)__builtin_ctzll(bits);
                bits &= bits - 1u;
                uint16_t idx = (uint16_t)(w * 64u + bit);
                NplHeader *hdr = (NplHeader *)(void *)boxed_slot_ptr(page, idx);
                if ((hdr->flags & (NPL_FLAG_OLD | NPL_FLAG_REMEMBERED)) !=
                    NPL_FLAG_OLD)
                    continue;
                g_boxed_verify_holder = hdr;
                npl_gc_visit_children_internal(hdr, verify_boxed_barrier_child);
            }
        }
    }
    return g_boxed_verify_missed;
}

static size_t g_boxed_dangling = 0;

static void verify_boxed_live_child(NplVal value)
{
    if (!npl_is_ptr(value)) return;
    if (npl_is_pair(value)) {
        NplPair *p = npl_pair_ptr(value);
        if (npl_bibop_find_live_pair(p, NULL) || npl_bibop_find_page(p) == NULL)
            return;
        g_boxed_dangling++;
        return;
    }
    NplHeader *child = npl_header(value);
    if (npl_heap_is_managed_object(child) ||
        !npl_heap_address_in_managed((uintptr_t)child))
        return;
    g_boxed_dangling++;
}

size_t npl_boxed_verify_heap(void)
{
    g_boxed_dangling = 0;
    for (NplBoxedPage *page = g_boxed_pages; page; page = page->next) {
        if (page->live_count == 0 || page->decommitted) continue;
        size_t words = ((size_t)page->bump_idx + 63u) / 64u;
        for (size_t w = page->first_slot / 64u; w < words; w++) {
            uint64_t bits = page->alloc_bits[w];
            while (bits) {
                unsigned bit = (unsigned)__builtin_ctzll(bits);
                bits &= bits - 1u;
                uint16_t idx = (uint16_t)(w * 64u + bit);
                NplHeader *hdr = (NplHeader *)(void *)boxed_slot_ptr(page, idx);
                npl_gc_visit_children_internal(hdr, verify_boxed_live_child);
            }
        }
    }
    return g_boxed_dangling;
}

size_t npl_boxed_reclaimed_bytes(void)
{
    return __atomic_load_n(&g_boxed_reclaimed_bytes, __ATOMIC_RELAXED);
}

void npl_boxed_diag_accumulate(NplBibopDiagStats *out)
{
    out->mapped_bytes +=
        __atomic_load_n(&g_boxed_mapped_pages, __ATOMIC_RELAXED) *
        NPL_BIBOP_PAGE_SIZE;
    out->reclaimed_bytes +=
        __atomic_load_n(&g_boxed_reclaimed_bytes, __ATOMIC_RELAXED);
    for (NplBoxedPage *page = __atomic_load_n(&g_boxed_pages, __ATOMIC_ACQUIRE);
         page; page = page->next) {
        if (page->decommitted) {
            out->committed_bytes += npl_os_page_size();
            out->free_pages++;
        } else {
            out->committed_bytes += NPL_BIBOP_PAGE_SIZE;
            if (page->live_count == 0) out->free_pages++;
            else if (page->in_young_list) out->young_pages++;
            else out->old_pages++;
        }
    }
}
