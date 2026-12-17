#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include "npl.h"
#include "thread.h"

extern uint32_t npl_bibop_move_epoch;
extern NplVal _npl_dfn_direct_2dhold_2dpair(NplVal p);
extern NplVal _npl_dfn_direct_2dloop_2dpair(NplVal p, NplVal n);
extern NplVal _npl_fn_call_2ddirect_2draise_2dcaught(NplVal env, int64_t argc, NplVal *argv);
extern NplVal _npl_dfn_direct_2dswap4_2dloop(NplVal a, NplVal b, NplVal c, NplVal d);
extern NplVal _npl_fn_direct_2dcall_2dnested_2dcps(NplVal env, int64_t argc, NplVal *argv);
extern int64_t npl_helper_init(int64_t argc, char **argv);

#define XOR_MASK ((uintptr_t)0x5a5a5a5a5a5a5a5aULL)

static volatile uintptr_t g_old_inner_xored = 0;
static volatile size_t g_max_roots_inside = 0;

void npl_test_observe_inside_gc(int count) {
    if (count > 0) {
        size_t cur = (size_t)count;
        size_t prev = __atomic_load_n(&g_max_roots_inside, __ATOMIC_RELAXED);
        while (cur > prev &&
               !__atomic_compare_exchange_n(&g_max_roots_inside, &prev, cur, 0,
                                            __ATOMIC_RELAXED, __ATOMIC_RELAXED)) {
        }
    }
}

__attribute__((noinline))
static void scrub_c_stack(void) {
    volatile unsigned char buf[1024];
    for (size_t i = 0; i < sizeof(buf); i++) buf[i] = 0;
}

__attribute__((noinline))
static NplVal make_nested_pair_xored(int64_t a, int64_t b, int64_t tag) {
    NplVal inner = npl_cons(npl_fixnum(a), npl_fixnum(b));
    g_old_inner_xored = ((uintptr_t)inner) ^ XOR_MASK;
    return npl_cons(inner, npl_fixnum(tag));
}

__attribute__((noinline))
static NplVal call_direct_hold_with_fresh_young_pair(void) {
    NplVal p = make_nested_pair_xored(111, 222, 901);
    scrub_c_stack();
    return _npl_dfn_direct_2dhold_2dpair(p);
}

__attribute__((noinline))
static NplVal call_direct_loop_with_fresh_young_pair(void) {
    NplVal p = make_nested_pair_xored(333, 444, 902);
    scrub_c_stack();
    return _npl_dfn_direct_2dloop_2dpair(p, npl_fixnum(4));
}

__attribute__((noinline))
static NplVal call_direct_exception_with_fresh_young_pair(void) {
    NplVal p = make_nested_pair_xored(555, 666, 903);
    scrub_c_stack();
    return npl_call_sync(_npl_fn_call_2ddirect_2draise_2dcaught, npl_false(), 1, &p);
}

__attribute__((noinline))
static NplVal call_direct_swap4_with_fresh_young_pairs(void) {
    NplVal a = npl_cons(npl_cons(npl_fixnum(10), npl_fixnum(11)), npl_fixnum(4));
    NplVal b = npl_cons(npl_cons(npl_fixnum(20), npl_fixnum(21)), npl_fixnum(0));
    NplVal c = npl_cons(npl_cons(npl_fixnum(30), npl_fixnum(31)), npl_fixnum(0));
    NplVal d = npl_cons(npl_cons(npl_fixnum(40), npl_fixnum(41)), npl_fixnum(0));
    g_old_inner_xored = ((uintptr_t)npl_car(a)) ^ XOR_MASK;
    scrub_c_stack();
    return _npl_dfn_direct_2dswap4_2dloop(a, b, c, d);
}

__attribute__((noinline))
static NplVal call_direct_nested_cps_with_fresh_young_pair(void) {
    NplVal p = make_nested_pair_xored(777, 888, 905);
    scrub_c_stack();
    return npl_call_sync(_npl_fn_direct_2dcall_2dnested_2dcps, npl_false(), 1, &p);
}

struct ThreadStressArg {
    int tid;
    int failed;
};

static void *mt_stress_worker(void *raw) {
    struct ThreadStressArg *arg = (struct ThreadStressArg *)raw;
    (void)npl_thread_attach();
    int roots_before = npl_gc_root_count_internal();
    for (int iter = 0; iter < 5; iter++) {
        int64_t k1 = (int64_t)(arg->tid * 100 + iter);
        int64_t k2 = k1 + 1000;
        NplVal p = npl_cons(npl_cons(npl_fixnum(k1), npl_fixnum(k2)), npl_fixnum(iter));
        NplVal r = _npl_dfn_direct_2dloop_2dpair(p, npl_fixnum(2));
        if (!npl_is_pair(r) || !npl_is_pair(npl_car(r)) ||
            npl_fixnum_value(npl_car(npl_car(r))) != k1 ||
            npl_fixnum_value(npl_cdr(npl_car(r))) != k2 ||
            npl_fixnum_value(npl_cdr(r)) != iter) {
            arg->failed = 1;
            break;
        }
    }
    if (npl_gc_root_count_internal() != roots_before) {
        arg->failed = 2;
    }
    npl_thread_detach();
    return NULL;
}

