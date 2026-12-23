/*
 * handle_pin_test.c — verify NplHandleScope and npl_gc_pin / npl_gc_unpin.
 */

#include "npl.h"
#include "thread.h"
#define CHECK(cond) do { if (!(cond)) { fprintf(stderr, "FAIL: %s:%d: %s\n", __FILE__, __LINE__, #cond); exit(1); } } while (0)
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>

static NplVal make_vec(int64_t len, int64_t fill)
{
    NplVal *args = (NplVal *)malloc((size_t)len * sizeof(NplVal));
    CHECK(args != NULL);
    for (int64_t i = 0; i < len; i++) {
        args[i] = npl_fixnum(fill);
    }
    NplVal v = npl_make_vector(len, args);
    free(args);
    return v;
}

static void test_nested_handle_scopes(void)
{
    int base = npl_handle_count_internal();
    NplHandle *first = NULL;
    {
        NPL_HANDLE_SCOPE(outer);
        first = npl_handle_new(npl_string("outer-str", 9));
        CHECK(npl_handle_count_internal() == base + 1);
        /* Cross multiple 64-slot blocks and verify pointer stability. */
        {
            NPL_HANDLE_SCOPE(inner);
            for (int i = 0; i < 150; i++) {
                NplHandle *h = npl_handle_new(npl_cons(npl_fixnum(i), npl_nil()));
                CHECK(h != NULL);
                CHECK(npl_fixnum_value(npl_pair_ptr(npl_handle_get(h))->car) == i);
            }
            CHECK(npl_handle_count_internal() == base + 151);
            npl_gc_collect();
            CHECK(npl_string_length(npl_handle_get(first)) == 9);
        }
        CHECK(npl_handle_count_internal() == base + 1);
        npl_gc_collect();
        CHECK(npl_string_length(npl_handle_get(first)) == 9);
    }
    CHECK(npl_handle_count_internal() == base);
}

static volatile uintptr_t old_handle_pair;
#define HANDLE_MASK UINT64_C(0x5a5a5a5a5a5a5a5a)

static __attribute__((noinline)) NplHandle *fresh_pair_handle(void)
{
    NplVal inner = npl_cons(npl_fixnum(304), npl_fixnum(402));
    old_handle_pair = (uintptr_t)inner ^ HANDLE_MASK;
    return npl_handle_new(npl_cons(inner, npl_nil()));
}

static __attribute__((noinline)) void scrub_handle_test_stack(void)
{
    volatile unsigned char bytes[1024];
    for (size_t i = 0; i < sizeof(bytes); ++i) bytes[i] = 0;
}

static void test_handle_forwarding(void)
{
    int before = npl_handle_count_internal();
    {
        NPL_HANDLE_SCOPE(scope);
        NplHandle *handle = fresh_pair_handle();
        scrub_handle_test_stack();
        /* A direct minor request is a no-op below half the nursery. */
        for (int i = 0; i < 65536; ++i)
            (void)npl_cons(npl_fixnum(i), npl_nil());
        npl_gc_collect_minor_internal();
        NplVal outer = npl_handle_get(handle);
        CHECK(npl_is_pair(outer) && npl_is_nil(npl_cdr(outer)));
        NplVal pair = npl_car(outer);
        CHECK(npl_is_pair(pair));
        CHECK(((uintptr_t)pair ^ HANDLE_MASK) != old_handle_pair);
        CHECK(npl_car(pair) == npl_fixnum(304) && npl_cdr(pair) == npl_fixnum(402));
    }
    CHECK(npl_handle_count_internal() == before);
}

static void test_pin_refcount_and_liveness(void)
{
    NplVal v = make_vec(64, 0x5a);
    CHECK(!npl_gc_is_pinned(v));
    CHECK(npl_gc_pin(v) == 1);
    CHECK(npl_gc_is_pinned(v));
    CHECK(npl_gc_pin(v) == 1);
    CHECK(npl_gc_is_pinned(v));

    /* Immediate values are no-ops for pinning. */
    CHECK(npl_gc_pin(npl_fixnum(42)) == 1);
    CHECK(!npl_gc_is_pinned(npl_fixnum(42)));
    npl_gc_unpin(npl_fixnum(42));

    npl_gc_collect();
    CHECK(npl_gc_is_pinned(v));
    CHECK(npl_fixnum_value(npl_vector_length(v)) == 64);

    npl_gc_unpin(v);
    CHECK(npl_gc_is_pinned(v));
    npl_gc_unpin(v);
    CHECK(!npl_gc_is_pinned(v));
    npl_gc_collect();
}

static void *worker_fn(void *arg)
{
    int id = *(int *)arg;
    npl_thread_attach();
    for (int iter = 0; iter < 40; iter++) {
        NPL_HANDLE_SCOPE(scope);
        NplHandle *h = npl_handle_new(npl_cons(npl_fixnum(id), npl_fixnum(iter)));
        NplVal bv = make_vec(32, id);
        CHECK(npl_gc_pin(bv) == 1);
        if ((iter % 10) == 0) npl_gc_maybe_collect();
        CHECK(npl_fixnum_value(npl_pair_ptr(npl_handle_get(h))->car) == id);
        CHECK(npl_fixnum_value(npl_vector_length(bv)) == 32);
        npl_gc_unpin(bv);
    }
    npl_thread_detach();
    return NULL;
}

int main(void)
{
    npl_runtime_init();
    test_nested_handle_scopes();
    test_handle_forwarding();
    test_pin_refcount_and_liveness();

    pthread_t threads[4];
    int ids[4] = {1, 2, 3, 4};
    for (int i = 0; i < 4; i++) {
        CHECK(pthread_create(&threads[i], NULL, worker_fn, &ids[i]) == 0);
    }
    /* A worker can collect while main is joining, especially at 4 KiB. */
    npl_gc_block_begin();
    for (int i = 0; i < 4; i++) {
        CHECK(pthread_join(threads[i], NULL) == 0);
    }
    npl_gc_block_end();
    npl_gc_collect();
    printf("PASS: handle_pin_test\n");
    return 0;
}
