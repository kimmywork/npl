/*
 * parameter_test.c — parameterization/thread-cell concurrency check.
 *
 * The test is deliberately not a single-thread loop:
 * - four mutators install the same ordinary parameterization snapshot,
 * create/read/write its cells, capture their current parameterization and
 * clone legacy binding chains;
 * - a collector thread forces full collections while they run;
 * - the snapshot's default cell is first created concurrently, so the
 * compare-and-swap insertion path and cell identity are exercised.
 *
 * Observable values are one of the values written by some worker; the test
 * does not depend on an interleaving.
 */
#define _POSIX_C_SOURCE 200809L
#include "npl.h"
#include "thread.h"
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>

#define WORKERS 4
#define ITERATIONS 300

static NplVal g_ordinary;
static NplVal g_thread_parameter;
static NplVal g_legacy;
static NplVal g_legacy_chain;
static NplVal g_snapshot;
static int g_started = 0;
static int g_stop = 0;

static void *mutator(void *argument)
{
    intptr_t index = (intptr_t)argument;
    (void)npl_thread_attach();
    while (!__atomic_load_n(&g_started, __ATOMIC_ACQUIRE)) {
    }
    for (int i = 0; i < ITERATIONS; i++) {
        NplVal old = npl_parameterization_enter(g_snapshot);
        npl_gc_root(&old);
        int64_t value = index * 1000 + i;
        (void)npl_parameter_set(g_ordinary, npl_fixnum(value));
        NplVal observed = npl_parameter_ref(g_ordinary);
        if (!npl_is_fixnum(observed)) {
            fprintf(stderr, "parameter_test: non-fixnum parameter value\n");
            exit(1);
        }
        (void)npl_parameter_set(g_thread_parameter,
                                npl_fixnum(value + 1));
        (void)npl_parameter_ref(g_thread_parameter);
        NplVal captured = npl_parameterization_capture();
        npl_gc_root(&captured);
        NplVal again = npl_parameterization_enter(captured);
        npl_gc_root(&again);
        (void)npl_parameterization_leave(again);
        npl_gc_unroot(&again);
        npl_gc_unroot(&captured);
        /* Read a source chain whose owner mutates the same binding. */
        NplVal clone = npl_clone_parameter_bindings(g_legacy_chain);
        npl_gc_root(&clone);
        npl_gc_unroot(&clone);
        (void)npl_parameterization_leave(old);
        npl_gc_unroot(&old);
    }
    npl_thread_detach();
    return NULL;
}

static void *collector(void *argument)
{
    (void)argument;
    (void)npl_thread_attach();
    while (!__atomic_load_n(&g_started, __ATOMIC_ACQUIRE)) {
    }
    while (!__atomic_load_n(&g_stop, __ATOMIC_ACQUIRE)) {
        npl_gc_collect();
#ifndef _WIN32
        struct timespec pause = { 0, 1000000 };
        nanosleep(&pause, NULL);
#endif
    }
    npl_thread_detach();
    return NULL;
}

static NplVal add_ten_converter(NplVal environment, int64_t argc, NplVal *argv)
{
    (void)environment;
    if (argc != 2 || !npl_is_fixnum(argv[0])) {
        fprintf(stderr, "parameter_test: bad converter call\n");
        exit(1);
    }
    NplVal result = npl_fixnum(npl_fixnum_value(argv[0]) + 10);
    npl_tail_request_closure(argv[1], 1, &result);
    return npl_nil();
}

static NplVal double_closure(NplVal environment, int64_t argc, NplVal *argv)
{
    (void)environment;
    if (argc != 2 || !npl_is_fixnum(argv[0])) {
        fprintf(stderr, "parameter_test: bad continuation target call\n");
        exit(1);
    }
    NplVal result = npl_fixnum(npl_fixnum_value(argv[0]) * 2);
    npl_tail_request_closure(argv[1], 1, &result);
    return npl_nil();
}

