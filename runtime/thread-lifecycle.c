/*
 * thread-lifecycle.c — T2 (SRFI 18) 1:1 pthread substrate.
 *
 * Thread creation, start, join, yield, sleep and cooperative termination;
 * mutexes, condition variables, abandoned mutexes and timeout handling.
 * One scheduler lock and condvar serialize every state transition; waits
 * park through the T1.3 safe blocked-state transition so the collector can
 * stop the world without waiting on a blocked mutator.
 */
#define _POSIX_C_SOURCE 200809L

#include "npl.h"
#include "io-poller.h"
#include "thread.h"
#include "thread-sched.h"
#include <errno.h>
#include <sched.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

static int tagged(NplVal value, uint32_t tag)
{
    return npl_is_boxed(value) && npl_header(value)->tag == tag;
}

static int require_thread_status(NplVal value, const char *who,
                                 NplThread **thread_out, NplVal *err_out)
{
    if (!tagged(value, BOX_THREAD)) {
        *err_out = npl_make_error_object_internal("error", who,
                                                  "expected a thread", value);
        return 1;
    }
    *thread_out = (NplThread *)npl_header(value);
    return 0;
}

static int require_mutex_status(NplVal value, const char *who,
                                NplMutex **mutex_out, NplVal *err_out)
{
    if (!tagged(value, BOX_MUTEX)) {
        *err_out = npl_make_error_object_internal("error", who,
                                                  "expected a mutex", value);
        return 1;
    }
    *mutex_out = (NplMutex *)npl_header(value);
    return 0;
}

static int require_condvar_status(NplVal value, const char *who,
                                  NplCondvar **cv_out, NplVal *err_out)
{
    if (!tagged(value, BOX_CONDVAR)) {
        *err_out = npl_make_error_object_internal(
            "error", who, "expected a condition variable", value);
        return 1;
    }
    *cv_out = (NplCondvar *)npl_header(value);
    return 0;
}

static void raise_object(NplVal object)
{
    if (!npl_raise_from_primitive(object)) {
        npl_report_error_object(object);
        exit(1);
    }
    exit(1);
}

/* Waiter/owned lists are mutated under npl_sched_lock. npl_cons() polls for
 * a safepoint and may allocate, which is unsafe inside the scheduler lock:
 * a poll that parks there strands threads blocked on the lock (they cannot
 * park themselves) and deadlocks a world stop. Cons cells are therefore
 * allocated OUTSIDE the lock and linked in place, and removal never allocates. */
static NplVal list_cell(NplVal head)
{
    return npl_cons(head, npl_nil());
}

static void list_link(NplVal *head, void *owner, NplVal cell)
{
    npl_pair_ptr(cell)->cdr = *head;
    npl_gc_pair_write_barrier(npl_pair_ptr(cell), *head);
    *head = cell;
    npl_gc_write_barrier(owner, cell);
}

static void list_unlink(NplVal *head, void *owner, NplVal item)
{
    NplVal previous = npl_nil();
    for (NplVal rest = *head;
         npl_is_pair(rest);) {
        NplVal cell = rest;
        NplVal next = npl_pair_ptr(cell)->cdr;
        if (npl_pair_ptr(cell)->car == item) {
            if (npl_is_nil(previous)) {
                *head = next;
                npl_gc_write_barrier(owner, next);
            } else {
                npl_pair_ptr(previous)->cdr = next;
                npl_gc_pair_write_barrier(npl_pair_ptr(previous), next);
            }
            return;
        }
        previous = cell;
        rest = next;
    }
}

static int list_contains(NplVal list, NplVal item)
{
    for (NplVal rest = list;
         npl_is_pair(rest);
         rest = npl_pair_ptr(rest)->cdr)
        if (npl_pair_ptr(rest)->car == item) return 1;
    return 0;
}

/* Called under npl_sched_lock when a thread terminates while waiting. */
void npl_sched_remove_waiter(NplThread *self, int wait_kind,
                             void *wait_target)
{
    if (!wait_target) return;
    NplVal value = npl_boxed_thread(self);
    if (wait_kind == NPL_WAIT_MUTEX) {
        NplMutex *mutex = (NplMutex *)wait_target;
        list_unlink(&mutex->waiters, mutex, value);
    } else if (wait_kind == NPL_WAIT_CONDVAR) {
        NplCondvar *cv = (NplCondvar *)wait_target;
        list_unlink(&cv->waiters, cv, value);
    }
}

