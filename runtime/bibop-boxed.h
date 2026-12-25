/*
 * bibop-boxed.h — 64 KiB aligned BIBOP size-class pages for small TAG_BOXED
 * objects (16 / 32 / 48 / 64 / 96 / 128 bytes), eliminating the 48-byte
 * NplAllocMeta per-object header overhead while preserving NplHeader layout,
 * generational write barriers, and OS physical page reclamation.
 */
#ifndef NPL_BIBOP_BOXED_H
#define NPL_BIBOP_BOXED_H

#include "npl.h"
#include "bibop.h"

struct NplThreadContext;

#define NPL_BOXED_SC_COUNT   6u
#define NPL_BOXED_MAX_BYTES  128u
#define NPL_BOXED_PAGE_MAGIC UINT64_C(0x4e504c424f585047) /* "NPLBOXPG" */

typedef struct NplBoxedPage NplBoxedPage;

struct NplBoxedPage {
    uint64_t magic;                /* +0 */
    uint8_t size_class;            /* +8 */
    uint8_t decommitted;           /* +9 */
    uint8_t in_young_list;         /* +10 */
    uint8_t in_avail_list;         /* +11 */
    uint16_t slot_bytes;           /* +12 */
    uint16_t first_slot;           /* +14 */
    uint16_t max_slots;            /* +16 */
    uint16_t live_count;           /* +18 */
    uint16_t bump_idx;             /* +20 */
    uint16_t free_head;            /* +22 */
    uint16_t accounted_live;       /* +24 */
    uint16_t young_slots_reserved; /* +26 */
    uint32_t pad0;                 /* +28 */
    NplBoxedPage *next;            /* +32: all mapped boxed pages */
    NplBoxedPage *avail_next;      /* +40: pages with free slots or free pool */
    NplBoxedPage *young_next;      /* +48: pages with young allocations */
    uint64_t alloc_bits[NPL_BIBOP_WORDS]; /* +56 */
    uint64_t mark_bits[NPL_BIBOP_WORDS];  /* +568 */
    uint64_t young_bits[NPL_BIBOP_WORDS]; /* +1080 */
};

/* Thread-local or locked allocation for aligned size in [16, 128]. */
void *npl_boxed_alloc(size_t aligned_size, int zero_payload);
void npl_boxed_retire_thread_pages(struct NplThreadContext *ctx);

/* O(1) segfault-safe queries for conservative scanning & heap verification. */
NplBoxedPage *npl_boxed_find_page(const void *ptr);
NplBoxedPage *npl_boxed_find_live(const void *ptr, uint16_t *out_idx);
int npl_boxed_address_in_page(uintptr_t address);

/* STW GC marking, parallel worklist claiming, forwarding, and sweeping. */
void npl_boxed_gc_begin(int minor);
int npl_boxed_mark_serial(NplHeader *hdr, int minor);
int npl_boxed_claim_atomic(NplHeader *hdr, int minor);
int npl_boxed_drain_step(void);
size_t npl_boxed_mark_len_internal(void);
size_t npl_boxed_take_mark_buf_internal(NplHeader ***out_buf);

typedef void (*NplBoxedSlotVisitor)(NplVal *slot);
void npl_boxed_visit_young_survivors(NplBoxedSlotVisitor visit_slot);
void npl_boxed_visit_all_live(NplBoxedSlotVisitor visit_slot);

void npl_boxed_sweep_minor(size_t *out_survivor_bytes, int poison_freed);
void npl_boxed_sweep_full(int poison_freed);

size_t npl_boxed_verify_barriers(int report);
size_t npl_boxed_verify_heap(void);
size_t npl_boxed_reclaimed_bytes(void);
void npl_boxed_diag_accumulate(NplBibopDiagStats *out);

#endif /* NPL_BIBOP_BOXED_H */