static void check_apply_sync_procedures(void)
{
    /* Parameter objects (including a CPS converter) and continuation objects
 * are valid procedures and must dispatch through npl_apply_sync. */
    NplVal converter = npl_make_closure(add_ten_converter, npl_nil(), 2);
    npl_gc_root(&converter);
    NplVal param = npl_make_parameter(converter, npl_fixnum(1));
    npl_gc_root(&param);
    if (npl_apply_sync(param, 0, NULL) != npl_fixnum(1)) {
        fprintf(stderr, "parameter_test: npl_apply_sync 0-arg parameter failed\n");
        exit(1);
    }
    NplVal arg = npl_fixnum(5);
    (void)npl_apply_sync(param, 1, &arg);
    if (npl_apply_sync(param, 0, NULL) != npl_fixnum(15)) {
        fprintf(stderr, "parameter_test: npl_apply_sync 1-arg parameter failed\n");
        exit(1);
    }
    NplVal target = npl_make_closure(double_closure, npl_nil(), 2);
    npl_gc_root(&target);
    NplVal cont = npl_continuation_make(target, npl_fixnum(0), npl_false(),
                                        npl_false(), npl_nil(), npl_false());
    npl_gc_root(&cont);
    NplVal cont_arg = npl_fixnum(21);
    if (npl_apply_sync(cont, 1, &cont_arg) != npl_fixnum(42)) {
        fprintf(stderr, "parameter_test: npl_apply_sync continuation failed\n");
        exit(1);
    }
    npl_gc_unroot(&cont);
    npl_gc_unroot(&target);
    npl_gc_unroot(&param);
    npl_gc_unroot(&converter);
}

/* stress test: owner mutates the SAME legacy bindings concurrently while
 * workers clone the owner's live chain for capture/inheritance and a collector
 * forces full GCs. Checks binding order, observed values, and isolation of
 * subsequent writes. */
static NplVal g_race_param_a;
static NplVal g_race_param_b;
static NplVal g_race_chain;
static int g_race_start = 0;

static NplVal make_singleton_vector(NplVal item)
{
    return npl_make_vector(1, &item);
}

static void *legacy_owner_writer(void *argument)
{
    (void)argument;
    (void)npl_thread_attach();
    /* Push three nested legacy bindings: outer A(777), middle B(222), inner A(111). */
    NplVal p1 = npl_cons(npl_fixnum(777), npl_fixnum(0));
    npl_gc_root(&p1);
    NplVal l1 = make_singleton_vector(g_race_param_a);
    npl_gc_root(&l1);
    NplVal v1 = make_singleton_vector(p1);
    npl_gc_root(&v1);
    NplVal f1 = make_singleton_vector(npl_false());
    npl_gc_root(&f1);
    (void)npl_parameters_enter(l1, v1, f1);

    NplVal p2 = npl_cons(npl_fixnum(222), npl_fixnum(0));
    npl_gc_root(&p2);
    NplVal l2 = make_singleton_vector(g_race_param_b);
    npl_gc_root(&l2);
    NplVal v2 = make_singleton_vector(p2);
    npl_gc_root(&v2);
    NplVal f2 = make_singleton_vector(npl_false());
    npl_gc_root(&f2);
    (void)npl_parameters_enter(l2, v2, f2);

    NplVal p3 = npl_cons(npl_fixnum(111), npl_fixnum(0));
    npl_gc_root(&p3);
    NplVal l3 = make_singleton_vector(g_race_param_a);
    npl_gc_root(&l3);
    NplVal v3 = make_singleton_vector(p3);
    npl_gc_root(&v3);
    NplVal f3 = make_singleton_vector(npl_false());
    npl_gc_root(&f3);
    (void)npl_parameters_enter(l3, v3, f3);

    g_race_chain = npl_ctx()->current_parameters;
    __atomic_store_n(&g_race_start, 1, __ATOMIC_RELEASE);
    for (int i = 1; i <= ITERATIONS * 4; i++) {
        NplVal va = npl_cons(npl_fixnum(111), npl_fixnum(i));
        npl_gc_root(&va);
        (void)npl_parameter_set(g_race_param_a, va);
        npl_gc_unroot(&va);
        NplVal vb = npl_cons(npl_fixnum(222), npl_fixnum(i));
        npl_gc_root(&vb);
        (void)npl_parameter_set(g_race_param_b, vb);
        npl_gc_unroot(&vb);
    }
    (void)npl_parameters_leave(f3);
    (void)npl_parameters_leave(f2);
    (void)npl_parameters_leave(f1);
    npl_gc_unroot(&f3);
    npl_gc_unroot(&v3);
    npl_gc_unroot(&l3);
    npl_gc_unroot(&p3);
    npl_gc_unroot(&f2);
    npl_gc_unroot(&v2);
    npl_gc_unroot(&l2);
    npl_gc_unroot(&p2);
    npl_gc_unroot(&f1);
    npl_gc_unroot(&v1);
    npl_gc_unroot(&l1);
    npl_gc_unroot(&p1);
    npl_thread_detach();
    return NULL;
}

