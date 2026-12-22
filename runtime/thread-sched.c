/*
 * thread-sched.c — T2 (SRFI 18) object layer and scheduler state.
 *
 * Heap objects (NplThread / NplMutex / NplCondvar / NplTime /
 * NplThreadException) carry NplVal fields that the GC visits; the native
 * pthread state beside them is never scanned. One scheduler lock and
 * condvar serialize all state transitions and waits; a thread blocked on
 * either is parked for the GC via npl_gc_block_begin_at/end.
 */
#define _POSIX_C_SOURCE 200809L

#include "npl.h"
#include "thread.h"
#include "thread-sched.h"
#include <math.h>
#include <sched.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

pthread_mutex_t npl_sched_lock = PTHREAD_MUTEX_INITIALIZER;
pthread_cond_t npl_sched_cond = PTHREAD_COND_INITIALIZER;

static int sched_error(const char *who, const char *message,
                       NplVal irritant, NplVal *out)
{
    *out = npl_make_error_object_internal("error", who, message, irritant);
    return 1;
}

void npl_sched_lock_enter(void)
{
    while (pthread_mutex_trylock(&npl_sched_lock) != 0) {
        npl_safepoint_poll();
        sched_yield();
    }
}

void npl_sched_lock_leave(void)
{
    pthread_mutex_unlock(&npl_sched_lock);
}

/* ---- tagging ---- */

static NplVal boxed(void *header)
{
    return (NplVal)(uintptr_t)header | TAG_BOXED;
}

NplVal npl_boxed_thread(void *header) { return boxed(header); }

/* ---- monotonic time ---- */

static int monotonic_seconds_status(double *secs_out, NplVal *err_out)
{
    struct timespec now;
    if (clock_gettime(CLOCK_MONOTONIC, &now) != 0)
        return sched_error("current-time", "clock unavailable",
                           npl_nil(), err_out);
    *secs_out = (double)now.tv_sec + (double)now.tv_nsec / 1e9;
    return 0;
}

static void deadline_from(double seconds, struct timespec *deadline)
{
    if (!(seconds >= 0)) seconds = 0;
    if (seconds > 1e9) seconds = 1e9;
    deadline->tv_sec = (time_t)seconds;
    deadline->tv_nsec = (long)((seconds - (double)deadline->tv_sec) * 1e9);
    if (deadline->tv_nsec < 0) deadline->tv_nsec = 0;
    if (deadline->tv_nsec >= 1000000000L) {
        deadline->tv_sec++;
        deadline->tv_nsec -= 1000000000L;
    }
}

static void relative_deadline(double seconds, struct timespec *deadline)
{
    struct timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);
    if (!(seconds > 0)) {
        *deadline = now;
        return;
    }
    if (seconds > 1e9) seconds = 1e9;
    time_t whole = (time_t)seconds;
    long frac = (long)((seconds - (double)whole) * 1e9);
    deadline->tv_sec = now.tv_sec + whole;
    deadline->tv_nsec = now.tv_nsec + frac;
    if (deadline->tv_nsec >= 1000000000L) {
        deadline->tv_sec++;
        deadline->tv_nsec -= 1000000000L;
    }
}

/* Decode an SRFI 18 timeout: #f = no deadline, BOX_TIME = absolute, a real
 * number = relative seconds. Returns 0 on success, 1 on error (with *err_out). */
int npl_thread_timeout_status(NplVal timeout, struct timespec *deadline,
                              int *has_deadline, const char *who,
                              NplVal *err_out)
{
    if (npl_is_false(timeout)) {
        *has_deadline = 0;
        return 0;
    }
    *has_deadline = 1;
    if (npl_is_boxed(timeout) && npl_header(timeout)->tag == BOX_TIME) {
        deadline_from(((NplTime *)npl_header(timeout))->seconds, deadline);
        return 0;
    }
    if (npl_number_p(timeout) == npl_true() && !npl_is_complex(timeout)) {
        relative_deadline(npl_real_double(timeout), deadline);
        return 0;
    }
    return sched_error(who, "expected a timeout (time, real, or #f)",
                       timeout, err_out);
}