/* ---- dynamic-environment inheritance ---- */

/* A new thread inherits the creator's bindings under its own ownership.
 * npl_clone_parameter_bindings (dynamic-context.c) preserves chain direction
 * (head = innermost binding), so nested parameterize keeps the inner value;
 * the old head-to-tail/prepend loop reversed the chain and made an outer
 * shadowed binding win. Parameter objects stay shared . */

/* ---- initial continuation and exception handler ---- */

/* ---- wait helper ---- */

struct wait_predicate {
    int (*ready)(NplThread *self, void *data);
    void *data;
};

/* npl_sched_cond is a default PTHREAD_COND_INITIALIZER, so timed waits use
 * CLOCK_REALTIME, while every NPL deadline (npl_thread_timeout) is computed
 * with CLOCK_MONOTONIC. Convert the remaining monotonic delay into an
 * absolute realtime deadline at wait time. This is portable to Darwin, which
 * has no pthread_condattr_setclock, and avoids treating a monotonic
 * seconds-since-boot value as an already-expired Unix-epoch deadline. */
static void realtime_deadline(const struct timespec *deadline,
                              struct timespec *out)
{
    struct timespec mono, real;
    clock_gettime(CLOCK_MONOTONIC, &mono);
    clock_gettime(CLOCK_REALTIME, &real);
    time_t sec = deadline->tv_sec - mono.tv_sec;
    long nsec = deadline->tv_nsec - mono.tv_nsec;
    if (nsec < 0) { sec--; nsec += 1000000000L; }
    if (sec < 0) { sec = 0; nsec = 0; }   /* deadline already passed */
    out->tv_sec = real.tv_sec + sec;
    out->tv_nsec = real.tv_nsec + nsec;
    if (out->tv_nsec >= 1000000000L) {
        out->tv_sec++;
        out->tv_nsec -= 1000000000L;
    }
}

static int wait_loop(NplThread *self, int (*ready)(NplThread *, void *),
                     void *data, struct timespec *deadline, int has_deadline)
{
    /* Publish the safe blocked snapshot before releasing exclusion. The
     * thread stays parked for GC for the whole wait. */
    npl_gc_block_begin();
    npl_sched_lock_enter();
    int timed_out = 0;
    int done = ready(self, data);
    while (!done && !self->cancel_requested) {
        if (has_deadline) {
            struct timespec now;
            clock_gettime(CLOCK_MONOTONIC, &now);
            if (now.tv_sec > deadline->tv_sec ||
                (now.tv_sec == deadline->tv_sec &&
                 now.tv_nsec >= deadline->tv_nsec)) {
                timed_out = 1;
                break;
            }
            struct timespec wait_deadline;
            realtime_deadline(deadline, &wait_deadline);
            int rc = pthread_cond_timedwait(&npl_sched_cond, &npl_sched_lock,
                                            &wait_deadline);
            if (rc == ETIMEDOUT) {
                /* A forward CLOCK_REALTIME jump can make the converted
                 * deadline expire early; recheck the monotonic deadline. */
                struct timespec check;
                clock_gettime(CLOCK_MONOTONIC, &check);
                if (check.tv_sec > deadline->tv_sec ||
                    (check.tv_sec == deadline->tv_sec &&
                     check.tv_nsec >= deadline->tv_nsec)) {
                    timed_out = 1;
                    break;
                }
                continue;
            }
        } else {
            pthread_cond_wait(&npl_sched_cond, &npl_sched_lock);
        }
        done = ready(self, data);
    }
    /* Capture the wait fields before clearing them: a cancellation longjmps
     * out of this function, so the waiter entry must be retired first. */
    int cancelled = self->cancel_requested;
    int saved_wait_kind = self->wait_kind;
    void *saved_wait_target = self->wait_target;
    self->wake = 0;
    self->wait_kind = NPL_WAIT_NONE;
    self->wait_target = NULL;
    npl_sched_lock_leave();
    npl_gc_block_end();
    if (cancelled) {
        npl_sched_lock_enter();
        npl_sched_remove_waiter(self, saved_wait_kind, saved_wait_target);
        npl_sched_lock_leave();
        npl_safepoint_cancelled();
    }
    if (timed_out && !done) return 0;   /* 0 = timeout */
    return done ? 1 : 0;
}

