/*
 * parameter_test.c — T4-D parameterization/thread-cell concurrency check.
 *
 * The test is deliberately not a single-thread loop:
 *   - four mutators install the same ordinary parameterization snapshot,
 *     create/read/write its cells, capture their current parameterization and
 *     clone legacy binding chains;
 *   - a collector thread forces full collections while they run;
 *   - the snapshot's default cell is first created concurrently, so the
 *     compare-and-swap insertion path and cell identity are exercised.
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
    long index = (long)argument;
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
    for (long i = 0; i < WORKERS; i++) {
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

    npl_gc_unroot(&g_snapshot);
    npl_gc_unroot(&g_legacy_chain);
    npl_gc_unroot(&g_legacy);
    npl_gc_unroot(&g_thread_parameter);
    npl_gc_unroot(&g_ordinary);
    printf("parameter_test: PASS\n");
    return 0;
}
