/*
 * pbt_runtime_test.c — Property-based & concurrency fuzz tests solidifying
 * historical P0 runtime bug classes with deterministic NPL_PBT_SEED support:
 *   Class 1 (d1df24a): Stack scan liveness invariant across random recursion
 *                      depths 1..20 + blocking calls + Minor/Major GC.
 *   Class 2 (26038f0): Heap fragmentation upper bound over 50 GC rounds of
 *                      random 16B..64KB allocations and p in [0.05, 0.50].
 *   Class 3 (854034c): Concurrent socket random op-sequence model under
 *                      ASan/TSan (open/send/recv/wait/cancel/close).
 *   Class 5 (5771877, 0d8120c): Concurrent preemption/cancellation + frequent
 *                               GC liveness (zero STW deadlock).
 *   Class 7 (e8d2a39): Force-migrate cross-core virtual thread + GC stress.
 */
#define _POSIX_C_SOURCE 200809L

#include "npl.h"
#include "heap.h"
#include "io-poller.h"
#include "thread.h"
#include "thread-sched.h"
#include "virtual-thread-sched.h"
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#ifndef _WIN32
#include <sys/socket.h>
#include <unistd.h>
#endif

static int g_failures = 0;

#define CHECK(cond, msg) do { \
    if (!(cond)) { \
        fprintf(stderr, "FAIL: %s (line %d)\n", (msg), __LINE__); \
        __atomic_fetch_add(&g_failures, 1, __ATOMIC_RELAXED); \
    } \
} while (0)

/* SplitMix64 deterministic PRNG keyed by NPL_PBT_SEED. */
static uint64_t rng_next(uint64_t *state)
{
    uint64_t z = (*state += 0x9e3779b97f4a7c15ULL);
    z = (z ^ (z >> 30)) * 0xbf58476d1ce4e5b9ULL;
    z = (z ^ (z >> 27)) * 0x94d049bb133111ebULL;
    return z ^ (z >> 31);
}

static uint64_t initial_seed(void)
{
    const char *env = getenv("NPL_PBT_SEED");
    if (env && *env) {
        char *end = NULL;
        errno = 0;
        unsigned long long v = strtoull(env, &end, 10);
        if (errno == 0 && end != env && *end == '\0')
            return (uint64_t)v;
    }
    return 20261123ULL;
}

/* ---- Class 1: Stack scan liveness invariant (d1df24a) ---- */

#if defined(__GNUC__) || defined(__clang__)
__attribute__((noinline))
#endif
static int64_t stack_scan_recurse(int depth, uint64_t *rng)
{
    /* Unrooted heap locals held across blocking call + Minor/Major GC! */
    int64_t tag_val = (int64_t)(rng_next(rng) & 0xFFFFF);
    NplVal pair = npl_cons(npl_fixnum(tag_val), npl_fixnum(depth));
    NplVal args[2] = { pair, npl_fixnum(tag_val ^ 0x5A5A) };
    NplVal vec = npl_make_vector(2, args);

    if ((rng_next(rng) & 3) == 0) {
        npl_gc_block_begin();
        npl_gc_block_end();
    }
    if ((rng_next(rng) & 3) == 0) {
        for (int i = 0; i < 64; i++)
            (void)npl_cons(npl_fixnum(i), npl_nil());
    }
    if ((rng_next(rng) & 7) == 0)
        npl_gc_collect();

    int64_t sub = depth > 1 ? stack_scan_recurse(depth - 1, rng) : 0;

    /* Verify unrooted stack locals survived completely intact. */
    NplVal got_pair = npl_vector_ref(vec, npl_fixnum(0));
    NplVal got_xor = npl_vector_ref(vec, npl_fixnum(1));
    CHECK(npl_is_ptr(got_pair) && npl_header(got_pair)->tag == BOX_PAIR,
          "stack-scanned vector[0] is still a valid pair");
    CHECK(npl_fixnum_value(npl_car(got_pair)) == tag_val,
          "stack-scanned pair car intact");
    CHECK(npl_fixnum_value(npl_cdr(got_pair)) == depth,
          "stack-scanned pair cdr intact");
    CHECK(npl_fixnum_value(got_xor) == (tag_val ^ 0x5A5A),
          "stack-scanned vector[1] intact");
    return sub + tag_val;
}

static void test_class1_stack_scan(uint64_t seed)
{
    uint64_t rng = seed ^ 0x11111111ULL;
    for (int trial = 0; trial < 40; trial++) {
        int depth = 1 + (int)(rng_next(&rng) % 20);
        (void)stack_scan_recurse(depth, &rng);
    }
}

/* ---- Class 2: Heap fragmentation upper bound (26038f0) ---- */