/* ---- thread primitives ---- */

int npl_thread_make_prim_status(NplVal thunk, NplVal name, NplVal *out)
{
    /* The library-level make-thread must reject a non-procedure thunk here:
     * the error is catchable and happens before the thread object exists.
     * npl_thread_make itself is also used for the primordial thread object,
     * whose thunk is nil, so validation belongs in this primitive. Parameter
     * objects are procedures too (npl_procedure_p / npl_apply accept them). */
    if (npl_is_false(npl_procedure_p(thunk))) {
        *out = npl_make_error_object_internal("error", "make-thread",
                                              "expected a procedure", thunk);
        return 1;
    }
    /* SRFI 18: the child inherits the dynamic environment from the creating
     * thread AT make-thread time. Snapshot it now so later parent mutations
     * between make-thread and thread-start! cannot leak into the child.
     * D adds the ordinary parameterization (shared unless it is the
     * creator's private root) and a clone of inheritable thread locals. */
    NplVal snapshot = npl_clone_parameter_bindings(
        npl_ctx()->current_parameters);
    npl_gc_root(&snapshot);
    NplVal parameterization = npl_parameterization_inherit();
    npl_gc_root(&parameterization);
    NplVal thread_cells = npl_thread_cells_snapshot(
        npl_ctx()->thread_local_cells);
    npl_gc_root(&thread_cells);
    NplVal result = npl_thread_make(thunk, name, snapshot);
    npl_gc_root(&result);
    NplThread *thread = (NplThread *)npl_header(result);
    thread->parameterization = parameterization;
    thread->thread_cells = thread_cells;
    npl_gc_write_barrier(thread, parameterization);
    npl_gc_write_barrier(thread, thread_cells);
    npl_gc_unroot(&result);
    npl_gc_unroot(&thread_cells);
    npl_gc_unroot(&parameterization);
    npl_gc_unroot(&snapshot);
    *out = result;
    return 0;
}

NplVal npl_thread_make_prim(NplVal thunk, NplVal name)
{
    NplVal out = npl_unspecified();
    if (npl_thread_make_prim_status(thunk, name, &out) != 0)
        raise_object(out);
    return out;
}

NplVal npl_thread_current(void) { return npl_thread_current_object(); }

int npl_thread_start_status(NplVal value, NplVal *out)
{
    NplThread *thread = NULL;
    if (require_thread_status(value, "thread-start!", &thread, out) != 0)
        return 1;
    /* Hold a root across the startup window: between pthread_create and the
     * new thread publishing its own context root, no other root is
     * guaranteed. npl_safepoint_poll in the handshake keeps this thread
     * parkable while it waits. */
    npl_gc_root(&value);
    /* Allocate the possible termination exception outside the scheduler lock:
     * npl_thread_exception() polls at allocation entry. */
    NplVal terminated_exception =
        npl_thread_exception(NPL_EXC_TERMINATED_THREAD, npl_unspecified());
    npl_gc_root(&terminated_exception);
    npl_sched_lock_enter();
    if (thread->state != NPL_THREAD_NEW) {
        npl_sched_lock_leave();
        npl_pending_thread_remove(value);
        npl_gc_unroot(&terminated_exception);
        npl_gc_unroot(&value);
        *out = npl_make_error_object_internal("error", "thread-start!",
                                              "thread is not new", value);
        return 1;
    }
    if (thread->cancel_requested) {
        /* not-started -> terminated: no poll site exists, complete here. */
        thread->end_exception = terminated_exception;
        npl_gc_write_barrier(thread, terminated_exception);
        npl_sched_finish(thread, 1);
        npl_sched_lock_leave();
        npl_pending_thread_remove(value);
        npl_gc_unroot(&terminated_exception);
        npl_gc_unroot(&value);
        *out = value;
        return 0;
    }
    thread->state = NPL_THREAD_RUNNABLE;
    thread->started = 1;
    /* Publish has_native before pthread_create: the worker may run user code
     * (and observe a cancellation) before the creator returns from create. */
    thread->has_native = 1;
    /* Independent of the creator's root stack: after this point the worker
     * may start before the creator finishes its registration handshake. No
     * safepoint or allocating NPL operation separates this root publication
     * from pthread_create. */
    npl_pending_thread_add(value);
    int rc = pthread_create(&thread->handle, NULL, npl_thread_entry,
                            (void *)npl_header(value));
    if (rc != 0) {
        thread->state = NPL_THREAD_NEW;
        thread->started = 0;
        thread->has_native = 0;
        npl_sched_lock_leave();
        npl_pending_thread_remove(value);
        npl_gc_unroot(&terminated_exception);
        npl_gc_unroot(&value);
        *out = npl_make_error_object_internal("error", "thread-start!",
                                              "pthread_create failed", value);
        return 1;
    }
    npl_sched_lock_leave();
    npl_gc_unroot(&terminated_exception);
    while (!__sync_fetch_and_add(&thread->registered, 0)) {
        npl_safepoint_poll();
        sched_yield();
    }
    npl_gc_unroot(&value);
    *out = value;
    return 0;
}