int npl_thread_timeout(NplVal timeout, struct timespec *deadline,
                       int *has_deadline, const char *who)
{
    NplVal err = npl_nil();
    if (npl_thread_timeout_status(timeout, deadline, has_deadline,
                                  who, &err) != 0) {
        npl_raise_record(err);
        return 0;
    }
    return 1;
}

int npl_thread_real_status(NplVal value, const char *who,
                           double *val_out, NplVal *err_out)
{
    if (npl_number_p(value) == npl_true() && !npl_is_complex(value)) {
        *val_out = npl_real_double(value);
        return 0;
    }
    return sched_error(who, "expected a real number", value, err_out);
}

double npl_thread_real(NplVal value, const char *who)
{
    double res = 0.0;
    NplVal err = npl_nil();
    if (npl_thread_real_status(value, who, &res, &err) != 0)
        npl_raise_record(err);
    return res;
}

/* ---- object constructors ---- */

static void init_header(NplHeader *header, uint32_t tag)
{
    header->tag = tag;
    header->flags = 0;
}

NplVal npl_thread_make(NplVal thunk, NplVal name, NplVal parameters)
{
    NplThread *thread = (NplThread *)npl_alloc_object(sizeof(NplThread));
    init_header(&thread->header, BOX_THREAD);
    thread->name = name;
    thread->specific = npl_unspecified();
    thread->end_result = npl_unspecified();
    thread->end_exception = npl_false();
    thread->owned_mutexes = npl_nil();
    thread->thunk = thunk;
    thread->parameters = parameters;
    thread->parameterization = npl_nil();
    thread->thread_cells = npl_nil();
    memset(&thread->handle, 0, sizeof(thread->handle));
    memset(&thread->terminate_jump, 0, sizeof(thread->terminate_jump));
    thread->state = NPL_THREAD_NEW;
    thread->started = 0;
    thread->cancel_requested = 0;
    thread->interrupt_pending = 0;
    thread->wake = 0;
    thread->wait_kind = NPL_WAIT_NONE;
    thread->wait_target = NULL;
    thread->has_native = 0;
    thread->registered = 0;
    thread->armed = 0;
    thread->context = NULL;
    thread->io_waiter = NULL;
    return boxed(thread);
}

NplVal npl_mutex_make(NplVal name)
{
    NplMutex *mutex = (NplMutex *)npl_alloc_object(sizeof(NplMutex));
    init_header(&mutex->header, BOX_MUTEX);
    mutex->name = name;
    mutex->specific = npl_unspecified();
    mutex->owner = npl_false();
    mutex->waiters = npl_nil();
    mutex->state = NPL_MUTEX_UNLOCKED_NOT_ABANDONED;
    return boxed(mutex);
}

NplVal npl_condvar_make(NplVal name)
{
    NplCondvar *cv = (NplCondvar *)npl_alloc_object(sizeof(NplCondvar));
    init_header(&cv->header, BOX_CONDVAR);
    cv->name = name;
    cv->specific = npl_unspecified();
    cv->waiters = npl_nil();
    return boxed(cv);
}

NplVal npl_thread_time(double seconds)
{
    NplTime *time = (NplTime *)npl_alloc_object(sizeof(NplTime));
    init_header(&time->header, BOX_TIME);
    time->seconds = seconds;
    return boxed(time);
}

NplVal npl_thread_exception(int kind, NplVal reason)
{
    NplThreadException *exc = (NplThreadException *)
        npl_alloc_object(sizeof(NplThreadException));
    init_header(&exc->header, BOX_THREAD_EXCEPTION);
    exc->kind = kind;
    exc->reason = reason;
    return boxed(exc);
}

/* ---- predicates / accessors ---- */

static int tagged(NplVal value, uint32_t tag)
{
    return npl_is_boxed(value) && npl_header(value)->tag == tag;
}

static int require_status(NplVal value, uint32_t tag, const char *who,
                          NplVal *err_out)
{
    if (!tagged(value, tag))
        return sched_error(who, "wrong type of argument", value, err_out);
    return 0;
}

