#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include "npl.h"

extern uint32_t npl_bibop_move_epoch;
extern NplVal _npl_dfn_direct_2dhold_2dpair(NplVal p);
extern NplVal _npl_dfn_direct_2dloop_2dpair(NplVal p, NplVal n);
extern NplVal _npl_fn_call_2ddirect_2draise_2dcaught(NplVal env, int64_t argc, NplVal *argv);
extern int64_t npl_helper_init(int64_t argc, char **argv);

#define XOR_MASK ((uintptr_t)0x5a5a5a5a5a5a5a5aULL)

static volatile uintptr_t g_old_inner_xored = 0;
static volatile size_t g_max_roots_inside = 0;

void npl_test_observe_inside_gc(size_t count) {
    if (count > g_max_roots_inside) g_max_roots_inside = count;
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

int main(void) {
    char *fake_argv[] = { "qbe_precise_gc_roots_test", NULL };
    npl_helper_init(1, fake_argv);

    /* Test 1: Direct call roots live young pair, unpinned inner pair relocates, root count restored */
    uint32_t roots_before = npl_gc_root_count_internal();
    uint64_t epoch_before = npl_bibop_move_epoch;
    g_max_roots_inside = 0;
    NplVal r1 = call_direct_hold_with_fresh_young_pair();
    uint32_t roots_after = npl_gc_root_count_internal();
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
    if (g_max_roots_inside <= roots_before) {
        fprintf(stderr, "FAIL test1: expected active GC root slot inside direct call (before=%u, max_inside=%zu)\n",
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
        fprintf(stderr, "FAIL test1: root count leaked (%u -> %u)\n", roots_before, roots_after);
        return 1;
    }
    printf("PASS test1 (direct call): relocated %p -> %p, epoch %llu -> %llu, roots %u -> max %zu -> %u\n",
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
    if (g_max_roots_inside <= roots_before) {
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
        fprintf(stderr, "FAIL test2: tail-loop root count leaked (%u -> %u)\n", roots_before, roots_after);
        return 1;
    }
    printf("PASS test2 (tail-recursive loop): relocated %p -> %p, epoch %llu -> %llu, roots %u -> max %zu -> %u\n",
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
    if (g_max_roots_inside <= roots_before) {
        fprintf(stderr, "FAIL test3: expected active GC root slot before exception\n");
        return 1;
    }
    if (roots_after != roots_before) {
        fprintf(stderr, "FAIL test3: exception exit root count leaked (%u -> %u)\n", roots_before, roots_after);
        return 1;
    }
    printf("PASS test3 (exception exit): caught exception, roots %u -> max %zu -> %u\n",
           roots_before, g_max_roots_inside, roots_after);

    printf("ALL QBE PRECISE GC ROOT TESTS PASSED\n");
    return 0;
}