NplVal npl_thread_start(NplVal value)
{
    NplVal out = npl_unspecified();
    if (npl_thread_start_status(value, &out) != 0) raise_object(out);
    return out;
}

static int join_ready(NplThread *self, void *data)
{
    (void)self;
    NplThread *target = (NplThread *)data;
    return target->state == NPL_THREAD_TERMINATED;
}

int npl_thread_join_status(NplVal value, NplVal timeout, NplVal timeout_val,
                           NplVal supplied, NplVal *out)
{
    NplThread *target = NULL;
    if (require_thread_status(value, "thread-join!", &target, out) != 0)
        return 1;
    struct timespec deadline;
    int has_deadline = 0;
    int count = (int)npl_fixnum_value(supplied);
    if (count >= 1) {
        if (npl_thread_timeout_status(timeout, &deadline, &has_deadline,
                                      "thread-join!", out) != 0)
            return 1;
    }
    NplThread *self = (NplThread *)npl_header(npl_thread_current_object());
    self->wait_kind = NPL_WAIT_JOIN;
    self->wait_target = target;
    int result = wait_loop(self, join_ready, target, &deadline, has_deadline);
    if (result == 0) {
        if (count >= 2) {
            *out = timeout_val;
            return 0;
        }
        *out = npl_thread_exception(NPL_EXC_JOIN_TIMEOUT, npl_unspecified());
        return 1;
    }
    if (!npl_is_false(target->end_exception)) {
        *out = target->end_exception;
        return 1;
    }
    *out = target->end_result;
    return 0;
}

NplVal npl_thread_join(NplVal value, NplVal timeout, NplVal timeout_val,
                       NplVal supplied)
{
    NplVal out = npl_unspecified();
    if (npl_thread_join_status(value, timeout, timeout_val, supplied,
                               &out) != 0)
        raise_object(out);
    return out;
}

NplVal npl_thread_yield(void)
{
    npl_safepoint_poll();
    sched_yield();
    return npl_unspecified();
}

static int sleep_ready(NplThread *self, void *data)
{
    (void)self;
    (void)data;
    return 0;   /* a sleep only ends at its deadline */
}

int npl_thread_sleep_status(NplVal timeout, NplVal *out)
{
    struct timespec deadline;
    int has_deadline = 0;
    if (npl_thread_timeout_status(timeout, &deadline, &has_deadline,
                                  "thread-sleep!", out) != 0)
        return 1;
    if (!has_deadline) {
        *out = npl_make_error_object_internal("error", "thread-sleep!",
                                              "timeout must not be #f",
                                              timeout);
        return 1;
    }
    NplThread *self = (NplThread *)npl_header(npl_thread_current_object());
    self->wait_kind = NPL_WAIT_SLEEP;
    (void)wait_loop(self, sleep_ready, NULL, &deadline, 1);
    *out = npl_unspecified();
    return 0;
}

NplVal npl_thread_sleep(NplVal timeout)
{
    NplVal out = npl_unspecified();
    if (npl_thread_sleep_status(timeout, &out) != 0) raise_object(out);
    return out;
}

static int terminated_ready(NplThread *self, void *data)
{
    (void)self;
    NplThread *target = (NplThread *)data;
    return target->state == NPL_THREAD_TERMINATED;
}