NplVal npl_thread_p(NplVal value)
{
    return tagged(value, BOX_THREAD) ? npl_true() : npl_false();
}
NplVal npl_mutex_p(NplVal value)
{
    return tagged(value, BOX_MUTEX) ? npl_true() : npl_false();
}
NplVal npl_condvar_p(NplVal value)
{
    return tagged(value, BOX_CONDVAR) ? npl_true() : npl_false();
}
NplVal npl_time_p(NplVal value)
{
    return tagged(value, BOX_TIME) ? npl_true() : npl_false();
}

int npl_thread_name_status(NplVal value, NplVal *out)
{
    if (require_status(value, BOX_THREAD, "thread-name", out) != 0) return 1;
    *out = ((NplThread *)npl_header(value))->name;
    return 0;
}
NplVal npl_thread_name(NplVal value)
{
    NplVal out = npl_nil();
    if (npl_thread_name_status(value, &out) != 0) npl_raise_record(out);
    return out;
}

int npl_thread_specific_status(NplVal value, NplVal *out)
{
    if (require_status(value, BOX_THREAD, "thread-specific", out) != 0) return 1;
    *out = ((NplThread *)npl_header(value))->specific;
    return 0;
}
NplVal npl_thread_specific(NplVal value)
{
    NplVal out = npl_nil();
    if (npl_thread_specific_status(value, &out) != 0) npl_raise_record(out);
    return out;
}

