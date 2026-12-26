/*
 * bibop.h — 64 KiB aligned BIBOP pages for 16-byte headerless NplPair cells
 * and mostly-copying nursery collection.
 */
#ifndef NPL_BIBOP_H
#define NPL_BIBOP_H

#include "npl.h"
struct NplThreadContext;
#include <stddef.h>
#include <stdint.h>

#define NPL_BIBOP_PAGE_SHIFT 16u
#define NPL_BIBOP_PAGE_SIZE  (1u << NPL_BIBOP_PAGE_SHIFT) /* 64 KiB */
#define NPL_BIBOP_PAGE_MASK  (~(uintptr_t)(NPL_BIBOP_PAGE_SIZE - 1u))
#define NPL_BIBOP_SLOTS      (NPL_BIBOP_PAGE_SIZE / sizeof(NplPair)) /* 4096 */
#define NPL_BIBOP_WORDS      (NPL_BIBOP_SLOTS / 64u) /* 64 */
#define NPL_BIBOP_MAGIC      UINT64_C(0x4e504c4249424f50) /* "NPLBIBOP" */
#define NPL_BIBOP_NONE       0xffffu

typedef struct NplBibopPage NplBibopPage;

struct NplBibopPage {
    uint64_t magic;
    uint8_t is_old;
    uint8_t has_pinned;
    uint16_t live_count;
    uint16_t bump_idx;
    uint16_t free_head;
    uint16_t accounted_live;  /* live_count already flushed to g_live_objects */
    uint16_t pad0;
    uint32_t pad1;
    NplBibopPage *next;       /* all active BIBOP pages */
    NplBibopPage *avail_next; /* old pages with free slots / free pages */
    uint64_t alloc_bits[NPL_BIBOP_WORDS];
    uint64_t mark_bits[NPL_BIBOP_WORDS];
    uint64_t pin_bits[NPL_BIBOP_WORDS];
    uint64_t literal_bits[NPL_BIBOP_WORDS];
    uint64_t remembered_bits[NPL_BIBOP_WORDS];
    uint64_t forwarded_bits[NPL_BIBOP_WORDS];
    NplBibopPage *young_next; /* active young BIBOP pages */
    NplBibopPage *rem_next;   /* old BIBOP pages with remembered bits */
    uint8_t in_rem_list;      /* 1 when linked into g_bibop_rem_pages */
    uint8_t decommitted;      /* 1 when page body (past 4 KiB header) was decommitted */
};

#define NPL_BIBOP_FIRST_SLOT \
    ((uint16_t)((sizeof(NplBibopPage) + sizeof(NplPair) - 1u) / sizeof(NplPair)))

static inline NplBibopPage *npl_bibop_page_base(const void *ptr)
{
    return (NplBibopPage *)((uintptr_t)ptr & NPL_BIBOP_PAGE_MASK);
}

static inline uint16_t npl_bibop_slot_index(const void *ptr)
{
    return (uint16_t)(((uintptr_t)ptr & (NPL_BIBOP_PAGE_SIZE - 1u)) >> 4);
}

static inline NplPair *npl_bibop_slot_ptr(NplBibopPage *page, uint16_t idx)
{
    return (NplPair *)((unsigned char *)page + ((size_t)idx << 4));
}

static inline int npl_bibop_bit_test(const uint64_t *bits, uint16_t idx)
{
    return (int)((bits[idx >> 6] >> (idx & 63u)) & 1u);
}

static inline void npl_bibop_bit_set(uint64_t *bits, uint16_t idx)
{
    bits[idx >> 6] |= UINT64_C(1) << (idx & 63u);
}

static inline void npl_bibop_bit_clear(uint64_t *bits, uint16_t idx)
{
    bits[idx >> 6] &= ~(UINT64_C(1) << (idx & 63u));
}

static inline int npl_bibop_bit_test_atomic(const uint64_t *bits, uint16_t idx)
{
    uint64_t w = __atomic_load_n(&bits[idx >> 6], __ATOMIC_RELAXED);
    return (int)((w >> (idx & 63u)) & 1u);
}

static inline int npl_bibop_bit_set_atomic(uint64_t *bits, uint16_t idx)
{
    uint64_t mask = UINT64_C(1) << (idx & 63u);
    uint64_t prev = __atomic_fetch_or(&bits[idx >> 6], mask, __ATOMIC_RELAXED);
    return (prev & mask) != 0;
}

/* Segfault-safe O(1) lookup: returns NULL for static pairs or invalid pointers. */
NplBibopPage *npl_bibop_find_page(const void *ptr);
/* Returns page if ptr is a live allocated pair slot, else NULL. */
NplBibopPage *npl_bibop_find_live_pair(const void *ptr, uint16_t *out_idx);

/* Thread-local or locked young pair allocation. */
NplPair *npl_bibop_alloc_pair(void);
void npl_bibop_retire_thread_page(struct NplThreadContext *ctx);

/* Pair literal & write-barrier helpers. */
int npl_bibop_pair_is_literal(const NplPair *pair);
void npl_bibop_pair_set_literal(NplPair *pair);
void npl_bibop_pair_write_barrier(NplPair *pair, NplVal value);
void npl_bibop_pair_remember(NplBibopPage *page, uint16_t idx);

/* GC hooks (called with world stopped and heap lock held). */
void npl_bibop_gc_begin(int minor);
void npl_bibop_mark_pair(NplVal value, int pin);
int npl_bibop_drain_step(void);
void npl_bibop_mark_remembered(void);
void npl_bibop_minor_evacuate_and_sweep(size_t *out_survivor_bytes);
int npl_bibop_has_pinned_young_internal(void);
void npl_bibop_full_sweep(void);
void npl_bibop_forward_slot(NplVal *slot);
size_t npl_bibop_verify_barriers(int report);
size_t npl_bibop_verify_heap(int report);

/* Monotonic epoch bumped whenever minor GC evacuates young pairs. */
extern uint32_t npl_bibop_move_epoch;

typedef struct NplBibopDiagStats {
    size_t mapped_bytes;
    size_t committed_bytes;
    size_t young_pages;
    size_t old_pages;
    size_t free_pages;
    size_t pinned_pages;
    size_t remembered_pages;
    size_t reclaimed_bytes;
} NplBibopDiagStats;

void npl_bibop_diag_stats(NplBibopDiagStats *out);

#endif /* NPL_BIBOP_H */