int npl_thread_terminate_status(NplVal value, NplVal *out)
{
    if (tagged(value, BOX_VIRTUAL_THREAD)) {
        /* Virtual threads have no forced cancellation of their own; what
         * must happen is that one blocked on I/O stops blocking. Releasing
         * its poller waiter resumes it with NPL_IO_RES_INTERRUPTED and drops
         * the lease it held on the descriptor. */
        npl_io_poller_wake_vthread((NplVirtualThread *)npl_header(value));
        *out = npl_unspecified();
        return 0;
    }
    NplThread *target = NULL;
    if (require_thread_status(value, "thread-terminate!", &target, out) != 0)
        return 1;
    NplVal current = npl_thread_current_object();
    NplThread *self = (NplThread *)npl_header(current);
    if (target == self) {
        /* Self-termination does not return. The primordial thread has no
         * thread_entry setjmp target, so end the process: SRFI 18 terminates
         * all threads when the primordial thread terminates. */
        self->end_exception =
            npl_thread_exception(NPL_EXC_TERMINATED_THREAD, npl_unspecified());
        npl_gc_write_barrier(self, self->end_exception);
        npl_gc_exclude();
        npl_sched_lock_enter();
        npl_sched_abandon_mutexes(self);
        npl_sched_finish(self, 1);
        npl_sched_lock_leave();
        if (!self->has_native) exit(0);
        longjmp(self->terminate_jump, 1);
    }
    /* Allocate the possible termination exception outside the scheduler lock. */
    NplVal terminated_exception =
        npl_thread_exception(NPL_EXC_TERMINATED_THREAD, npl_unspecified());
    npl_gc_root(&terminated_exception);
    npl_sched_lock_enter();
    if (target->state == NPL_THREAD_TERMINATED) {
        npl_sched_lock_leave();
        npl_gc_unroot(&terminated_exception);
        *out = npl_unspecified();
        return 0;
    }
    if (target->state == NPL_THREAD_NEW) {
        /* No poll site on a never-started thread: complete here. */
        target->end_exception = terminated_exception;
        npl_gc_write_barrier(target, terminated_exception);
        npl_sched_finish(target, 1);
        npl_sched_lock_leave();
        npl_gc_unroot(&terminated_exception);
        *out = npl_unspecified();
        return 0;
    }
    if (!target->has_native) {
        /* The primordial thread has no generated poll sites, no context for
         * npl_thread_request_cancel and no jump target, so a remote
         * thread-terminate! would wait forever. SRFI 18: terminating the
         * primordial thread terminates all threads. */
        target->end_exception = terminated_exception;
        npl_gc_write_barrier(target, terminated_exception);
        npl_sched_finish(target, 1);
        npl_sched_wake_all();
        npl_sched_lock_leave();
        npl_gc_unroot(&terminated_exception);
        exit(0);
    }
    __atomic_store_n(&target->cancel_requested, 1, __ATOMIC_RELEASE);
    target->wake = 1;
    /* Wake the coordinator's cancellation flag too, but ONLY once the worker
     * has armed its terminate_jump. A request forwarded earlier would make a
     * startup-time poll longjmp through a zeroed jmp_buf (UB). Before arming,
     * thread_entry's post-setjmp replay delivers the request. */
    if (target->armed && target->context)
        npl_thread_request_cancel((void *)target->context);
    npl_sched_wake_all();
    npl_sched_lock_leave();
    npl_io_poller_wake_thread(target);
    npl_gc_unroot(&terminated_exception);
    /* SRFI 18: termination must be acknowledged before returning. */
    self->wait_kind = NPL_WAIT_JOIN;
    self->wait_target = target;
    struct timespec unused;
    (void)wait_loop(self, terminated_ready, target, &unused, 0);
    *out = npl_unspecified();
    return 0;
}

NplVal npl_thread_terminate(NplVal value)
{
    NplVal out = npl_unspecified();
    if (npl_thread_terminate_status(value, &out) != 0) raise_object(out);
    return out;
}

