#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include "npl.h"
#include "bibop.h"
#include "thread.h"

extern uint32_t npl_bibop_move_epoch;
extern NplVal _npl_dfn_direct_2dhold_2dpair(NplVal p);
extern NplVal _npl_dfn_direct_2dloop_2dpair(NplVal p, NplVal n);
extern NplVal _npl_fn_call_2ddirect_2draise_2dcaught(NplVal env, int64_t argc, NplVal *argv);
extern NplVal _npl_dfn_direct_2dswap4_2dloop(NplVal a, NplVal b, NplVal c, NplVal d);
extern NplVal _npl_fn_direct_2dcall_2dnested_2dcps(NplVal env, int64_t argc, NplVal *argv);
extern NplVal _npl_dfn_stack_2dalloc_2dloop(NplVal n, NplVal acc);
extern NplVal _npl_fn_call_2ddirect_2dbad_2dcar_2dcaught(NplVal env, int64_t argc, NplVal *argv);
extern NplVal _npl_fn_escape_2dk_2ddirect(NplVal env, int64_t argc, NplVal *argv);
extern NplVal _npl_fn_escape_2dk_2ddynamic_2dwind(NplVal env, int64_t argc, NplVal *argv);
extern NplVal _npl_dfn_direct_2dhold6(NplVal a, NplVal b, NplVal c, NplVal d, NplVal e, NplVal f);
extern NplVal _npl_fn_direct_2dnested_2dlambda_2dgc(NplVal env, int64_t argc, NplVal *argv);
extern NplVal _npl_dfn_direct_2dmake_2descaping_2dclosure(NplVal pair);
extern NplVal _npl_dfn_direct_2dsave_2dglobal_2dpair(NplVal pair);
extern NplVal _npl_dfn_direct_2dcollect_2dglobal_2dpair(void);
extern NplVal _npl_fn_direct_2dinvoke_2dgc_2dcallback(NplVal env, int64_t argc, NplVal *argv);
extern NplVal _npl_fn_direct_2dinvoke_2dgc_2dcallback_2dcaught(NplVal env, int64_t argc, NplVal *argv);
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

static NplVal make_nested_pair_xored(int64_t a, int64_t b, int64_t tag);

__attribute__((noinline))
static NplVal make_closure_with_young_capture(void) {
    return _npl_dfn_direct_2dmake_2descaping_2dclosure(
        make_nested_pair_xored(901, 902, 903));
}

NplVal npl_test_invoke_gc_callback(NplVal callback) {
    NPL_HANDLE_SCOPE(scope);
    NplHandle *saved = npl_handle_new(callback);
    return npl_apply_sync(npl_handle_get(saved), 0, NULL);
}

static NplVal invoke_through_ffi_caught(NplVal callback) {
    return npl_call_sync(_npl_fn_direct_2dinvoke_2dgc_2dcallback_2dcaught,
                         npl_false(), 1, &callback);
}

static NplVal invoke_through_ffi(NplVal callback) {
    return npl_call_sync(_npl_fn_direct_2dinvoke_2dgc_2dcallback,
                         npl_false(), 1, &callback);
}

static int check_escaping_closure_capture(const char *label,
                                          NplVal (*invoke)(NplVal)) {
    int roots_before = npl_gc_root_count_internal();
    NplVal closure = make_closure_with_young_capture();
    scrub_c_stack();
    uint32_t epoch_before = npl_bibop_move_epoch;
    NplVal capture = invoke(closure);
    NplVal pair = npl_is_pair(capture) ? npl_car(capture) : npl_false();
    if (!npl_is_pair(pair) || npl_car(pair) != npl_fixnum(901) ||
        npl_cdr(pair) != npl_fixnum(902) || npl_cdr(capture) != npl_fixnum(903) ||
        ((uintptr_t)pair ^ XOR_MASK) == g_old_inner_xored ||
        npl_bibop_move_epoch == epoch_before ||
        npl_gc_root_count_internal() != roots_before) {
        fprintf(stderr, "FAIL %s: closure capture (old=%p, result=%p, "
                "epoch=%u->%u, roots=%d->%d)\n",
                label, (void *)(g_old_inner_xored ^ XOR_MASK), (void *)(uintptr_t)pair,
                epoch_before, npl_bibop_move_epoch, roots_before,
                npl_gc_root_count_internal());
        return 0;
    }
    printf("PASS %s: capture relocated and root count restored\n", label);
    return 1;
}

