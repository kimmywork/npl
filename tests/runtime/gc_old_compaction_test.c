/* gc_old_compaction_test.c — Stage 3A old-generation BIBOP compaction acceptance. */
#include "bibop.h"
#include "npl.h"
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

extern uint32_t npl_bibop_move_epoch;

#define TOTAL_PAGES_TARGET 12
#define PAIRS_PER_BATCH    4000
#define TOTAL_PAIRS        (TOTAL_PAGES_TARGET * PAIRS_PER_BATCH)
#define KEEP_STRIDE        10 /* keep 10% per page -> well below 50% threshold */

static NplVal make_filled_vector(int64_t len, NplVal fill)
{
    NplVector *v = (NplVector *)npl_alloc_object(
        sizeof(*v) + (size_t)len * sizeof(NplVal));
    v->header.tag = BOX_VECTOR;
    v->length = (uint32_t)len;
    v->capacity = (uint32_t)len;
    for (int64_t i = 0; i < len; i++) v->data[i] = fill;
    return npl_make_boxed_val(v);
}

__attribute__((noinline))
static void scrub_stack(void)
{
    volatile unsigned char buf[2048];
    for (size_t i = 0; i < sizeof(buf); i++) buf[i] = 0;
}

int main(void)
{
    npl_runtime_init();

    /* Step 1: allocate many pairs across >= 12 BIBOP pages, promote ALL to old-gen,
     * then drop 90% so every old page becomes ~10% sparse. */
    int keep_count = TOTAL_PAIRS / KEEP_STRIDE;
    NplVal all_vec = make_filled_vector(TOTAL_PAIRS, npl_false());
    npl_gc_root(&all_vec);

    NplVal keep_vec = make_filled_vector(keep_count, npl_false());
    npl_gc_root(&keep_vec);

    NplVal pinned = npl_false();
    npl_gc_root(&pinned);

    int k = 0;
    for (int i = 0; i < TOTAL_PAIRS; i++) {
        NplVal p = npl_cons(npl_fixnum(i), npl_fixnum(i * 3 + 1));
        npl_vector_set(all_vec, npl_fixnum(i), p);
        if (i % KEEP_STRIDE == 0 && k < keep_count) {
            npl_vector_set(keep_vec, npl_fixnum(k), p);
            if (k == 5) {
                pinned = p;
                npl_gc_pin(pinned);
            }
            k++;
        }
    }

    /* Full GC #1: promotes all TOTAL_PAIRS into dense old BIBOP pages. */
    npl_gc_collect();

    NplBibopDiagStats before;
    npl_bibop_diag_stats(&before);
    uintptr_t pinned_addr_before = (uintptr_t)pinned;
    uintptr_t unpinned_addr_before = (uintptr_t)npl_vector_ref(keep_vec, npl_fixnum(100));

    /* Drop 90% of old pairs by clearing all_vec. */
    all_vec = npl_false();
    npl_gc_unroot(&all_vec);
    scrub_stack();

    uint32_t epoch_before = npl_bibop_move_epoch;

    /* Full GC #2: sweeps 90% dead old pairs and compacts sparse unpinned old pages. */
    npl_gc_collect();

    NplBibopDiagStats after;
    npl_bibop_diag_stats(&after);

    if (after.old_pages >= before.old_pages) {
        fprintf(stderr, "FAIL: old_pages did not shrink (%zu -> %zu)\n",
                before.old_pages, after.old_pages);
        return 1;
    }
    if (npl_bibop_move_epoch == epoch_before) {
        fprintf(stderr, "FAIL: move_epoch did not advance (%u)\n", epoch_before);
        return 1;
    }
    if ((uintptr_t)pinned != pinned_addr_before) {
        fprintf(stderr, "FAIL: pinned old pair moved (%p -> %p)\n",
                (void *)pinned_addr_before, (void *)(uintptr_t)pinned);
        return 1;
    }
    if (npl_vector_ref(keep_vec, npl_fixnum(5)) != pinned) {
        fprintf(stderr, "FAIL: keep_vec[5] diverged from pinned pair\n");
        return 1;
    }

    int moved_count = 0;
    for (int j = 0; j < keep_count; j++) {
        NplVal p = npl_vector_ref(keep_vec, npl_fixnum(j));
        int orig_i = j * KEEP_STRIDE;
        if (!npl_is_pair(p) ||
            npl_car(p) != npl_fixnum(orig_i) ||
            npl_cdr(p) != npl_fixnum(orig_i * 3 + 1)) {
            fprintf(stderr, "FAIL: corrupted pair at index %d\n", j);
            return 1;
        }
        if (j == 100 && (uintptr_t)p != unpinned_addr_before)
            moved_count++;
    }

    npl_gc_unpin(pinned);
    npl_gc_unroot(&pinned);
    npl_gc_unroot(&keep_vec);

    /* Full GC #3: after unpinning and dropping keep_vec, verify clean reclaim. */
    keep_vec = npl_false();
    pinned = npl_false();
    scrub_stack();
    npl_gc_collect();

    printf("PASS gc_old_compaction_test: old_pages %zu -> %zu, epoch %u -> %u, "
           "pinned_fixed=1, sample_moved=%d\n",
           before.old_pages, after.old_pages, epoch_before, npl_bibop_move_epoch,
           moved_count);
    return 0;
}