int npl_thread_wake_status(NplVal value, NplVal *out)
{
    if (tagged(value, BOX_VIRTUAL_THREAD)) {
        /* A virtual thread parked on network I/O holds no NplThread, but
         * interrupting it still has to reach the poller: complete its waiter
         * with NPL_IO_RES_INTERRUPTED (-3) and re-queue it. */
        npl_io_poller_wake_vthread((NplVirtualThread *)npl_header(value));
        *out = npl_unspecified();
        return 0;
    }
    NplThread *target = NULL;
    if (require_thread_status(value, "thread-interrupt!", &target, out) != 0)
        return 1;
    npl_sched_lock_enter();
    if (target->state != NPL_THREAD_TERMINATED) {
        __atomic_store_n(&target->interrupt_pending, 1, __ATOMIC_RELEASE);
        target->wake = 1;
        npl_sched_wake_all();
    }
    npl_sched_lock_leave();
    npl_io_poller_wake_thread(target);
    *out = npl_unspecified();
    return 0;
}

NplVal npl_thread_wake(NplVal value)
{
    NplVal out = npl_unspecified();
    if (npl_thread_wake_status(value, &out) != 0) raise_object(out);
    return out;
}

NplVal npl_thread_clear_interrupt(void)
{
    NplVal self_value = npl_thread_current_object();
    NplThread *self = (NplThread *)npl_header(self_value);
    npl_sched_lock_enter();
    __atomic_store_n(&self->interrupt_pending, 0, __ATOMIC_RELEASE);
    npl_sched_lock_leave();
    return npl_unspecified();
}

/* ---- mutexes and condition variables ---- */

NplVal npl_mutex_make_prim(NplVal name) { return npl_mutex_make(name); }
NplVal npl_condvar_make_prim(NplVal name) { return npl_condvar_make(name); }

static int mutex_free(NplThread *self, void *data)
{
    (void)self;
    NplMutex *mutex = (NplMutex *)data;
    return mutex->state == NPL_MUTEX_UNLOCKED_NOT_ABANDONED ||
           mutex->state == NPL_MUTEX_UNLOCKED_ABANDONED;
}

static void wake_one_mutex_waiter(NplMutex *mutex)
{
    NplVal rest = mutex->waiters;
    if (npl_is_pair(rest)) {
        NplVal waiter = npl_pair_ptr(rest)->car;
        if (tagged(waiter, BOX_THREAD))
            ((NplThread *)npl_header(waiter))->wake = 1;
    }
    npl_sched_wake_all();
}