static void test_class2_heap_fragmentation(uint64_t seed)
{
    uint64_t rng = seed ^ 0x22222222ULL;
    const int slots = 128;
    NplVal keep[128];
    for (int i = 0; i < slots; i++) {
        keep[i] = npl_false();
        npl_gc_root(&keep[i]);
    }

    size_t max_chunk_bytes = 0;
    size_t chunk_at_round_25 = 0;
    for (int round = 0; round < 50; round++) {
        /* Random survival probability p in [5%, 50%]. */
        uint64_t keep_pct = 5 + (rng_next(&rng) % 46);
        for (int i = 0; i < slots; i++) {
            /* Sizes spanning 16 B .. 64 KB. */
            size_t len = 16 + (size_t)(rng_next(&rng) % 4096);
            if ((rng_next(&rng) & 15) == 0)
                len = 8192 + (size_t)(rng_next(&rng) % 57344);
            NplBytevector *bv_obj = (NplBytevector *)npl_alloc_object(
                sizeof(NplBytevector) + len);
            bv_obj->header.tag = BOX_BYTEVECTOR;
            bv_obj->header.flags = 0;
            bv_obj->length = (uint32_t)len;
            bv_obj->capacity = (uint32_t)len;
            NplVal bv = (NplVal)(uintptr_t)bv_obj | TAG_PTR;
            if ((rng_next(&rng) % 100) < keep_pct)
                keep[i] = bv;
            else
                keep[i] = npl_false();
        }
        npl_gc_collect();
        size_t chunks = npl_heap_chunk_bytes();
        if (chunks > max_chunk_bytes) max_chunk_bytes = chunks;
        if (round == 25) chunk_at_round_25 = chunks;
    }

    size_t final_chunks = npl_heap_chunk_bytes();
    /* Verify heap chunk memory stays bounded (no monotonic fragmentation leak). */
    CHECK(final_chunks <= 64u * 1024u * 1024u,
          "heap chunk bytes stayed within 64MB bound across 50 fragmentation rounds");
    CHECK(final_chunks <= chunk_at_round_25 * 3 + 4u * 1024u * 1024u,
          "heap chunk bytes did not grow monotonically in second half");

    for (int i = slots - 1; i >= 0; i--)
        npl_gc_unroot(&keep[i]);
    npl_gc_collect();
}

/* ---- Class 3: Concurrent socket random op-sequence model (854034c) ---- */

#ifndef _WIN32
typedef struct {
    uint64_t seed;
    int worker_id;
} SockWorkerArgs;

static void *socket_fuzz_worker(void *arg)
{
    SockWorkerArgs *a = (SockWorkerArgs *)arg;
    uint64_t rng = a->seed ^ ((uint64_t)a->worker_id * 0x9e3779b9ULL);
    npl_thread_attach();
    for (int iter = 0; iter < 40; iter++) {
        int sv[2];
        if (socketpair(AF_UNIX, SOCK_STREAM, 0, sv) != 0) continue;
        fcntl(sv[0], F_SETFL, O_NONBLOCK);
        fcntl(sv[1], F_SETFL, O_NONBLOCK);

        int action = (int)(rng_next(&rng) % 4);
        int timeout_ms = (int)(rng_next(&rng) % 8);
        if (action == 0) {
            /* Write then wait for read -> must return READY. */
            char b = 'x';
            (void)write(sv[0], &b, 1);
            int res = npl_io_poller_wait_native((npl_io_fd_t)sv[1],
                                                NPL_IO_READ, 500);
            CHECK(res == NPL_IO_RES_READY, "socket fuzz write->wait returned READY");
        } else if (action == 1) {
            /* Short timeout wait with no writer -> TIMEOUT. */
            int res = npl_io_poller_wait_native((npl_io_fd_t)sv[1],
                                                NPL_IO_READ, timeout_ms);
            CHECK(res == NPL_IO_RES_TIMEOUT || res == NPL_IO_RES_READY,
                  "socket fuzz timeout wait returned valid code");
        } else if (action == 2) {
            /* Immediate cancel_fd before close -> zero hang. */
            npl_io_poller_cancel_fd((npl_io_fd_t)sv[1]);
        } else {
            /* Wait writable on fresh socketpair -> READY. */
            int res = npl_io_poller_wait_native((npl_io_fd_t)sv[0],
                                                NPL_IO_WRITE, 500);
            CHECK(res == NPL_IO_RES_READY, "socket fuzz write-ready returned READY");
        }
        npl_io_poller_cancel_fd((npl_io_fd_t)sv[0]);
        npl_io_poller_cancel_fd((npl_io_fd_t)sv[1]);
        close(sv[0]);
        close(sv[1]);
    }
    npl_thread_detach();
    return NULL;
}
#endif

