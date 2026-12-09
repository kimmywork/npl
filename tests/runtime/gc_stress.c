/* gc_stress.c — Phase 3 collector acceptance. */

#include "heap.h"
#include "npl.h"
#include <stdio.h>

#define ALLOCATIONS 1000000
#define RETAIN_EVERY 10000

/* A freed block of 1 MiB or more has to come back out of the top free bin.
 * take_free_block starts one bin above the one holding the request, because a
 * log bin holds a range and its blocks may be too small -- but for a request
 * that already lands in the top bin there is no bin above it, and skipping
 * left every such block unusable, so each iteration mapped a fresh chunk. */
static int large_block_reuse(void)
{
    const int64_t length = 1024 * 1024;
    npl_gc_collect();
    size_t before = npl_heap_chunk_count();
    for (int i = 0; i < 8; i++) {
        NplVal block = npl_make_string(npl_fixnum(length), npl_char('a'));
        npl_gc_root(&block);
        npl_gc_collect();   /* frees the previous iteration's block */
        npl_gc_unroot(&block);
    }
    npl_gc_collect();
    size_t after = npl_heap_chunk_count();
    if (after > before + 2) {
        fprintf(stderr, "gc stress: large blocks were not reused "
                        "(chunks %zu -> %zu)\n", before, after);
        return 1;
    }
    return 0;
}

/* The nursery has to follow the survival rate: a cycle that keeps most of
 * what it scanned must make the next nursery larger, or the collector copies
 * the same live data again and again. The configured size is the floor. */
static int nursery_grows_with_survivors(void)
{
    size_t before = npl_gc_nursery_bytes();
    NplVal hold = npl_nil();
    npl_gc_root(&hold);
    /* Roughly 600 KiB of live pairs, allocated young, so the next minor
     * collection sees them as survivors. */
    for (int i = 0; i < 20000; i++)
        hold = npl_cons(npl_fixnum(i), hold);
    /* Unrooted garbage that drives young bytes past the nursery trigger. */
    for (int i = 0; i < 40000; i++)
        (void)npl_cons(npl_fixnum(i), npl_nil());
    size_t after = npl_gc_nursery_bytes();
    npl_gc_unroot(&hold);
    return after > before;
}

int main(void)
{
    npl_runtime_init();

    NplVal retained = npl_nil();
    NplVal garbage = npl_nil();
    npl_gc_root(&retained);

    for (int i = 0; i < ALLOCATIONS; i++) {
        garbage = npl_cons(npl_fixnum(i), npl_nil());
        if (i % RETAIN_EVERY == 0)
            retained = npl_cons(npl_fixnum(i), retained);
    }

    /* Keep the final temporary conservative root intentional and collect. */
    npl_gc_collect();

    int retained_count = 0;
    for (NplVal it = retained; !npl_is_nil(it); it = npl_cdr(it))
        retained_count++;

    size_t allocated = npl_gc_allocated();
    size_t live = npl_gc_live_objects();
    size_t collections = npl_gc_collections();

    if (retained_count != ALLOCATIONS / RETAIN_EVERY) {
        fprintf(stderr, "gc stress: retained list corrupted (%d)\n", retained_count);
        return 1;
    }
    if (collections == 0) {
        fprintf(stderr, "gc stress: automatic collection never ran\n");
        return 1;
    }
    if (allocated >= 4u * 1024u * 1024u || live >= 50000u) {
        fprintf(stderr, "gc stress: heap not reclaimed (bytes=%zu live=%zu)\n",
                allocated, live);
        return 1;
    }

    if (large_block_reuse() != 0) return 1;
    if (!nursery_grows_with_survivors()) {
        fprintf(stderr, "gc stress: nursery did not grow with survivors "
                        "(%zu bytes)\n", npl_gc_nursery_bytes());
        return 1;
    }

    npl_gc_unroot(&retained);
    printf("PASS: 1000000 allocations, %zu collections, %zu minor collections, "
           "%zu live objects, %zu bytes, large blocks reused\n",
           collections, npl_gc_minor_collections(), live, allocated);
    (void)garbage;
    return 0;
}
