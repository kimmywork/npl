/*
 * hardening_test.c — Regression tests for Prompt #1 runtime safety & perf fixes:
 *   1. Concurrent NplHeader.flags atomic updates (string promotion, literal
 *      freeze, flag set/clear) under TSan.
 *   2. Static literals (symbol, keyword, string, pair) written into old-gen
 *      vector/record/hashtable do not grow the remembered set, while young
 *      heap-allocated immutable objects (hash-table-copy #f, freeze_literal)
 *      STILL trigger the write barrier and survive minor GC cleanly.
 *   3. GC-excluded thread guard in symbol.c aborts instead of racing STW
 *      retired-table reclamation.
 */
#define _POSIX_C_SOURCE 200809L

#include "npl.h"
#include "thread.h"
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifndef _WIN32
#include <sys/wait.h>
#include <unistd.h>
#endif

static int g_failures = 0;

#define CHECK(cond, msg) do { \
    if (!(cond)) { \
        fprintf(stderr, "FAIL: %s (line %d)\n", (msg), __LINE__); \
        g_failures++; \
    } \
} while (0)

/* ---- 1. Concurrent atomic NplHeader.flags updates ---- */

typedef struct {
    NplHeader *target;
    uint32_t bit;
    int iterations;
} FlagWorkerArgs;

static void *flag_worker(void *arg)
{
    FlagWorkerArgs *a = (FlagWorkerArgs *)arg;
    npl_thread_attach();
    for (int i = 0; i < a->iterations; i++) {
        npl_header_set_flag(a->target, a->bit);
        if ((npl_header_flags_load(a->target) & a->bit) == 0)
            __atomic_fetch_add(&g_failures, 1, __ATOMIC_RELAXED);
        npl_header_clear_flag(a->target, a->bit);
    }
    npl_thread_detach();
    return NULL;
}

static void test_atomic_header_flags(void)
{
    NplHeader hdr = { BOX_VECTOR, NPL_FLAG_OLD };
    FlagWorkerArgs a1 = { &hdr, NPL_FLAG_WIDE, 50000 };
    FlagWorkerArgs a2 = { &hdr, NPL_FLAG_OUT_OF_LINE, 50000 };
    FlagWorkerArgs a3 = { &hdr, NPL_FLAG_INITIAL_HANDLER, 50000 };
    pthread_t t1, t2, t3;
    CHECK(pthread_create(&t1, NULL, flag_worker, &a1) == 0, "create t1");
    CHECK(pthread_create(&t2, NULL, flag_worker, &a2) == 0, "create t2");
    CHECK(pthread_create(&t3, NULL, flag_worker, &a3) == 0, "create t3");
    npl_gc_exclude();
    pthread_join(t1, NULL);
    pthread_join(t2, NULL);
    pthread_join(t3, NULL);
    npl_gc_include();
    CHECK(npl_header_flags_load(&hdr) == NPL_FLAG_OLD,
          "NPL_FLAG_OLD preserved across concurrent flag set/clear");
}

/* ---- 2. Static literals skip write barrier; young heap immutables do not ---- */

typedef struct {
    NplHeader header;
    uint32_t length;
    uint32_t capacity;
    char data[16];
} StaticStringBox;

static StaticStringBox g_static_sym = {
    { BOX_SYMBOL, 0 }, 10, 11, "static_sym"
};
static StaticStringBox g_static_kw = {
    { BOX_KEYWORD, 0 }, 9, 10, "static_kw"
};
static StaticStringBox g_static_str = {
    { BOX_STRING, NPL_FLAG_LITERAL | NPL_FLAG_STATIC }, 10, 11, "static_str"
};
static NplPair g_static_pair = {
    0, 0
};