__attribute__((noinline))
static NplVal make_nested_pair_xored(int64_t a, int64_t b, int64_t tag) {
    NplVal inner = npl_cons(npl_fixnum(a), npl_fixnum(b));
    g_old_inner_xored = ((uintptr_t)inner) ^ XOR_MASK;
    return npl_cons(inner, npl_fixnum(tag));
}

__attribute__((noinline))
static void save_young_global_pair(void) {
    _npl_dfn_direct_2dsave_2dglobal_2dpair(make_nested_pair_xored(911, 912, 913));
}

static int check_global_pair(void) {
    int roots_before = npl_gc_root_count_internal();
    save_young_global_pair();
    scrub_c_stack();
    uint32_t epoch_before = npl_bibop_move_epoch;
    NplVal saved = _npl_dfn_direct_2dcollect_2dglobal_2dpair();
    NplVal pair = npl_is_pair(saved) ? npl_car(saved) : npl_false();
    if (!npl_is_pair(pair) || npl_car(pair) != npl_fixnum(911) ||
        npl_cdr(pair) != npl_fixnum(912) || npl_cdr(saved) != npl_fixnum(913) ||
        ((uintptr_t)pair ^ XOR_MASK) == g_old_inner_xored ||
        npl_bibop_move_epoch == epoch_before ||
        npl_gc_root_count_internal() != roots_before) {
        fprintf(stderr, "FAIL test12: cross-library global root or relocation\n");
        return 0;
    }
    printf("PASS test12 (cross-library global): value relocated and root count restored\n");
    return 1;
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

static NplVal late_module_global;
static NplVal *const late_module_roots[] = { &late_module_global };

static void *initialize_late_module(void *unused) {
    (void)unused;
    (void)npl_thread_attach();
    npl_gc_register_roots_slice(late_module_roots, 1);
    late_module_global = make_nested_pair_xored(921, 922, 923);
    npl_thread_detach();
    return NULL;
}

static int check_detached_initializer(void) {
    pthread_t initializer;
    npl_gc_block_begin();
    int status = pthread_create(&initializer, NULL, initialize_late_module, NULL);
    if (status == 0) status = pthread_join(initializer, NULL);
    npl_gc_block_end();
    if (status != 0) {
        fprintf(stderr, "FAIL test15: initializer thread: %d\n", status);
        return 0;
    }
    npl_gc_collect();
    if (!npl_is_pair(late_module_global) ||
        !npl_bibop_find_live_pair(npl_pair_ptr(late_module_global), NULL) ||
        npl_cdr(late_module_global) != npl_fixnum(923) ||
        !npl_is_pair(npl_car(late_module_global)) ||
        !npl_bibop_find_live_pair(npl_pair_ptr(npl_car(late_module_global)), NULL) ||
        npl_car(npl_car(late_module_global)) != npl_fixnum(921) ||
        npl_cdr(npl_car(late_module_global)) != npl_fixnum(922)) {
        fprintf(stderr, "FAIL test15: global root lost on initializer detach\n");
        return 0;
    }
    printf("PASS test15 (late module global): root survives initializer detach\n");
    return 1;
}

__attribute__((noinline))
static void store_exempt_pair(volatile NplVal *exempt_buf, NplVal *exact_slot,
                              uintptr_t *xored_before_out) {
    NplVal pair = npl_cons(npl_fixnum(1601), npl_fixnum(1602));
    *exact_slot = pair;
    *xored_before_out = ((uintptr_t)pair) ^ XOR_MASK;
    exempt_buf[0] = pair;
    exempt_buf[1] = pair;
    exempt_buf[2] = npl_false();
    exempt_buf[3] = npl_false();
}

__attribute__((noinline))
static void exempt_range_inner(NplVal *exact_slot, uintptr_t *xored_before_out) {
    /* Place an unrooted raw pointer to a young pair inside an exempt stack buffer
     * while keeping the pair alive through *exact_slot. If conservative scanning
     * scanned the exempt buffer, the pair would be pinned and fail to relocate. */
    volatile NplVal exempt_buf[4];
    int saved_roots = npl_gc_root_count_internal();
    int exempt_before = npl_gc_exempt_count_internal();
    store_exempt_pair(exempt_buf, exact_slot, xored_before_out);
    npl_gc_exempt_range_internal((uintptr_t)&exempt_buf[0],
                                 (uintptr_t)(&exempt_buf[4]),
                                 saved_roots);
    if (npl_gc_exempt_count_internal() != exempt_before + 1) {
        fprintf(stderr, "FAIL test16: exempt_count did not increment\n");
        exit(1);
    }
    size_t minor_before = npl_gc_minor_collections();
    size_t full_before = npl_gc_collections();
    while (!npl_gc_minor_due_internal() &&
           npl_gc_minor_collections() == minor_before &&
           npl_gc_collections() == full_before)
        (void)npl_cons(npl_false(), npl_nil());
    if (npl_gc_minor_collections() == minor_before &&
        npl_gc_collections() == full_before)
        npl_gc_collect_minor_internal();
    npl_gc_restore_root_count_internal(saved_roots);
    if (npl_gc_minor_collections() == minor_before) {
        fprintf(stderr, "FAIL test16: expected minor GC during stack exemption\n");
        exit(1);
    }
    if (npl_gc_exempt_count_internal() != exempt_before) {
        fprintf(stderr, "FAIL test16: exempt_count not restored (%d != %d)\n",
                npl_gc_exempt_count_internal(), exempt_before);
        exit(1);
    }
}

static int check_exempt_frame_range(void) {
    if (npl_gc_nursery_bytes() == 0) {
        fprintf(stderr, "FAIL test16: minor GC requires an enabled nursery\n");
        return 0;
    }
    int roots_before = npl_gc_root_count_internal();
    int exempt_before = npl_gc_exempt_count_internal();
    NplVal exact_holder = npl_false();
    npl_gc_root(&exact_holder);
    uintptr_t xored_before = 0;
    uint32_t epoch_before = npl_bibop_move_epoch;
    exempt_range_inner(&exact_holder, &xored_before);
    uintptr_t addr_after = (uintptr_t)exact_holder;
    int ok = npl_is_pair(exact_holder) &&
             npl_car(exact_holder) == npl_fixnum(1601) &&
             npl_cdr(exact_holder) == npl_fixnum(1602) &&
             (addr_after ^ XOR_MASK) != xored_before &&
             npl_bibop_move_epoch != epoch_before &&
             npl_gc_exempt_count_internal() == exempt_before;
    npl_gc_unroot(&exact_holder);
    if (!ok || npl_gc_root_count_internal() != roots_before) {
        fprintf(stderr, "FAIL test16 (exempt frame range): old=%p new=%p epoch=%u->%u exempt=%d->%d\n",
                (void *)(xored_before ^ XOR_MASK), (void *)addr_after,
                epoch_before, npl_bibop_move_epoch,
                exempt_before, npl_gc_exempt_count_internal());
        return 0;
    }
    printf("PASS test16 (exempt frame range): unpinned relocation through exempt stack block & watermark unwind clean\n");
    return 1;
}

int main(void) {
    char *fake_argv[] = { "qbe_precise_gc_roots_test", NULL };
    npl_helper_init(1, fake_argv);
    size_t initial_nursery = npl_gc_nursery_bytes();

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

    /* Test 7: Pillar 1 - Stack allocation + Gojo last-use release in 50,000-iter loop */
    uint64_t epoch_t7_before = npl_bibop_move_epoch;
    NplVal r7 = _npl_dfn_stack_2dalloc_2dloop(npl_fixnum(50000), npl_fixnum(0));
    uint64_t epoch_t7_after = npl_bibop_move_epoch;
    /* Each iter adds ((n + n + 1) - (n + n + 2) + 3) = 2 -> 50000 * 2 = 100000 */
    if (!npl_is_fixnum(r7) || npl_fixnum_value(r7) != 100000) {
        fprintf(stderr, "FAIL test7: expected 100000, got %lld\n",
                (long long)(npl_is_fixnum(r7) ? npl_fixnum_value(r7) : -1));
        return 1;
    }
    if (epoch_t7_after != epoch_t7_before) {
        fprintf(stderr, "FAIL test7: stack-alloc loop triggered GC (%llu -> %llu)\n",
                (unsigned long long)epoch_t7_before, (unsigned long long)epoch_t7_after);
        return 1;
    }
    printf("PASS test7 (stack alloc + last-use free): 50,000 iters = 100000, 0 GCs\n");

    /* Test 8: Pillar 2 - Status-code primitive error propagation + exact root restoration */
    {
        NplVal out = npl_nil();
        NplVal p = npl_cons(npl_fixnum(42), npl_fixnum(99));
        if (npl_car_status(p, &out) != 0 || npl_fixnum_value(out) != 42) {
            fprintf(stderr, "FAIL test8: npl_car_status ok path failed\n");
            return 1;
        }
        if (npl_cdr_status(p, &out) != 0 || npl_fixnum_value(out) != 99) {
            fprintf(stderr, "FAIL test8: npl_cdr_status ok path failed\n");
            return 1;
        }
        if (npl_car_status(npl_fixnum(7), &out) == 0 ||
            !npl_is_boxed(out)) {
            fprintf(stderr, "FAIL test8: npl_car_status error path failed\n");
            return 1;
        }
        NplVal vargs[2] = { npl_fixnum(3), npl_fixnum(11) };
        NplVal v = npl_make_vector(2, vargs);
        if (npl_vector_length_status(v, &out) != 0 || npl_fixnum_value(out) != 2) {
            fprintf(stderr, "FAIL test8: npl_vector_length_status ok path failed\n");
            return 1;
        }
        if (npl_vector_ref_status(v, npl_fixnum(5), &out) == 0 ||
            !npl_is_boxed(out)) {
            fprintf(stderr, "FAIL test8: npl_vector_ref_status OOB error path failed\n");
            return 1;
        }
        roots_before = npl_gc_root_count_internal();
        g_max_roots_inside = 0;
        NplVal bad_arg = npl_fixnum(123);
        NplVal r8 = npl_call_sync(_npl_fn_call_2ddirect_2dbad_2dcar_2dcaught, npl_false(), 1, &bad_arg);
        roots_after = npl_gc_root_count_internal();
        if (r8 != npl_symbol("error-ok", 8) ||
            roots_after != roots_before ||
            (int)g_max_roots_inside <= roots_before) {
            fprintf(stderr, "FAIL test8: compiled bad-car guard failed (roots %d -> max %zu -> %d)\n",
                    roots_before, g_max_roots_inside, roots_after);
            return 1;
        }
        printf("PASS test8 (status-code error propagation): C API + compiled direct-entry car error clean, roots %d -> max %zu -> %d\n",
               roots_before, g_max_roots_inside, roots_after);
    }

    /* Test 9: Pillar 3 - Escape continuation direct jump + dynamic-wind full call/cc */
    {
        NplVal neg7 = npl_fixnum(-7);
        NplVal pos5 = npl_fixnum(5);
        NplVal r9a = npl_call_sync(_npl_fn_escape_2dk_2ddirect, npl_false(), 1, &neg7);
        NplVal r9b = npl_call_sync(_npl_fn_escape_2dk_2ddirect, npl_false(), 1, &pos5);
        NplVal neg4 = npl_fixnum(-4);
        NplVal r9c = npl_call_sync(_npl_fn_escape_2dk_2ddynamic_2dwind, npl_false(), 1, &neg4);
        /* escape-k-direct(-7)=70, escape-k-direct(5)=6, escape-k-dynamic-wind(-4)=20+1+10=31 */
        if (!npl_is_fixnum(r9a) || npl_fixnum_value(r9a) != 70 ||
            !npl_is_fixnum(r9b) || npl_fixnum_value(r9b) != 6 ||
            !npl_is_fixnum(r9c) || npl_fixnum_value(r9c) != 31) {
            fprintf(stderr, "FAIL test9: escape-k results wrong (%lld, %lld, %lld)\n",
                    (long long)npl_fixnum_value(r9a),
                    (long long)npl_fixnum_value(r9b),
                    (long long)npl_fixnum_value(r9c));
            return 1;
        }
        printf("PASS test9 (escape continuation direct jump): early=70, normal=6, dynamic-wind=31\n");
    }

    /* Test 10: Pillar 4 - >4 params (6 params) + nested direct-safe lambda exact GC roots */
    {
        roots_before = npl_gc_root_count_internal();
        g_max_roots_inside = 0;
        NplVal a = npl_cons(npl_fixnum(101), npl_fixnum(102));
        NplVal b = npl_cons(npl_fixnum(201), npl_fixnum(202));
        NplVal c = npl_cons(npl_fixnum(301), npl_fixnum(302));
        NplVal d = npl_cons(npl_fixnum(401), npl_fixnum(402));
        NplVal e = npl_cons(npl_fixnum(501), npl_fixnum(502));
        NplVal f = npl_cons(npl_fixnum(601), npl_fixnum(602));
        NplVal r10a = _npl_dfn_direct_2dhold6(a, b, c, d, e, f);
        roots_after = npl_gc_root_count_internal();
        if (!npl_is_pair(r10a) ||
            npl_fixnum_value(npl_car(npl_car(npl_car(r10a)))) != 101 ||
            npl_fixnum_value(npl_cdr(npl_cdr(npl_cdr(npl_cdr(r10a))))) != 602 ||
            (int)g_max_roots_inside < roots_before + 6 ||
            roots_after != roots_before) {
            fprintf(stderr, "FAIL test10a: 6-param direct entry failed (roots %d -> max %zu -> %d)\n",
                    roots_before, g_max_roots_inside, roots_after);
            return 1;
        }
        roots_before = npl_gc_root_count_internal();
        g_max_roots_inside = 0;
        NplVal args10[2] = {
            npl_cons(npl_fixnum(701), npl_fixnum(702)),
            npl_cons(npl_fixnum(801), npl_fixnum(802))
        };
        NplVal r10b = npl_call_sync(_npl_fn_direct_2dnested_2dlambda_2dgc, npl_false(), 2, args10);
        roots_after = npl_gc_root_count_internal();
        if (!npl_is_pair(r10b) ||
            npl_fixnum_value(npl_car(npl_car(r10b))) != 701 ||
            npl_fixnum_value(npl_cdr(npl_cdr(r10b))) != 802 ||
            roots_after != roots_before) {
            fprintf(stderr, "FAIL test10b: nested direct-safe lambda GC failed (roots %d -> %d)\n",
                    roots_before, roots_after);
            return 1;
        }
        printf("PASS test10 (extended precise GC roots): 6-param (max roots +%zu) + nested direct lambda clean\n",
               g_max_roots_inside - (size_t)roots_before);
    }

    if (!check_escaping_closure_capture("test11 (escaping closure)", npl_test_invoke_gc_callback) ||
        !check_global_pair() ||
        !check_escaping_closure_capture("test13 (FFI callback)", invoke_through_ffi)) return 1;
    {
        int handles_before = npl_handle_count_internal();
        NPL_HANDLE_SCOPE(surviving);
        NplHandle *outer = npl_handle_new(npl_fixnum(999));
        if (!check_escaping_closure_capture("test14 (FFI callback unwind)",
                                            invoke_through_ffi_caught) ||
            npl_handle_count_internal() != handles_before + 1 ||
            npl_ctx()->handle_scope != &surviving ||
            npl_handle_get(outer) != npl_fixnum(999)) {
            fprintf(stderr, "FAIL test14: FFI unwind leaked roots or handle scopes\n");
            return 1;
        }
    }
    if (!check_detached_initializer()) return 1;
    if (!check_exempt_frame_range()) return 1;
    const char *fixed = getenv("NPL_GC_NURSERY_FIXED");
    if (fixed && fixed[0] == '1' && fixed[1] == '\0' &&
        npl_gc_nursery_bytes() != initial_nursery) {
        fprintf(stderr, "FAIL: fixed nursery changed during collection\n");
        return 1;
    }
    printf("ALL QBE PRECISE GC ROOT TESTS PASSED\n");
    return 0;
}
