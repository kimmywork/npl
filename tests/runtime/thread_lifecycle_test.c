/*
 * thread_lifecycle_test.c — substrate acceptance: 1:1 pthread start/join,
 * timeout with timeout-val, cooperative termination, mutex lock/unlock and
 * condition-variable signal/broadcast. C closures stand in for NPL thunks so
 * this harness needs no compiler or evaluator.
 */
#define _POSIX_C_SOURCE 200809L

#ifdef _WIN32
#include "os-win32.h"
#endif
#include "npl.h"
#include "thread-sched.h"
#include <stdio.h>
#include <unistd.h>

static int failures = 0;

#define CHECK(condition, message)                                            \
    do {                                                                      \
        if (!(condition)) {                                                   \
            fprintf(stderr, "FAIL: %s\n", (message));                         \
            failures++;                                                       \
        }                                                                     \
    } while (0)

/* A CPS thunk: argv[0] is the continuation; tail-call it with the result. */
static NplVal return_123(NplVal environment, int64_t argc, NplVal *argv)
{
    (void)environment;
    (void)argc;
    NplVal result = npl_fixnum(123);
    npl_tail_request_closure(argv[0], 1, &result);
    return npl_nil();
}

/* A long-running NPL computation: polls at safepoints so a cancellation
 * request can be observed without pthread_cancel. The loop is unbounded;
 * termination longjmps out of it. alarm() below guards the gate. */
static NplVal spin(NplVal environment, int64_t argc, NplVal *argv)
{
    (void)environment;
    (void)argc;
    for (;;) npl_safepoint_poll();
    return npl_nil();
}

static NplVal make_started(NplGenericFunction function, NplVal *thread_out)
{
    NplVal thunk = npl_make_closure(function, npl_nil(), 1);
    npl_gc_root(&thunk);
    NplVal thread = npl_thread_make_prim(thunk, npl_false());
    *thread_out = thread;
    npl_gc_unroot(&thunk);
    (void)npl_thread_start(thread);
    return thread;
}

static NplVal wait_for_mutex(NplVal mutex, int64_t argc, NplVal *argv)
{
    (void)argc;
    NplVal result = npl_mutex_lock(mutex, npl_false(), npl_false(), npl_fixnum(0));
    npl_tail_request_closure(argv[0], 1, &result);
    return npl_nil();
}

static void check_cancelled_waiter(NplVal mutex)
{
    NplVal thunk = npl_make_closure(wait_for_mutex, mutex, 1);
    npl_gc_root(&thunk);
    NplVal thread = npl_thread_make_prim(thunk, npl_false());
    npl_gc_root(&thread);
    npl_thread_start(thread);

    /* Check actual publication under the scheduler lock, not elapsed time. */
    int waiting;
    do {
        npl_sched_lock_enter();
        NplVal waiters = ((NplMutex *)npl_header(mutex))->waiters;
        waiting = npl_is_pair(waiters) && npl_car(waiters) == thread;
        npl_sched_lock_leave();
        if (!waiting) npl_thread_yield();
    } while (!waiting);

    npl_gc_collect();
    npl_thread_terminate(thread);
    npl_sched_lock_enter();
    int empty = npl_is_nil(((NplMutex *)npl_header(mutex))->waiters);
    npl_sched_lock_leave();
    CHECK(empty, "cancelled mutex waiter retires its link after GC");
    npl_gc_unroot(&thread);
    npl_gc_unroot(&thunk);
}

static NplVal wait_on_temporary_condvar(NplVal environment, int64_t argc,
                                       NplVal *argv)
{
    (void)environment;
    (void)argc;
    NplVal mutex = npl_mutex_make_prim(npl_false());
    npl_gc_root(&mutex);
    NplVal cv = npl_condvar_make_prim(npl_false());
    NplVal result = npl_mutex_unlock(mutex, cv, npl_false(), npl_fixnum(1));
    npl_gc_unroot(&mutex);
    npl_tail_request_closure(argv[0], 1, &result);
    return npl_nil();
}