static void *legacy_cloner_worker(void *argument)
{
    intptr_t index = (intptr_t)argument;
    (void)npl_thread_attach();
    while (!__atomic_load_n(&g_race_start, __ATOMIC_ACQUIRE)) {
    }
    for (int i = 0; i < ITERATIONS; i++) {
        NplVal clone = npl_clone_parameter_bindings(g_race_chain);
        npl_gc_root(&clone);
        /* Verify exact 3-node binding order: inner A, middle B, outer A. */
        NplParameterBinding *b0 = (NplParameterBinding *)npl_header(clone);
        NplParameterBinding *b1 = (NplParameterBinding *)npl_header(b0->parent);
        NplParameterBinding *b2 = (NplParameterBinding *)npl_header(b1->parent);
        if (b0->parameter != g_race_param_a ||
            b1->parameter != g_race_param_b ||
            b2->parameter != g_race_param_a ||
            !npl_is_nil(b2->parent)) {
            fprintf(stderr, "parameter_test: legacy clone corrupted binding order\n");
            exit(1);
        }
        NplVal v0 = npl_parameter_cell_value(b0->cell);
        NplVal v1 = npl_parameter_cell_value(b1->cell);
        NplVal v2 = npl_parameter_cell_value(b2->cell);
        if (!npl_is_ptr(v0) || npl_car(v0) != npl_fixnum(111) ||
            !npl_is_ptr(v1) || npl_car(v1) != npl_fixnum(222) ||
            !npl_is_ptr(v2) || npl_car(v2) != npl_fixnum(777)) {
            fprintf(stderr, "parameter_test: legacy clone observed corrupt value\n");
            exit(1);
        }
        /* Verify isolation: writing the clone's cell cannot be overwritten by
 * the owner and does not corrupt the owner's tag (111). */
        NplVal sentinel = npl_cons(npl_fixnum(9000 + index), npl_fixnum(i));
        npl_parameter_cell_set(b0->cell, sentinel);
        if (npl_parameter_cell_value(b0->cell) != sentinel) {
            fprintf(stderr, "parameter_test: legacy clone write not isolated\n");
            exit(1);
        }
        npl_gc_unroot(&clone);
    }
    npl_thread_detach();
    return NULL;
}

