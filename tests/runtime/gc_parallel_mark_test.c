#define _POSIX_C_SOURCE 200809L
/* gc_parallel_mark_test.c — Stage 3B parallel STW marking acceptance & timing. */
#include "bibop.h"
#include "npl.h"
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#define FANOUT 64
#define LIST_LEN 1200

static uint64_t now_micros(void)
{
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000000ULL + (uint64_t)(ts.tv_nsec / 1000L);
}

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

size_t npl_gc_parallel_mark_threshold_internal(void);

int main(int argc, char **argv)
{
    if (argc == 2 && strcmp(argv[1], "--check-default-threshold") == 0) {
        size_t threshold = npl_gc_parallel_mark_threshold_internal();
        if (threshold != 8192u) {
            fprintf(stderr, "FAIL: expected default parallel mark threshold 8192, got %zu\n",
                    threshold);
            return 1;
        }
        puts("PASS gc_parallel_mark_test: default parallel mark threshold");
        return 0;
    }

    npl_runtime_init();

    /* Build a wide + deep mixed graph: FANOUT vectors, each holding LIST_LEN
     * nested pairs and boxed vectors (~150k+ live objects). */
    NplVal root = make_filled_vector(FANOUT, npl_false());
    npl_gc_root(&root);

    for (int b = 0; b < FANOUT; b++) {
        NplVal branch = make_filled_vector(LIST_LEN, npl_false());
        npl_vector_set(root, npl_fixnum(b), branch);
        NplVal list = npl_nil();
        npl_gc_root(&list);
        for (int i = 0; i < LIST_LEN; i++) {
            NplVal leaf = npl_cons(npl_fixnum(b), npl_fixnum(i));
            list = npl_cons(leaf, list);
            npl_vector_set(branch, npl_fixnum(i), leaf);
        }
        /* Keep list rooted in slot 0 as a pair with the original leaf. */
        npl_vector_set(branch, npl_fixnum(0),
                       npl_cons(npl_vector_ref(branch, npl_fixnum(0)), list));
        npl_gc_unroot(&list);
    }

    /* Run 5 full GCs and verify graph integrity after each. */
    uint64_t t0 = now_micros();
    for (int round = 0; round < 5; round++) {
        npl_gc_collect();
    }
    uint64_t elapsed = now_micros() - t0;

    for (int b = 0; b < FANOUT; b++) {
        NplVal branch = npl_vector_ref(root, npl_fixnum(b));
        NplVal slot0 = npl_vector_ref(branch, npl_fixnum(0));
        NplVal leaf0 = npl_car(slot0);
        if (npl_car(leaf0) != npl_fixnum(b) || npl_cdr(leaf0) != npl_fixnum(0)) {
            fprintf(stderr, "FAIL: corrupted branch %d slot 0\n", b);
            return 1;
        }
        NplVal leaf_last = npl_vector_ref(branch, npl_fixnum(LIST_LEN - 1));
        if (npl_car(leaf_last) != npl_fixnum(b) ||
            npl_cdr(leaf_last) != npl_fixnum(LIST_LEN - 1)) {
            fprintf(stderr, "FAIL: corrupted branch %d last slot\n", b);
            return 1;
        }
    }

    npl_gc_unroot(&root);
    printf("PASS gc_parallel_mark_test: live=%zu, 5 full GCs in %llu us\n",
           npl_gc_live_objects(), (unsigned long long)elapsed);
    return 0;
}