static void test_static_literal_write_barrier(void)
{
    NplVal static_sym = npl_intern_static_symbol(
        (NplVal)(uintptr_t)&g_static_sym | TAG_BOXED);
    NplVal static_kw = npl_intern_static_keyword(
        (NplVal)(uintptr_t)&g_static_kw | TAG_BOXED);
    NplVal static_str = (NplVal)(uintptr_t)&g_static_str | TAG_BOXED;
    g_static_pair.car = npl_fixnum(1);
    g_static_pair.cdr = npl_nil();
    NplVal static_lit = (NplVal)(uintptr_t)&g_static_pair | TAG_PAIR;

    CHECK((npl_header_flags_load(npl_header(static_sym)) & NPL_FLAG_LITERAL) != 0,
          "static symbol carries NPL_FLAG_LITERAL");
    CHECK((npl_header_flags_load(npl_header(static_kw)) & NPL_FLAG_LITERAL) != 0,
          "static keyword carries NPL_FLAG_LITERAL");

    /* Allocate container objects and promote them to old generation. */
    NplVal vec_args[4] = { npl_false(), npl_false(), npl_false(), npl_false() };
    NplVal old_vec = npl_make_vector(4, vec_args);
    npl_gc_root(&old_vec);
    NplVal rec_type = npl_record_type(static_sym, npl_fixnum(3));
    npl_gc_root(&rec_type);
    NplVal rec_args[4] = { rec_type, npl_false(), npl_false(), npl_false() };
    NplVal old_rec = npl_make_record(4, rec_args);
    npl_gc_root(&old_rec);
    NplVal old_ht = npl_make_hash_table(npl_fixnum(0), npl_false(),
                                        npl_false(), npl_fixnum(16));
    npl_gc_root(&old_ht);

    npl_gc_collect();

    CHECK((npl_header_flags_load(npl_header(old_vec)) & NPL_FLAG_OLD) != 0,
          "old_vec promoted to old generation");
    CHECK((npl_header_flags_load(npl_header(old_rec)) & NPL_FLAG_OLD) != 0,
          "old_rec promoted to old generation");
    CHECK((npl_header_flags_load(npl_header(old_ht)) & NPL_FLAG_OLD) != 0,
          "old_ht promoted to old generation");

    size_t before = npl_gc_remembered_count();
    for (int i = 0; i < 64; i++) {
        npl_vector_set(old_vec, npl_fixnum(0), static_sym);
        npl_vector_set(old_vec, npl_fixnum(1), static_kw);
        npl_vector_set(old_vec, npl_fixnum(2), static_str);
        npl_vector_set(old_vec, npl_fixnum(3), static_lit);

        npl_record_set(old_rec, rec_type, npl_fixnum(1), static_sym);
        npl_record_set(old_rec, rec_type, npl_fixnum(2), static_kw);
        npl_record_set(old_rec, rec_type, npl_fixnum(3), static_str);

        npl_hash_table_set(old_ht, static_sym, static_str);
        npl_hash_table_set(old_ht, static_kw, static_lit);

        /* Also exercise the atomic write barrier path directly. */
        npl_gc_write_barrier_atomic(npl_header(old_vec), static_sym);
        npl_gc_write_barrier_atomic(npl_header(old_vec), static_kw);
        npl_gc_write_barrier_atomic(npl_header(old_vec), static_str);
        npl_gc_write_barrier_atomic(npl_header(old_vec), static_lit);
    }
    size_t after = npl_gc_remembered_count();
    CHECK(after == before,
          "writing static symbol/keyword/string/literal into old containers does not grow remembered set");

    /* Soundness check: a YOUNG heap-allocated immutable object (frozen pair or
     * immutable hash-table copy) MUST still trigger the write barrier so minor
     * GC does not sweep it out from under old_vec. */
    NplVal young_frozen = npl_freeze_literal(npl_cons(npl_fixnum(42), npl_nil()));
    NplVal young_imm_ht = npl_hash_table_copy(old_ht, npl_false());
    npl_vector_set(old_vec, npl_fixnum(0), young_frozen);
    npl_vector_set(old_vec, npl_fixnum(1), young_imm_ht);
    CHECK(npl_gc_remembered_count() > before,
          "young heap immutable object still triggers write barrier");
    CHECK(npl_gc_verify_barriers(1) == 0,
          "barrier verification passes with young heap immutable in old_vec");

    npl_gc_unroot(&old_ht);
    npl_gc_unroot(&old_rec);
    npl_gc_unroot(&rec_type);
    npl_gc_unroot(&old_vec);
    npl_gc_collect();
}

/* Verify that the BIBOP bitmap walk still detects live, unremembered
 * pairs, but ignores the same slot once the proper store remembers it. */
static void test_pair_barrier_verifier(void)
{
    NplVal holder = npl_cons(npl_fixnum(1), npl_nil());
    npl_gc_root(&holder);
    npl_gc_collect();
    NplVal young = npl_cons(npl_fixnum(2), npl_nil());
    npl_gc_root(&young);
    npl_pair_ptr(holder)->car = young; /* Intentionally bypass the barrier. */
    CHECK(npl_gc_verify_barriers(0) == 1, "detect one missed pair barrier");
    npl_set_car(holder, young);
    CHECK(npl_gc_verify_barriers(0) == 0, "remembered pair passes verification");
    npl_gc_unroot(&young);
    npl_gc_unroot(&holder);
}

/* ---- 3. GC-excluded thread guard in symbol.c ---- */

static void test_symbol_gc_excluded_guard(void)
{
#ifndef _WIN32
    fflush(stdout);
    fflush(stderr);
    pid_t pid = fork();
    if (pid == 0) {
        /* Suppress fatal message noise on expected abort. */
        freopen("/dev/null", "w", stderr);
        npl_gc_exclude();
        (void)npl_symbol("excluded_lookup", 15);
        _exit(0);
    }
    CHECK(pid > 0, "fork succeeded for gc_excluded symbol guard test");
    int status = 0;
    CHECK(waitpid(pid, &status, 0) == pid, "waitpid succeeded");
    CHECK(WIFSIGNALED(status) && WTERMSIG(status) == SIGABRT,
          "npl_symbol on GC-excluded thread aborts with SIGABRT");
#endif
}

int main(void)
{
#ifndef _WIN32
    alarm(60);
#endif
    npl_runtime_init();
    test_atomic_header_flags();
    test_static_literal_write_barrier();
    test_pair_barrier_verifier();
    test_symbol_gc_excluded_guard();
    if (g_failures) {
        fprintf(stderr, "hardening_test: %d failure(s)\n", g_failures);
        return 1;
    }
    puts("hardening_test: PASS");
    return 0;
}