int npl_mutex_lock_status(NplVal value, NplVal timeout, NplVal thread_value,
                          NplVal supplied, NplVal *out)
{
    NplMutex *mutex = NULL;
    if (require_mutex_status(value, "mutex-lock!", &mutex, out) != 0)
        return 1;
    struct timespec deadline;
    int has_deadline = 0;
    int count = (int)npl_fixnum_value(supplied);
    if (count >= 1) {
        if (npl_thread_timeout_status(timeout, &deadline, &has_deadline,
                                      "mutex-lock!", out) != 0)
            return 1;
    }
    NplVal self_value = npl_thread_current_object();
    NplVal owner_thread = self_value;
    int not_owned = 0;
    NplThread *requested_owner = NULL;
    if (count >= 2) {
        if (npl_is_false(thread_value)) {
            not_owned = 1;
        } else {
            if (require_thread_status(thread_value, "mutex-lock!",
                                      &requested_owner, out) != 0)
                return 1;
            owner_thread = thread_value;
        }
    }
    NplThread *self = (NplThread *)npl_header(self_value);

    int abandoned = 0;
    /* Allocate owned_cell only if needed, and waiter_cell lazily on contention
     * so uncontended and short-spin locks do not churn nursery cons cells. */
    NplVal owned_cell = not_owned ? npl_nil() : list_cell(value);
    npl_gc_root(&owned_cell);
    NplVal waiter_cell = npl_nil();
    npl_gc_root(&waiter_cell);
    int spins = 0;
    for (;;) {
        npl_sched_lock_enter();
        int free = mutex_free(self, mutex);
        if (!free) {
            if (!has_deadline && spins < 16) {
                npl_sched_lock_leave();
                spins++;
                npl_safepoint_poll();
                sched_yield();
                continue;
            }
            if (npl_is_nil(waiter_cell)) {
                npl_sched_lock_leave();
                waiter_cell = list_cell(self_value);
                continue;
            }
            /* Non-recursive: even the owner waits. */
            if (!list_contains(mutex->waiters, self_value)) {
                list_link(&mutex->waiters, mutex, waiter_cell);
                waiter_cell = npl_nil();
            }
            npl_sched_lock_leave();
            /* Publish the descriptor only while a wait is active. wait_loop
             * clears it on return, and an uncontended acquisition never sets
             * it, so no stale wait_target (an untraced void*) can survive to
             * a later cancellation's npl_sched_remove_waiter. */
            self->wait_kind = NPL_WAIT_MUTEX;
            self->wait_target = mutex;
            int result = wait_loop(self, mutex_free, mutex, &deadline,
                                   has_deadline);
            if (result == 0) {
                /* Timed out: retire this thread's waiter entry under the lock
                 * instead of leaving it on the mutex forever. */
                npl_sched_lock_enter();
                list_unlink(&mutex->waiters, mutex, self_value);
                npl_sched_lock_leave();
                npl_gc_unroot(&waiter_cell);
                npl_gc_unroot(&owned_cell);
                *out = npl_false();
                return 0;
            }
            spins = 0;
            continue;
        }
        abandoned = mutex->state == NPL_MUTEX_UNLOCKED_ABANDONED;
        /* A termination race on an explicitly requested owner is resolved
         * INSIDE the acquisition transaction: never clear a busy mutex's
         * ownership just because the requested owner has terminated. */
        if (requested_owner &&
            requested_owner->state == NPL_THREAD_TERMINATED) {
            /* SRFI 18: an abandoned-mutex exception is raised only if the
             * mutex was unlocked/abandoned BEFORE this state change. A
             * terminated requested owner merely leaves it unlocked/abandoned
             * and mutex-lock! returns #t. */
            mutex->state = NPL_MUTEX_UNLOCKED_ABANDONED;
            mutex->owner = npl_false();
            npl_sched_lock_leave();
            npl_gc_unroot(&waiter_cell);
            npl_gc_unroot(&owned_cell);
            if (abandoned) {
                *out = npl_thread_exception(NPL_EXC_ABANDONED_MUTEX,
                                            npl_unspecified());
                return 1;
            }
            *out = npl_true();
            return 0;
        }
        list_unlink(&mutex->waiters, mutex, self_value);
        if (not_owned) {
            mutex->state = NPL_MUTEX_LOCKED_NOT_OWNED;
            mutex->owner = npl_false();
        } else {
            mutex->state = NPL_MUTEX_LOCKED_OWNED;
            mutex->owner = owner_thread;
            npl_gc_write_barrier(mutex, owner_thread);
            NplThread *owner = (NplThread *)npl_header(owner_thread);
            if (!list_contains(owner->owned_mutexes, value))
                list_link(&owner->owned_mutexes, owner, owned_cell);
        }
        npl_sched_lock_leave();
        break;
    }
    npl_gc_unroot(&waiter_cell);
    npl_gc_unroot(&owned_cell);
    if (abandoned) {
        *out = npl_thread_exception(NPL_EXC_ABANDONED_MUTEX,
                                    npl_unspecified());
        return 1;
    }
    *out = npl_true();
    return 0;
}

NplVal npl_mutex_lock(NplVal value, NplVal timeout, NplVal thread_value,
                      NplVal supplied)
{
    NplVal out = npl_unspecified();
    if (npl_mutex_lock_status(value, timeout, thread_value, supplied,
                              &out) != 0)
        raise_object(out);
    return out;
}

static int cv_ready(NplThread *self, void *data)
{
    (void)data;
    return self->wake || self->interrupt_pending;
}