static void check_concurrent_legacy_owner_race(void)
{
    g_race_param_a = npl_make_parameter(npl_nil(), npl_fixnum(0));
    npl_gc_root(&g_race_param_a);
    g_race_param_b = npl_make_parameter(npl_nil(), npl_fixnum(0));
    npl_gc_root(&g_race_param_b);
    g_race_chain = npl_nil();
    npl_gc_root(&g_race_chain);
    g_race_start = 0;

    pthread_t owner;
    pthread_t cloners[WORKERS];
    pthread_t gc_thread;
    g_stop = 0;
    if (pthread_create(&owner, NULL, legacy_owner_writer, NULL) != 0) {
        fprintf(stderr, "parameter_test: owner pthread_create failed\n");
        exit(1);
    }
    for (intptr_t i = 0; i < WORKERS; i++) {
        if (pthread_create(&cloners[i], NULL, legacy_cloner_worker, (void *)i) != 0) {
            fprintf(stderr, "parameter_test: cloner pthread_create failed\n");
            exit(1);
        }
    }
    if (pthread_create(&gc_thread, NULL, collector, NULL) != 0) {
        fprintf(stderr, "parameter_test: race collector pthread_create failed\n");
        exit(1);
    }
    npl_gc_block_begin();
    pthread_join(owner, NULL);
    for (int i = 0; i < WORKERS; i++) pthread_join(cloners[i], NULL);
    __atomic_store_n(&g_stop, 1, __ATOMIC_RELEASE);
    pthread_join(gc_thread, NULL);
    npl_gc_block_end();

    npl_gc_unroot(&g_race_chain);
    npl_gc_unroot(&g_race_param_b);
    npl_gc_unroot(&g_race_param_a);
}

int main(void)
{
    npl_runtime_init();
    g_ordinary = npl_make_parameter_kind(
        npl_fixnum(NPL_PARAMETER_ORDINARY), npl_nil(), npl_fixnum(0));
    npl_gc_root(&g_ordinary);
    g_thread_parameter = npl_make_parameter_kind(
        npl_fixnum(NPL_PARAMETER_THREAD), npl_nil(), npl_fixnum(0));
    npl_gc_root(&g_thread_parameter);
    g_legacy = npl_make_parameter(npl_nil(), npl_fixnum(7));
    npl_gc_root(&g_legacy);
    (void)npl_parameter_set(g_legacy, npl_fixnum(7));
    g_legacy_chain = npl_clone_parameter_bindings(npl_ctx()->current_parameters);
    npl_gc_root(&g_legacy_chain);

    /* Capture before the parameter has a cell in this parameterization. */
    g_snapshot = npl_parameterization_capture();
    npl_gc_root(&g_snapshot);

    pthread_t workers[WORKERS];
    pthread_t gc_thread;
    for (intptr_t i = 0; i < WORKERS; i++) {
        if (pthread_create(&workers[i], NULL, mutator, (void *)i) != 0) {
            fprintf(stderr, "parameter_test: pthread_create failed\n");
            return 1;
        }
    }
    if (pthread_create(&gc_thread, NULL, collector, NULL) != 0) {
        fprintf(stderr, "parameter_test: collector pthread_create failed\n");
        return 1;
    }
    __atomic_store_n(&g_started, 1, __ATOMIC_RELEASE);
    /* A blocking pthread_join is not a poll site: publish this thread as
 * blocked for the collector before waiting. */
    npl_gc_block_begin();
    for (int i = 0; i < WORKERS; i++) pthread_join(workers[i], NULL);
    __atomic_store_n(&g_stop, 1, __ATOMIC_RELEASE);
    pthread_join(gc_thread, NULL);
    npl_gc_block_end();

    /* The concurrent first access must have produced one shared default
 * cell: capture and the surrounding mapping retain the same identity,
 * including a cell first installed later by another thread. */
    NplVal old = npl_parameterization_enter(g_snapshot);
    npl_gc_root(&old);
    NplVal seen = npl_parameter_ref(g_ordinary);
    (void)npl_parameterization_leave(old);
    npl_gc_unroot(&old);
    if (!npl_is_fixnum(seen) || npl_fixnum_value(seen) == 0) {
        fprintf(stderr, "parameter_test: snapshot default cell not shared\n");
        return 1;
    }
    if (npl_parameter_ref(g_ordinary) != seen) {
        fprintf(stderr, "parameter_test: snapshot lost its surrounding "
                        "parameterization\n");
        return 1;
    }

    check_apply_sync_procedures();
    check_concurrent_legacy_owner_race();

    npl_gc_unroot(&g_snapshot);
    npl_gc_unroot(&g_legacy_chain);
    npl_gc_unroot(&g_legacy);
    npl_gc_unroot(&g_thread_parameter);
    npl_gc_unroot(&g_ordinary);
    printf("parameter_test: PASS\n");
    return 0;
}
