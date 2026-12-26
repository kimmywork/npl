/*
 * gc_bibop_boxed_test.c — Verifies BIBOP size-class small boxed allocation
 * (16/32/48/64/96/128 B without 48B NplAllocMeta), minor/full sweeps,
 * write barriers, parallel marking, and BIBOP pinned_young_list quarantine.
 */

#include "bibop.h"
#include "bibop-boxed.h"
#include "heap.h"
#include "npl.h"
#include <stdio.h>
#include <stdlib.h>

void npl_gc_collect_minor_internal(void);

static NplVal make_vec(int64_t len, NplVal fill)
{
    NplVal elems[32];
    for (int64_t i = 0; i < len && i < 32; i++) elems[i] = fill;
    return npl_make_vector(len, elems);
}

static void check(int cond, const char *msg)
{
    if (!cond) {
        fprintf(stderr, "gc_bibop_boxed_test FAIL: %s\n", msg);
        exit(1);
    }
}

#if defined(__clang__) || defined(__GNUC__)
__attribute__((noinline))
#endif
static void run_pinned_young_quarantine_phase(NplVal *holder_vec)
{
    /* Keep one young pair `pinned` on the live C stack (conservative root)
     * while filling the rest of its 64 KiB young BIBOP page with unpinned
     * live and dead pairs. */
    volatile NplVal pinned = npl_cons(npl_fixnum(777), npl_fixnum(888));
    NplPair *pinned_ptr = npl_pair_ptr((NplVal)pinned);
    NplBibopPage *orig_page = npl_bibop_find_page(pinned_ptr);
    check(orig_page != NULL && !orig_page->is_old, "pinned pair starts on young BIBOP page");

    /* Store pinned into an already-old boxed size-class vector to exercise
     * old->pinned_young barrier retention across minor collection. */
    npl_vector_set(*holder_vec, npl_fixnum(0), (NplVal)pinned);

    NplVal survivor_chain = npl_nil();
    npl_gc_root(&survivor_chain);
    for (int i = 0; i < 1200; i++) {
        survivor_chain = npl_cons(npl_fixnum(i), survivor_chain);
        (void)npl_cons(npl_fixnum(-i), npl_nil()); /* dead pair */
    }

    npl_gc_collect_minor_internal();
    check(npl_gc_verify_barriers(1) == 0, "zero missed barriers with pinned young page");
    check(npl_bibop_verify_heap(1) == 0, "zero dangling BIBOP pointers");

    /* The pinned page must remain quarantined in young generation (is_old == 0)
     * instead of whole-page promotion to old generation. */
    check(!orig_page->is_old, "pinned young BIBOP page was not whole-page promoted");
    check(npl_pair_ptr((NplVal)pinned) == pinned_ptr, "pinned pair did not move");
    check(npl_car((NplVal)pinned) == npl_fixnum(777), "pinned pair car intact");

    /* Unpinned live pairs on that same young page must have evacuated to old.
     * Note: the head of survivor_chain may sit in a C register and be pinned,
     * so check the bulk of the 1200-node list. */
    int evac_old = 0;
    for (NplVal cur = survivor_chain; npl_is_pair(cur); cur = npl_cdr(cur)) {
        NplBibopPage *p = npl_bibop_find_page(npl_pair_ptr(cur));
        if (p && p->is_old) evac_old++;
    }
    check(evac_old >= 1100, "unpinned pairs evacuated to old page");

    npl_gc_unroot(&survivor_chain);
}

#if defined(__clang__) || defined(__GNUC__)
__attribute__((noinline))
#endif
static void scrub_stack(void)
{
    volatile uintptr_t zeros[256];
    for (size_t i = 0; i < 256; i++) zeros[i] = 0;
    (void)zeros;
}

#if defined(__clang__) || defined(__GNUC__)
__attribute__((noinline))
#endif
static void allocate_and_drop_burst(void)
{
    NplVal burst = npl_nil();
    npl_gc_root(&burst);
    for (int i = 0; i < 60000; i++) {
        NplVal v = make_vec(6, npl_fixnum(i));
        burst = npl_cons(v, burst);
    }
    burst = npl_nil();
    npl_gc_unroot(&burst);
}