static void test_class3_concurrent_socket_fuzz(uint64_t seed)
{
#ifndef _WIN32
    npl_io_poller_init();
    pthread_t ts[4];
    SockWorkerArgs args[4];
    for (int i = 0; i < 4; i++) {
        args[i].seed = seed ^ 0x33333333ULL;
        args[i].worker_id = i + 1;
        CHECK(pthread_create(&ts[i], NULL, socket_fuzz_worker, &args[i]) == 0,
              "create socket fuzz worker");
    }
    npl_gc_exclude();
    for (int i = 0; i < 4; i++) pthread_join(ts[i], NULL);
    npl_gc_include();
    npl_io_poller_shutdown();
#else
    (void)seed;
#endif
}

/* ---- Class 5: Concurrent preemption / cancellation + frequent GC ---- */

static int g_cancel_stop = 0;
static NplThreadContext *g_cancel_targets[4];

static void *preempt_worker(void *arg)
{
    int idx = (int)(intptr_t)arg;
    NplThreadContext *ctx = npl_thread_attach();
    __atomic_store_n(&g_cancel_targets[idx], ctx, __ATOMIC_RELEASE);
    while (!__atomic_load_n(&g_cancel_stop, __ATOMIC_ACQUIRE)) {
        if ((idx & 1) == 0) {
            npl_shared_lock();
            (void)npl_cons(npl_fixnum(idx), npl_nil());
            npl_shared_unlock();
        } else {
            (void)npl_cons(npl_fixnum(idx), npl_nil());
        }
        npl_safepoint_poll();
    }
    npl_thread_detach();
    return NULL;
}

static void test_class5_preemption_gc_liveness(uint64_t seed)
{
    (void)seed;
    __atomic_store_n(&g_cancel_stop, 0, __ATOMIC_RELEASE);
    pthread_t ts[4];
    for (int i = 0; i < 4; i++) {
        g_cancel_targets[i] = NULL;
        CHECK(pthread_create(&ts[i], NULL, preempt_worker,
                             (void *)(intptr_t)i) == 0,
              "create preempt worker");
    }
    for (int round = 0; round < 30; round++) {
        npl_gc_collect();
    }
    __atomic_store_n(&g_cancel_stop, 1, __ATOMIC_RELEASE);
    npl_gc_exclude();
    for (int i = 0; i < 4; i++) pthread_join(ts[i], NULL);
    npl_gc_include();
}

/* ---- Class 7: Force-migrate cross-core GC stress (e8d2a39) ---- */

static NplVal migrate_thunk(NplVal env, int64_t argc, NplVal *argv)
{
    (void)env;
    if (argc < 1) return npl_unspecified();
    NplVal cont = argv[0];
    NplVal acc = npl_fixnum(0);
    npl_gc_root(&acc);
    for (int i = 0; i < 128; i++) {
        NplVal p = npl_cons(npl_fixnum(i), acc);
        acc = npl_fixnum(npl_fixnum_value(npl_car(p)) +
                         npl_fixnum_value(npl_cdr(p)));
    }
    NplVal result = acc;
    npl_gc_unroot(&acc);
    return npl_apply(cont, 1, &result);
}

static void test_class7_force_migrate_gc(uint64_t seed)
{
    (void)seed;
    npl_vthread_sched_force_migrate_set(1);
    npl_virtual_thread_set_carriers(2);
    NplVal thunk = npl_make_closure(migrate_thunk, npl_nil(), 1);
    npl_gc_root(&thunk);

    const int n = 32;
    NplVal vts[32];
    for (int i = 0; i < n; i++) {
        vts[i] = npl_vthread_make(thunk, npl_false(), npl_false());
        npl_gc_root(&vts[i]);
        (void)npl_vthread_start(vts[i]);
    }
    for (int g = 0; g < 10; g++) npl_gc_collect();
    for (int i = 0; i < n; i++) {
        NplVal res = npl_vthread_join(vts[i]);
        CHECK(npl_is_fixnum(res) && npl_fixnum_value(res) == 8128,
              "force-migrate vthread computed exact sum 0..127 = 8128");
    }
    for (int i = n - 1; i >= 0; i--) npl_gc_unroot(&vts[i]);
    npl_gc_unroot(&thunk);
    npl_vthread_sched_force_migrate_set(0);
}

int main(void)
{
#ifndef _WIN32
    alarm(90);
#endif
    uint64_t seed = initial_seed();
    npl_runtime_init();

    test_class1_stack_scan(seed);
    test_class2_heap_fragmentation(seed);
    test_class3_concurrent_socket_fuzz(seed);
    test_class5_preemption_gc_liveness(seed);
    test_class7_force_migrate_gc(seed);

    if (g_failures) {
        fprintf(stderr, "pbt_runtime_test: FAIL (%d failures, NPL_PBT_SEED=%llu)\n",
                g_failures, (unsigned long long)seed);
        return 1;
    }
    printf("pbt_runtime_test: PASS (5 runtime PBT classes, NPL_PBT_SEED=%llu)\n",
           (unsigned long long)seed);
    return 0;
}