int main(void) {
    char *fake_argv[] = { "qbe_precise_gc_roots_test", NULL };
    npl_helper_init(1, fake_argv);

    /* Test 1: Direct call roots live young pair, unpinned inner pair relocates, root count restored */
    int roots_before = npl_gc_root_count_internal();
    uint64_t epoch_before = npl_bibop_move_epoch;
    g_max_roots_inside = 0;
    NplVal r1 = call_direct_hold_with_fresh_young_pair();
    int roots_after = npl_gc_root_count_internal();
    uint64_t epoch_after = npl_bibop_move_epoch;

    if (!npl_is_pair(r1) || !npl_is_pair(npl_car(r1))) {
        fprintf(stderr, "FAIL test1: result is not a nested pair\n");
        return 1;
    }
    NplVal inner1 = npl_car(r1);
    uintptr_t old_addr1 = g_old_inner_xored ^ XOR_MASK;
    uintptr_t new_addr1 = (uintptr_t)inner1;
    if (npl_fixnum_value(npl_car(inner1)) != 111 ||
        npl_fixnum_value(npl_cdr(inner1)) != 222 ||
        npl_fixnum_value(npl_cdr(r1)) != 901) {
        fprintf(stderr, "FAIL test1: pair contents corrupted\n");
        return 1;
    }
    if ((int)g_max_roots_inside <= roots_before) {
        fprintf(stderr, "FAIL test1: expected active GC root slot inside direct call (before=%d, max_inside=%zu)\n",
                roots_before, g_max_roots_inside);
        return 1;
    }
    if (new_addr1 == old_addr1 || epoch_after <= epoch_before) {
        fprintf(stderr, "FAIL test1: inner young pair did NOT relocate (%p -> %p, epoch %llu->%llu)\n",
                (void *)old_addr1, (void *)new_addr1,
                (unsigned long long)epoch_before, (unsigned long long)epoch_after);
        return 1;
    }
    if (roots_after != roots_before) {
        fprintf(stderr, "FAIL test1: root count leaked (%d -> %d)\n", roots_before, roots_after);
        return 1;
    }
    printf("PASS test1 (direct call): relocated %p -> %p, epoch %llu -> %llu, roots %d -> max %zu -> %d\n",
           (void *)old_addr1, (void *)new_addr1,
           (unsigned long long)epoch_before, (unsigned long long)epoch_after,
           roots_before, g_max_roots_inside, roots_after);

    /* Test 2: Tail-recursive loop carries young pair across minor GC iterations */
    roots_before = npl_gc_root_count_internal();
    epoch_before = npl_bibop_move_epoch;
    g_max_roots_inside = 0;
    NplVal r2 = call_direct_loop_with_fresh_young_pair();
    roots_after = npl_gc_root_count_internal();
    epoch_after = npl_bibop_move_epoch;

    if (!npl_is_pair(r2) || !npl_is_pair(npl_car(r2))) {
        fprintf(stderr, "FAIL test2: result is not a nested pair\n");
        return 1;
    }
    NplVal inner2 = npl_car(r2);
    uintptr_t old_addr2 = g_old_inner_xored ^ XOR_MASK;
    uintptr_t new_addr2 = (uintptr_t)inner2;
    if (npl_fixnum_value(npl_car(inner2)) != 333 ||
        npl_fixnum_value(npl_cdr(inner2)) != 444 ||
        npl_fixnum_value(npl_cdr(r2)) != 902) {
        fprintf(stderr, "FAIL test2: tail-loop pair contents corrupted\n");
        return 1;
    }
    if ((int)g_max_roots_inside <= roots_before) {
        fprintf(stderr, "FAIL test2: expected active GC root slot inside tail loop\n");
        return 1;
    }
    if (new_addr2 == old_addr2 || epoch_after <= epoch_before) {
        fprintf(stderr, "FAIL test2: tail-loop inner young pair did NOT relocate (%p -> %p, epoch %llu->%llu)\n",
                (void *)old_addr2, (void *)new_addr2,
                (unsigned long long)epoch_before, (unsigned long long)epoch_after);
        return 1;
    }
    if (roots_after != roots_before) {
        fprintf(stderr, "FAIL test2: tail-loop root count leaked (%d -> %d)\n", roots_before, roots_after);
        return 1;
    }
    printf("PASS test2 (tail-recursive loop): relocated %p -> %p, epoch %llu -> %llu, roots %d -> max %zu -> %d\n",
           (void *)old_addr2, (void *)new_addr2,
           (unsigned long long)epoch_before, (unsigned long long)epoch_after,
           roots_before, g_max_roots_inside, roots_after);

    /* Test 3: Exception exit restores root slot count */
    roots_before = npl_gc_root_count_internal();
    g_max_roots_inside = 0;
    NplVal r3 = call_direct_exception_with_fresh_young_pair();
    roots_after = npl_gc_root_count_internal();
    if (npl_symbol_predicate(r3) != npl_true()) {
        fprintf(stderr, "FAIL test3: expected caught symbol\n");
        return 1;
    }
    if ((int)g_max_roots_inside <= roots_before) {
        fprintf(stderr, "FAIL test3: expected active GC root slot before exception\n");
        return 1;
    }
    if (roots_after != roots_before) {
        fprintf(stderr, "FAIL test3: exception exit root count leaked (%d -> %d)\n", roots_before, roots_after);
        return 1;
    }
    printf("PASS test3 (exception exit): caught exception, roots %d -> max %zu -> %d\n",
           roots_before, g_max_roots_inside, roots_after);

    /* Test 4: 4-parameter cyclic swap self-tail-recursion across 4 minor GCs */
    roots_before = npl_gc_root_count_internal();
    g_max_roots_inside = 0;
    NplVal r4 = call_direct_swap4_with_fresh_young_pairs();
    roots_after = npl_gc_root_count_internal();
    if (!npl_is_pair(r4) || !npl_is_pair(npl_car(r4)) || !npl_is_pair(npl_cdr(r4))) {
        fprintf(stderr, "FAIL test4: malformed 4-param swap result\n");
        return 1;
    }
    /* After 4 iterations of (a,b,c,d) -> (d',c,b,a), inner pairs return to (a,b,c,d) order */
    NplVal ab = npl_car(r4);
    NplVal cd = npl_cdr(r4);
    NplVal ra = npl_car(ab), rb = npl_cdr(ab), rc = npl_car(cd), rd = npl_cdr(cd);
    if (npl_fixnum_value(npl_car(npl_car(ra))) != 10 ||
        npl_fixnum_value(npl_car(npl_car(rb))) != 20 ||
        npl_fixnum_value(npl_car(npl_car(rc))) != 30 ||
        npl_fixnum_value(npl_car(npl_car(rd))) != 40) {
        fprintf(stderr, "FAIL test4: 4-param swap contents corrupted\n");
        return 1;
    }
    if ((int)g_max_roots_inside < roots_before + 4) {
        fprintf(stderr, "FAIL test4: expected >=4 active root slots (before=%d, max=%zu)\n",
                roots_before, g_max_roots_inside);
        return 1;
    }
    if (roots_after != roots_before) {
        fprintf(stderr, "FAIL test4: 4-param swap root count leaked (%d -> %d)\n", roots_before, roots_after);
        return 1;
    }
    printf("PASS test4 (4-param swap tail loop): all 4 pairs intact, roots %d -> max %zu -> %d\n",
           roots_before, g_max_roots_inside, roots_after);

    /* Test 5: Direct function invoking a nested CPS lambda across minor GC */
    roots_before = npl_gc_root_count_internal();
    g_max_roots_inside = 0;
    NplVal r5 = call_direct_nested_cps_with_fresh_young_pair();
    roots_after = npl_gc_root_count_internal();
    if (!npl_is_pair(r5) || !npl_is_pair(npl_car(r5)) ||
        npl_fixnum_value(npl_car(npl_car(r5))) != 777 ||
        npl_fixnum_value(npl_cdr(npl_car(r5))) != 888 ||
        npl_fixnum_value(npl_cdr(r5)) != 905) {
        fprintf(stderr, "FAIL test5: nested CPS pair corrupted\n");
        return 1;
    }
    if (roots_after != roots_before) {
        fprintf(stderr, "FAIL test5: nested CPS root count leaked (%d -> %d)\n", roots_before, roots_after);
        return 1;
    }
    printf("PASS test5 (direct -> nested CPS lambda): pair intact, roots %d -> max %zu -> %d\n",
           roots_before, g_max_roots_inside, roots_after);

    /* Test 6: Multi-threaded concurrent STW minor GC stress with exact root slots */
    roots_before = npl_gc_root_count_internal();
    pthread_t threads[3];
    struct ThreadStressArg args[3];
    for (int i = 0; i < 3; i++) {
        args[i].tid = i + 1;
        args[i].failed = 0;
        if (pthread_create(&threads[i], NULL, mt_stress_worker, &args[i]) != 0) {
            fprintf(stderr, "FAIL test6: pthread_create failed\n");
            return 1;
        }
    }
    npl_gc_block_begin();
    for (int i = 0; i < 3; i++) {
        pthread_join(threads[i], NULL);
    }
    npl_gc_block_end();
    for (int i = 0; i < 3; i++) {
        if (args[i].failed != 0) {
            fprintf(stderr, "FAIL test6: worker %d failed with code %d\n", i + 1, args[i].failed);
            return 1;
        }
    }
    roots_after = npl_gc_root_count_internal();
    if (roots_after != roots_before) {
        fprintf(stderr, "FAIL test6: MT stress root count leaked (%d -> %d)\n", roots_before, roots_after);
        return 1;
    }
    printf("PASS test6 (multi-threaded STW GC stress): 3 threads x 5 iters clean, roots %d -> %d\n",
           roots_before, roots_after);

    printf("ALL QBE PRECISE GC ROOT TESTS PASSED\n");
    return 0;
}