int main(void)
{
#ifdef _WIN32
    _putenv_s("NPL_GC_NURSERY_BYTES", "65536");
    _putenv_s("NPL_GC_NURSERY_FIXED", "1");
    _putenv_s("NPL_GC_MARK_THREADS", "2");
    _putenv_s("NPL_GC_PARALLEL_THRESHOLD", "64");
#else
    setenv("NPL_GC_NURSERY_BYTES", "65536", 1);
    setenv("NPL_GC_NURSERY_FIXED", "1", 1);
    setenv("NPL_GC_MARK_THREADS", "2", 1);
    setenv("NPL_GC_PARALLEL_THRESHOLD", "64", 1);
#endif
    npl_runtime_init();

    /* 1. Verify all 6 size classes (16, 32, 48, 64, 96, 128 B) land in
     * NplBoxedPage without 48B NplAllocMeta overhead. */
    NplVal roots[7];
    for (int i = 0; i < 7; i++) {
        roots[i] = npl_nil();
        npl_gc_root(&roots[i]);
    }

    roots[0] = npl_float(3.25);                  /* 16 B -> sc 0 */
    roots[1] = make_vec(2, npl_fixnum(10));      /* 32 B -> sc 1 */
    roots[2] = make_vec(4, npl_fixnum(20));      /* 48 B -> sc 2 */
    roots[3] = make_vec(6, npl_fixnum(30));      /* 64 B -> sc 3 */
    roots[4] = make_vec(10, npl_fixnum(40));     /* 96 B -> sc 4 */
    roots[5] = make_vec(14, npl_fixnum(50));     /* 128 B -> sc 5 */
    roots[6] = make_vec(20, npl_fixnum(60));     /* >128 B -> chunk */

    for (int i = 0; i < 6; i++) {
        uint16_t idx = 0;
        NplBoxedPage *bp = npl_boxed_find_live(npl_header(roots[i]), &idx);
        check(bp != NULL, "small boxed object allocated in NplBoxedPage");
        check(npl_heap_find_managed_meta(npl_header(roots[i])) == NULL,
              "small boxed object carries no 48B NplAllocMeta");
    }
    check(npl_heap_find_managed_meta(npl_header(roots[6])) != NULL,
          ">128B boxed object remains in chunk allocator");

    /* 2. Churn young small objects across minor & full GCs + parallel mark. */
    for (int round = 0; round < 4; round++) {
        for (int i = 0; i < 5000; i++) {
            NplVal tmp = make_vec(3, npl_float((double)i));
            if (i == 4999) npl_vector_set(roots[2], npl_fixnum(0), tmp);
        }
        npl_gc_collect_minor_internal();
        check(npl_gc_verify_barriers(1) == 0, "barriers clean after minor GC");
    }

    check((npl_header(roots[1])->flags & NPL_FLAG_OLD) != 0,
          "surviving boxed size-class object promoted to NPL_FLAG_OLD");

    /* 3. Exercise pinned_young_list quarantine and subsequent reclamation. */
    run_pinned_young_quarantine_phase(&roots[1]);
    scrub_stack();
    size_t minor_before = npl_gc_minor_collections();
    while (!npl_gc_minor_due_internal() &&
           npl_gc_minor_collections() == minor_before) {
        (void)npl_cons(npl_fixnum(0), npl_nil());
    }
    npl_gc_collect_minor_internal();
    check(npl_gc_minor_collections() > minor_before,
          "second minor GC ran after unpin");
    check(npl_gc_verify_barriers(1) == 0, "barriers clean after unpin minor GC");
    NplVal kept_pair = npl_vector_ref(roots[1], npl_fixnum(0));
    check(npl_car(kept_pair) == npl_fixnum(777) &&
          npl_cdr(kept_pair) == npl_fixnum(888),
          "formerly pinned pair survived via remembered old boxed vector");

    /* 4. Allocate a burst of size-class pages, drop them, and verify Full GC
     * sweeps & decommits excess free pages cleanly. */
    allocate_and_drop_burst();
    scrub_stack();
    npl_gc_collect();
    check(npl_boxed_verify_heap() == 0, "boxed size-class heap clean after full GC");
    check(npl_boxed_reclaimed_bytes() > 0, "excess boxed size-class pages decommitted");

    for (int i = 6; i >= 0; i--) npl_gc_unroot(&roots[i]);
    printf("gc_bibop_boxed_test: PASS\n");
    return 0;
}