int npl_thread_specific_set_status(NplVal value, NplVal object, NplVal *out)
{
    if (require_status(value, BOX_THREAD, "thread-specific-set!", out) != 0)
        return 1;
    NplThread *thread = (NplThread *)npl_header(value);
    thread->specific = object;
    npl_gc_write_barrier(thread, object);
    *out = npl_unspecified();
    return 0;
}
NplVal npl_thread_specific_set(NplVal value, NplVal object)
{
    NplVal out = npl_nil();
    if (npl_thread_specific_set_status(value, object, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_mutex_name_status(NplVal value, NplVal *out)
{
    if (require_status(value, BOX_MUTEX, "mutex-name", out) != 0) return 1;
    *out = ((NplMutex *)npl_header(value))->name;
    return 0;
}
NplVal npl_mutex_name(NplVal value)
{
    NplVal out = npl_nil();
    if (npl_mutex_name_status(value, &out) != 0) npl_raise_record(out);
    return out;
}

int npl_mutex_specific_status(NplVal value, NplVal *out)
{
    if (require_status(value, BOX_MUTEX, "mutex-specific", out) != 0) return 1;
    *out = ((NplMutex *)npl_header(value))->specific;
    return 0;
}
NplVal npl_mutex_specific(NplVal value)
{
    NplVal out = npl_nil();
    if (npl_mutex_specific_status(value, &out) != 0) npl_raise_record(out);
    return out;
}

int npl_mutex_specific_set_status(NplVal value, NplVal object, NplVal *out)
{
    if (require_status(value, BOX_MUTEX, "mutex-specific-set!", out) != 0)
        return 1;
    NplMutex *mutex = (NplMutex *)npl_header(value);
    mutex->specific = object;
    npl_gc_write_barrier(mutex, object);
    *out = npl_unspecified();
    return 0;
}
NplVal npl_mutex_specific_set(NplVal value, NplVal object)
{
    NplVal out = npl_nil();
    if (npl_mutex_specific_set_status(value, object, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_condvar_name_status(NplVal value, NplVal *out)
{
    if (require_status(value, BOX_CONDVAR, "condition-variable-name", out) != 0)
        return 1;
    *out = ((NplCondvar *)npl_header(value))->name;
    return 0;
}
NplVal npl_condvar_name(NplVal value)
{
    NplVal out = npl_nil();
    if (npl_condvar_name_status(value, &out) != 0) npl_raise_record(out);
    return out;
}

int npl_condvar_specific_status(NplVal value, NplVal *out)
{
    if (require_status(value, BOX_CONDVAR, "condition-variable-specific",
                       out) != 0)
        return 1;
    *out = ((NplCondvar *)npl_header(value))->specific;
    return 0;
}
NplVal npl_condvar_specific(NplVal value)
{
    NplVal out = npl_nil();
    if (npl_condvar_specific_status(value, &out) != 0) npl_raise_record(out);
    return out;
}

int npl_condvar_specific_set_status(NplVal value, NplVal object, NplVal *out)
{
    if (require_status(value, BOX_CONDVAR, "condition-variable-specific-set!",
                       out) != 0)
        return 1;
    NplCondvar *cv = (NplCondvar *)npl_header(value);
    cv->specific = object;
    npl_gc_write_barrier(cv, object);
    *out = npl_unspecified();
    return 0;
}
NplVal npl_condvar_specific_set(NplVal value, NplVal object)
{
    NplVal out = npl_nil();
    if (npl_condvar_specific_set_status(value, object, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_mutex_state_status(NplVal value, NplVal *out)
{
    if (require_status(value, BOX_MUTEX, "mutex-state", out) != 0) return 1;
    NplMutex *mutex = (NplMutex *)npl_header(value);
    npl_sched_lock_enter();
    int state = mutex->state;
    NplVal owner = mutex->owner;
    npl_sched_lock_leave();
    switch (state) {
    case NPL_MUTEX_LOCKED_OWNED: *out = owner; return 0;
    case NPL_MUTEX_LOCKED_NOT_OWNED: *out = npl_symbol("not-owned", 9); return 0;
    case NPL_MUTEX_UNLOCKED_ABANDONED: *out = npl_symbol("abandoned", 9); return 0;
    default: *out = npl_symbol("not-abandoned", 13); return 0;
    }
}

NplVal npl_mutex_state(NplVal value)
{
    NplVal out = npl_nil();
    if (npl_mutex_state_status(value, &out) != 0) npl_raise_record(out);
    return out;
}

/* ---- time ---- */

int npl_current_time_status(NplVal *out)
{
    double secs = 0.0;
    if (monotonic_seconds_status(&secs, out) != 0) return 1;
    *out = npl_thread_time(secs);
    return 0;
}

NplVal npl_current_time(void)
{
    NplVal out = npl_nil();
    if (npl_current_time_status(&out) != 0) npl_raise_record(out);
    return out;
}

NplVal npl_current_exception_handler(void)
{
    NplVal chain = npl_current_handler();
    if (!npl_is_boxed(chain) || npl_header(chain)->tag != BOX_HANDLER_FRAME)
        return npl_unspecified();
    return ((NplHandlerFrame *)npl_header(chain))->procedure;
}

int npl_time_seconds_status(NplVal value, NplVal *out)
{
    if (require_status(value, BOX_TIME, "time->seconds", out) != 0) return 1;
    *out = npl_float(((NplTime *)npl_header(value))->seconds);
    return 0;
}

NplVal npl_time_seconds(NplVal value)
{
    NplVal out = npl_nil();
    if (npl_time_seconds_status(value, &out) != 0) npl_raise_record(out);
    return out;
}

int npl_seconds_time_status(NplVal value, NplVal *out)
{
    double secs = 0.0;
    if (npl_thread_real_status(value, "seconds->time", &secs, out) != 0)
        return 1;
    *out = npl_thread_time(secs);
    return 0;
}

NplVal npl_seconds_time(NplVal value)
{
    NplVal out = npl_nil();
    if (npl_seconds_time_status(value, &out) != 0) npl_raise_record(out);
    return out;
}

/* ---- exception objects ---- */

static NplVal exception_p(NplVal value, int kind)
{
    if (!tagged(value, BOX_THREAD_EXCEPTION)) return npl_false();
    return ((NplThreadException *)npl_header(value))->kind == kind
               ? npl_true() : npl_false();
}

NplVal npl_join_timeout_exception_p(NplVal v)
{
    return exception_p(v, NPL_EXC_JOIN_TIMEOUT);
}
NplVal npl_abandoned_mutex_exception_p(NplVal v)
{
    return exception_p(v, NPL_EXC_ABANDONED_MUTEX);
}
NplVal npl_terminated_thread_exception_p(NplVal v)
{
    return exception_p(v, NPL_EXC_TERMINATED_THREAD);
}
NplVal npl_uncaught_exception_p(NplVal v)
{
    return exception_p(v, NPL_EXC_UNCAUGHT);
}

int npl_uncaught_exception_reason_status(NplVal v, NplVal *out)
{
    if (require_status(v, BOX_THREAD_EXCEPTION,
                       "uncaught-exception-reason", out) != 0)
        return 1;
    NplThreadException *exc = (NplThreadException *)npl_header(v);
    if (exc->kind != NPL_EXC_UNCAUGHT)
        return sched_error("uncaught-exception-reason",
                           "not an uncaught exception", v, out);
    *out = exc->reason;
    return 0;
}

NplVal npl_uncaught_exception_reason(NplVal v)
{
    NplVal out = npl_nil();
    if (npl_uncaught_exception_reason_status(v, &out) != 0)
        npl_raise_record(out);
    return out;
}

/* ---- current thread ---- */

NplVal npl_thread_current_object(void)
{
    NplThreadContext *context = npl_ctx();
    if (tagged(context->current_thread_object, BOX_THREAD))
        return context->current_thread_object;
    NplVal object = npl_thread_make(npl_nil(), npl_unspecified(), npl_nil());
    NplThread *thread = (NplThread *)npl_header(object);
    thread->state = NPL_THREAD_RUNNABLE;
    thread->started = 1;
    context->current_thread_object = object;
    return object;
}

/* ---- scheduler helpers ---- */

void npl_sched_wake_all(void)
{
    pthread_cond_broadcast(&npl_sched_cond);
}

void npl_sched_abandon_mutexes(NplThread *thread)
{
    NplVal self = boxed(thread);
    for (NplVal rest = thread->owned_mutexes;
         npl_is_pair(rest);
         rest = npl_pair_ptr(rest)->cdr) {
        NplVal mutex_value = npl_pair_ptr(rest)->car;
        if (!tagged(mutex_value, BOX_MUTEX)) continue;
        NplMutex *mutex = (NplMutex *)npl_header(mutex_value);
        if (mutex->state == NPL_MUTEX_LOCKED_OWNED &&
            mutex->owner == self) {
            mutex->state = NPL_MUTEX_UNLOCKED_ABANDONED;
            mutex->owner = npl_false();
        }
    }
    thread->owned_mutexes = npl_nil();
}

void npl_sched_finish(NplThread *thread, int terminated)
{
    (void)terminated;
    __atomic_store_n(&thread->state, NPL_THREAD_TERMINATED, __ATOMIC_RELEASE);
    thread->wait_kind = NPL_WAIT_NONE;
    thread->wait_target = NULL;
    npl_sched_wake_all();
}

/* ---- cancellation observed at a safepoint ---- */

void npl_thread_finish_current(NplVal end_exception)
{
    NplThreadContext *context = npl_ctx();
    NplVal object = context->current_thread_object;
    if (!tagged(object, BOX_THREAD)) return;
    NplThread *thread = (NplThread *)npl_header(object);
    if (!thread->has_native || thread->state == NPL_THREAD_TERMINATED) return;
    npl_cancel_consumed();
    if (!npl_is_false(end_exception)) {
        thread->end_exception = end_exception;
        npl_gc_write_barrier(thread, end_exception);
    }
    npl_gc_exclude();
    npl_sched_lock_enter();
    npl_sched_remove_waiter(thread, thread->wait_kind,
                            thread->wait_target);
    npl_sched_abandon_mutexes(thread);
    npl_sched_finish(thread, 1);
    npl_sched_lock_leave();
    longjmp(thread->terminate_jump, 1);
}

void npl_safepoint_cancelled(void)
{
    npl_thread_finish_current(
        npl_thread_exception(NPL_EXC_TERMINATED_THREAD, npl_unspecified()));
}