static void check_condvar_wait_root(void)
{
    NplVal thread;
    make_started(wait_on_temporary_condvar, &thread);
    npl_gc_root(&thread);
    NplThread *waiter = (NplThread *)npl_header(thread);
    int waiting, rooted = 0;
    do {
        /* Look at the exact slots only, with the owner parked. A stray raw
         * pointer in a conservatively scanned register cannot pass this. */
        while (!npl_try_collect_lock()) npl_safepoint_poll();
        npl_gc_stop_world();
        NplThreadContext *context = waiter->context;
        waiting = context && context->blocked &&
                  waiter->wait_kind == NPL_WAIT_CONDVAR && waiter->wait_target;
        if (waiting) {
            NplVal target = (NplVal)(uintptr_t)waiter->wait_target | TAG_BOXED;
            for (int i = 0; i < context->root_count; i++)
                if (*context->roots[i] == target) rooted = 1;
        }
        npl_gc_start_world();
        npl_collect_unlock();
        if (!waiting) npl_thread_yield();
    } while (!waiting);
    CHECK(rooted, "native condvar wait owns an exact target root");
    npl_gc_collect();
    npl_thread_terminate(thread);
    npl_gc_unroot(&thread);
}

int main(void)
{
    /* Watchdog: if a wait never completes, do not hang the acceptance gate. */
#ifdef _WIN32
    npl_win32_alarm(30);
#else
    alarm(30);
#endif
    npl_runtime_init();

    /* Normal join result. */
    NplVal t1;
    make_started(return_123, &t1);
    npl_gc_root(&t1);
    NplVal result = npl_thread_join(t1, npl_false(), npl_false(),
                                    npl_fixnum(0));
    CHECK(result == npl_fixnum(123), "join returns the thunk result");
    NplVal current = npl_thread_current();
    CHECK(npl_thread_p(current) == npl_true(), "current-thread is a thread");
    CHECK(npl_thread_current() == current, "current-thread is eq? to itself");
    npl_gc_unroot(&t1);

    /* Join timeout with timeout-val returns the supplied value. */
    NplVal t2;
    make_started(spin, &t2);
    npl_gc_root(&t2);
    NplVal timed = npl_thread_join(t2, npl_fixnum(0), npl_fixnum(456),
                                   npl_fixnum(2));
    CHECK(timed == npl_fixnum(456), "join timeout returns timeout-val");
    /* Cooperative termination is acknowledged before it returns. */
    (void)npl_thread_terminate(t2);
    CHECK(((NplThread *)npl_header(t2))->state == NPL_THREAD_TERMINATED,
          "thread-terminate! completes before returning");
    CHECK(npl_terminated_thread_exception_p(
              ((NplThread *)npl_header(t2))->end_exception) == npl_true(),
          "terminated thread has a terminated-thread-exception");
    npl_gc_unroot(&t2);

    /* Mutex lock / unlock and state. */
    NplVal mutex = npl_mutex_make_prim(npl_false());
    npl_gc_root(&mutex);
    CHECK(npl_mutex_lock(mutex, npl_false(), npl_false(),
                         npl_fixnum(0)) == npl_true(), "mutex-lock! succeeds");
    CHECK(npl_mutex_state(mutex) == npl_thread_current(),
          "mutex-state reports the owner thread");
    check_cancelled_waiter(mutex);
    (void)npl_mutex_unlock(mutex, npl_false(), npl_false(), npl_fixnum(0));
    CHECK(npl_mutex_state(mutex) == npl_symbol("not-abandoned", 13),
          "mutex-unlock! makes the mutex unlocked/not-abandoned");
    /* A mutex lock with an already-reached timeout still succeeds when free. */
    CHECK(npl_mutex_lock(mutex, npl_fixnum(0), npl_false(),
                         npl_fixnum(1)) == npl_true(),
          "already-reached timeout checks sync conditions first");
    (void)npl_mutex_unlock(mutex, npl_false(), npl_false(), npl_fixnum(0));
    npl_gc_unroot(&mutex);

    /* Condition-variable signal/broadcast on an empty CV. */
    NplVal cv = npl_condvar_make_prim(npl_false());
    npl_gc_root(&cv);
    (void)npl_condvar_signal(cv);
    (void)npl_condvar_broadcast(cv);
    CHECK(npl_condvar_p(cv) == npl_true(), "condition-variable?");
    npl_gc_unroot(&cv);
    check_condvar_wait_root();

    /* sleep with an already-reached timeout does not block; yield returns. */
    (void)npl_thread_sleep(npl_fixnum(0));
    (void)npl_thread_yield();

    /* A collection after all threads terminated must keep objects alive. */
    npl_gc_collect();

    if (failures) {
        fprintf(stderr, "thread lifecycle: %d failure(s)\n", failures);
        return 1;
    }
    puts("PASS: SRFI 18 lifecycle, join timeout, termination, mutex, CV");
    return 0;
}