int npl_mutex_unlock_status(NplVal value, NplVal condvar_value, NplVal timeout,
                            NplVal supplied, NplVal *out)
{
    NplMutex *mutex = NULL;
    if (require_mutex_status(value, "mutex-unlock!", &mutex, out) != 0)
        return 1;
    struct timespec deadline;
    int has_deadline = 0;
    int count = (int)npl_fixnum_value(supplied);
    NplCondvar *cv = NULL;
    if (count >= 1 && !npl_is_false(condvar_value)) {
        if (require_condvar_status(condvar_value, "mutex-unlock!", &cv,
                                   out) != 0)
            return 1;
    }
    if (count >= 2) {
        if (npl_thread_timeout_status(timeout, &deadline, &has_deadline,
                                      "mutex-unlock!", out) != 0)
            return 1;
    }

    NplVal self_value = npl_thread_current_object();
    NplThread *self = (NplThread *)npl_header(self_value);
    /* A condvar waiter cell is allocated outside the scheduler lock. */
    NplVal waiter_cell = cv ? list_cell(self_value) : npl_nil();
    npl_sched_lock_enter();
    self->wake = 0;
    /* A plain unlock is not a wait; clear any stale descriptor so a later
     * cancellation cannot dereference an untraced, collected wait_target. */
    if (!cv) {
        self->wait_kind = NPL_WAIT_NONE;
        self->wait_target = NULL;
    }
    /* Unlocking an unlocked mutex or one owned by any thread is not an error.
     * Remove the mutex from its ACTUAL owner's list, not the caller's: a
     * foreign unlock must not leave a stale entry in the previous owner's
     * owned_mutexes (it would later abandon a mutex owned by someone else). */
    NplVal previous_owner = mutex->owner;
    if (tagged(previous_owner, BOX_THREAD)) {
        NplThread *owner = (NplThread *)npl_header(previous_owner);
        list_unlink(&owner->owned_mutexes, owner, value);
    } else {
        list_unlink(&self->owned_mutexes, self, value);
    }
    mutex->state = NPL_MUTEX_UNLOCKED_NOT_ABANDONED;
    mutex->owner = npl_false();
    if (cv) {
        if (!list_contains(cv->waiters, self_value))
            list_link(&cv->waiters, cv, waiter_cell);
        self->wait_kind = NPL_WAIT_CONDVAR;
        self->wait_target = cv;
    }
    wake_one_mutex_waiter(mutex);
    npl_sched_lock_leave();

    if (cv) {
        int result = wait_loop(self, cv_ready, cv, &deadline, has_deadline);
        npl_sched_lock_enter();
        list_unlink(&cv->waiters, cv, self_value);
        npl_sched_lock_leave();
        if (result == 0) {
            *out = npl_false();
            return 0;
        }
    }
    *out = npl_true();
    return 0;
}

NplVal npl_mutex_unlock(NplVal value, NplVal condvar_value, NplVal timeout,
                        NplVal supplied)
{
    NplVal out = npl_unspecified();
    if (npl_mutex_unlock_status(value, condvar_value, timeout, supplied,
                                &out) != 0)
        raise_object(out);
    return out;
}

int npl_condvar_signal_status(NplVal value, NplVal *out)
{
    NplCondvar *cv = NULL;
    if (require_condvar_status(value, "condition-variable-signal!", &cv,
                               out) != 0)
        return 1;
    npl_sched_lock_enter();
    NplVal rest = cv->waiters;
    if (npl_is_pair(rest)) {
        NplVal waiter = npl_pair_ptr(rest)->car;
        if (tagged(waiter, BOX_THREAD)) {
            ((NplThread *)npl_header(waiter))->wake = 1;
            /* Consume this waiter so a second signal wakes the NEXT one
             * rather than setting wake=1 on an already-woken thread. */
            list_unlink(&cv->waiters, cv, waiter);
        }
    }
    npl_sched_wake_all();
    npl_sched_lock_leave();
    *out = npl_unspecified();
    return 0;
}

NplVal npl_condvar_signal(NplVal value)
{
    NplVal out = npl_unspecified();
    if (npl_condvar_signal_status(value, &out) != 0) raise_object(out);
    return out;
}

int npl_condvar_broadcast_status(NplVal value, NplVal *out)
{
    NplCondvar *cv = NULL;
    if (require_condvar_status(value, "condition-variable-broadcast!", &cv,
                               out) != 0)
        return 1;
    npl_sched_lock_enter();
    for (NplVal rest = cv->waiters;
         npl_is_pair(rest);
         rest = npl_pair_ptr(rest)->cdr) {
        NplVal waiter = npl_pair_ptr(rest)->car;
        if (tagged(waiter, BOX_THREAD))
            ((NplThread *)npl_header(waiter))->wake = 1;
    }
    npl_sched_wake_all();
    npl_sched_lock_leave();
    *out = npl_unspecified();
    return 0;
}

NplVal npl_condvar_broadcast(NplVal value)
{
    NplVal out = npl_unspecified();
    if (npl_condvar_broadcast_status(value, &out) != 0) raise_object(out);
    return out;
}
