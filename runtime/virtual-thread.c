/*
 * virtual-thread.c — M:N virtual-thread substrate over carrier pthreads.
 *
 * M carrier pthreads each own a run queue; a virtual thread is a one-shot
 * scheduler continuation mounted on one of them. A virtual thread suspends
 * only at a CPS boundary: npl_vthread_park stores the raw CPS continuation
 * (argv[argc-1]) in the virtual-thread record and returns WITHOUT a tail
 * request, so the trampoline breaks and the carrier loop regains control.
 * No C stack frame is retained for a suspended thread; the continuation and
 * its dynamic state are heap objects reached from the virtual-thread record.
 *
 * The private CPS root (vthread_done) is a C closure bound to the record, so
 * a user call/cc continuation ends at the virtual thread's own boundary
 * instead of escaping into the carrier loop. The scheduler token is one-shot
 * and is cleared as soon as a carrier mounts it. On a cross-carrier mount the
 * saved parameter bindings are re-stamped for the new carrier's ownership.
 *
 * A virtual thread that must block submits work to a helper-worker pool and
 * parks (npl_vthread_await). The helper runs the synchronous operation on its
 * own pthread/C stack and re-submits the virtual thread with the result, so
 * no carrier is blocked and the suspended virtual thread retains no C frame.
 *
 * This file owns the object lifecycle, park/await and the carrier loop. The
 * queues, the injection queue, the strong-root registry and the timer list
 * live in virtual-thread-sched.c; the helper pool in virtual-thread-helper.c;
 * the timer thread in virtual-thread-timer.c.
 */
#define _POSIX_C_SOURCE 200809L

#include "diag.h"
#include "npl.h"
#include "io-poller.h"
#include "thread.h"
#include "thread-sched.h"
#include "virtual-thread-helper.h"
#include "virtual-thread-internal.h"
#include "virtual-thread-sched.h"
#include <pthread.h>
#include <setjmp.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>

#define CTX npl_ctx()

static NplVal boxed(void *header)
{
    return (NplVal)(uintptr_t)header | TAG_BOXED;
}

static int tagged(NplVal value, uint32_t tag)
{
    return npl_is_boxed(value) && npl_header(value)->tag == tag;
}

static NplVirtualThread *require_vthread(NplVal value, const char *who)
{
    if (!tagged(value, BOX_VIRTUAL_THREAD))
        npl_primitive_error(who, "not a virtual thread", value);
    return (NplVirtualThread *)npl_header(value);
}

static pthread_t *g_carrier_handles;
static pthread_once_t g_carrier_once = PTHREAD_ONCE_INIT;
static unsigned int g_next_carrier; /* round-robin placement for new threads */
static int g_defer_start;           /* harness-only: batch before starting */

/* ---- I/O wait lease ----
 * A resource the armer of an I/O wait holds until the wait ends. It is taken
 * out under the scheduler lock and run outside it, because the release can
 * take another lock (a socket slot lease takes the net lock) and no path may
 * take the scheduler lock while holding that one. */
static void release_io_lease(NplVirtualThread *vt)
{
    void (*release)(void *) = NULL;
    void *context = NULL;
    npl_vthread_sched_lock();
    release = vt->io_wait_release;
    context = vt->io_wait_release_context;
    vt->io_wait_release = NULL;
    vt->io_wait_release_context = NULL;
    npl_vthread_sched_unlock();
    if (release) release(context);
}

int npl_vthread_io_arm_lease(void (*release)(void *context), void *context)
{
    NplVirtualThread *vt = (NplVirtualThread *)CTX->logical_thread;
    if (!vt) return 0;
    void (*previous)(void *) = NULL;
    void *previous_context = NULL;
    npl_vthread_sched_lock();
    previous = vt->io_wait_release;
    previous_context = vt->io_wait_release_context;
    vt->io_wait_release = release;
    vt->io_wait_release_context = context;
    npl_vthread_sched_unlock();
    /* Arming twice without an intervening park abandons the first wait; its
     * lease still has to come back. */
    if (previous) previous(previous_context);
    return 1;
}

/* ---- completion ---- */

/* Publish a finished virtual thread and wake everything parked on it. */
static void finish_vt(NplVirtualThread *vt, NplVal result, NplVal exception)
{
    npl_vthread_sched_lock();
    npl_vthread_set_field(vt, &vt->end_result, result);
    npl_vthread_set_field(vt, &vt->end_exception, exception);
    npl_vthread_set_state(vt, NPL_VTHREAD_TERMINATED);
    npl_vthread_set_field(vt, &vt->continuation, npl_nil());
    NplVirtualThread *waiter = vt->join_waiters;
    vt->join_waiters = NULL;
    int count = npl_vthread_sched_ensure_locked();
    while (waiter) {
        NplVirtualThread *next = waiter->wait_next;
        waiter->wait_next = NULL;
        npl_vthread_sched_submit_locked(waiter, waiter->carrier_index % count);
        waiter = next;
    }
    npl_vthread_registry_remove_locked(vt);
    npl_vthread_sched_join_broadcast_locked();
    npl_vthread_sched_unlock();
    /* A thread that armed an I/O wait and then died without parking still
     * holds the armer's resource. */
    release_io_lease(vt);
}

/* The saved-state/root module publishes a completed virtual thread without
 * owning the registry lock. */
void npl_vthread_finish_record(NplVirtualThread *vt, NplVal result,
                               NplVal exception)
{
    finish_vt(vt, result, exception);
}

/* Both return npl_nil() without setting pending, so npl_trampoline breaks
 * and npl_apply returns to the carrier loop. Neither longjmps, so no C frame
 * is skipped and the carrier pthread stays alive. */

static NplVal vthread_done(NplVal environment, int64_t argc, NplVal *argv)
{
    (void)argc;
    finish_vt((NplVirtualThread *)npl_header(environment),
              argv[0], npl_false());
    return npl_nil();
}

NplVal npl_vthread_uncaught(NplVal environment, int64_t argc, NplVal *argv)
{
    (void)argc;
    NplVirtualThread *vt = (NplVirtualThread *)npl_header(environment);
    NplVal exc = npl_thread_exception(NPL_EXC_UNCAUGHT, argv[0]);
    finish_vt(vt, npl_unspecified(), exc);
    return npl_nil();
}

/* ---- public C API ---- */

NplVal npl_vthread_make(NplVal thunk, NplVal name, NplVal parameters)
{
    if (!tagged(thunk, BOX_CLOSURE))
        npl_primitive_error("make-virtual-thread", "expected a procedure",
                            thunk);
    /* Root incoming values and the new record across both allocations: a C
     * caller outside npl_trampoline may sit above runtime_init_once's stack
     * marker while another thread is collecting. */
    npl_gc_root(&thunk);
    npl_gc_root(&name);
    npl_gc_root(&parameters);
    NplVirtualThread *vt = (NplVirtualThread *)
        npl_alloc_object(sizeof(NplVirtualThread));
    vt->header.tag = BOX_VIRTUAL_THREAD;
    vt->id = npl_allocate_thread_id();
    NPL_DIAG_ADD(vthreads_created, 1);
    vt->header.flags = 0;
    vt->name = name;
    vt->end_result = npl_unspecified();
    vt->end_exception = npl_false();
    vt->thunk = thunk;
    vt->root = npl_nil();
    vt->continuation = npl_nil();
    vt->work = npl_nil();
    vt->resume_value = npl_unspecified();
    vt->wind = npl_nil();
    vt->handler = npl_nil();
    vt->parameters = parameters;
    vt->pending_extent_key = npl_nil();
    vt->initial_handler = npl_nil();
    vt->prompts = npl_nil();
    vt->prompt_overrides = npl_nil();
    vt->prompt_splices = npl_nil();
    vt->parameterization = npl_nil();
    vt->parameter_cells = npl_nil();
    vt->thread_cells = npl_nil();
    vt->default_prompt = npl_nil();
    vt->segment = npl_nil();
    vt->marks = npl_nil();
    vt->next_segment_id = 1;
    vt->next_wind_id = 1;
    vt->state = NPL_VTHREAD_NEW;
    vt->park_count = 0;
    vt->resume_count = 0;
    vt->migration_count = 0;
    vt->carrier_index = 0;
    vt->carrier_context = NULL;
    vt->queue_next = NULL;
    vt->join_waiters = NULL;
    vt->wait_join_target = NULL;
    vt->wait_next = NULL;
    vt->sleep_deadline.tv_sec = 0;
    vt->sleep_deadline.tv_nsec = 0;
    vt->sleep_armed = 0;
    vt->io_wait_fd = 0;
    vt->io_wait_events = 0;
    vt->io_wait_timeout_ms = 0;
    vt->io_wait_armed = 0;
    vt->io_wait_cancelled = 0;
    vt->io_wait_registered = 0;
    vt->io_wait_release = NULL;
    vt->io_wait_release_context = NULL;

    NplVal value = boxed(vt);
    npl_gc_root(&value);
    NplVal root = npl_make_closure(vthread_done, value, 1);
    npl_vthread_set_field(vt, &vt->root, root);
    /* creation-time inheritance. Ordinary cells are shared when the
     * creator is inside an explicit parameterization; thread-local cells are
     * cloned (inheritable entries only). */
    NplVal parameterization = npl_parameterization_inherit();
    npl_gc_root(&parameterization);
    NplVal thread_cells =
        npl_thread_cells_snapshot(npl_ctx()->thread_local_cells);
    npl_gc_root(&thread_cells);
    npl_vthread_set_field(vt, &vt->parameterization, parameterization);
    npl_vthread_set_field(vt, &vt->parameter_cells,
                          npl_parameterization_cells(parameterization));
    npl_vthread_set_field(vt, &vt->thread_cells, thread_cells);
    npl_gc_unroot(&thread_cells);
    npl_gc_unroot(&parameterization);
    npl_gc_write_barrier(vt, parameters);
    npl_gc_write_barrier(vt, vt->name);
    npl_gc_write_barrier(vt, thunk);
    npl_gc_unroot(&value);
    npl_gc_unroot(&parameters);
    npl_gc_unroot(&name);
    npl_gc_unroot(&thunk);

    /* Registration happens at start, not creation: an unstarted virtual
     * thread that the caller discards must not stay a permanent strong root. */
    return value;
}

NplVal npl_vthread_p(NplVal value)
{
    return tagged(value, BOX_VIRTUAL_THREAD) ? npl_true() : npl_false();
}

NplVal npl_vthread_name(NplVal value)
{
    return require_vthread(value, "virtual-thread-name")->name;
}

NplVal npl_vthread_current(void)
{
    NplVirtualThread *vt = (NplVirtualThread *)CTX->logical_thread;
    return vt ? boxed(vt) : npl_false();
}

/* The creator's dynamic environment, inherited by a new virtual thread.
 * mount_new clones it under the carrier's ownership. */
NplVal npl_vthread_current_parameters(void)
{
    return CTX->current_parameters;
}

NplVal npl_vthread_root(void)
{
    NplVirtualThread *vt = (NplVirtualThread *)CTX->logical_thread;
    return vt ? vt->root : npl_false();
}

NplVal npl_vthread_end_exception(NplVal value)
{
    return require_vthread(value, "virtual-thread-join!")->end_exception;
}

int npl_vthread_park_count(NplVal value)
{
    return require_vthread(value, "virtual-thread-park-count")->park_count;
}

int npl_vthread_resume_count(NplVal value)
{
    return require_vthread(value, "virtual-thread-resume-count")->resume_count;
}

int npl_vthread_migration_count(NplVal value)
{
    return require_vthread(value,
                           "virtual-thread-migration-count")->migration_count;
}

/* Capture the raw CPS continuation. The emitted control-transfer form does
 * `call $npl_vthread_park(l K)` followed by `ret 2` and no tail request, so
 * returning here ends the current trampoline. */
static NplVal raw_continuation(NplVal continuation)
{
    while (npl_is_boxed(continuation) &&
           npl_header(continuation)->tag == BOX_CONTINUATION_SEGMENT)
        continuation = ((NplContinuationSegment *)
                            npl_header(continuation))->closure;
    return continuation;
}

/* Suspend the running virtual thread on something other than a plain yield:
 * a join, a sleep, or an I/O wait. Unlike the yield fast path this has to
 * order itself against the joiner, the timer thread and the io-poller, so it
 * takes the scheduler lock. */
static void park_blocked(NplVirtualThread *vt)
{
    int register_io = 0;
    int register_sleep = 0;
    int64_t sleep_deadline_ms = 0;
    int abandoned = 0;
    void (*abandoned_lease)(void *) = NULL;
    void *abandoned_lease_ctx = NULL;
    intptr_t io_fd = 0;
    int io_events = 0;
    int io_timeout = 0;

    npl_vthread_sched_lock();
    npl_vthread_set_state(vt, NPL_VTHREAD_SUSPENDED);
    vt->park_count++;
    if (vt->wait_join_target) {
        NplVirtualThread *target = vt->wait_join_target;
        vt->wait_join_target = NULL;
        if (npl_vthread_state(target) == NPL_VTHREAD_TERMINATED) {
            int count = npl_vthread_sched_ensure_locked();
            npl_vthread_sched_submit_locked(vt, vt->carrier_index % count);
        } else {
            vt->wait_next = target->join_waiters;
            target->join_waiters = vt;
        }
    } else if (vt->sleep_armed) {
        vt->sleep_armed = 0;
        sleep_deadline_ms =
            (int64_t)vt->sleep_deadline.tv_sec * 1000 +
            (int64_t)((vt->sleep_deadline.tv_nsec + 999999L) / 1000000L);
        register_sleep = 1;
    } else if (vt->io_wait_armed && vt->io_wait_cancelled) {
        /* The descriptor was closed after this thread armed but before it
         * parked. Registering now would wait on a descriptor the OS may
         * already have handed to an unrelated socket, so resume as closed
         * instead. */
        npl_vthread_registry_unarm_io_locked(vt);
        vt->io_wait_armed = 0;
        vt->io_wait_cancelled = 0;
        abandoned_lease = vt->io_wait_release;
        abandoned_lease_ctx = vt->io_wait_release_context;
        vt->io_wait_release = NULL;
        vt->io_wait_release_context = NULL;
        npl_vthread_set_field(vt, &vt->resume_value,
                              npl_fixnum(NPL_IO_RES_CLOSED));
        int count = npl_vthread_sched_ensure_locked();
        npl_vthread_sched_submit_locked(vt, vt->carrier_index % count);
        abandoned = 1;
    } else if (vt->io_wait_armed) {
        io_fd = vt->io_wait_fd;
        io_events = vt->io_wait_events;
        io_timeout = vt->io_wait_timeout_ms;
        npl_vthread_registry_unarm_io_locked(vt);
        vt->io_wait_armed = 0;
        register_io = 1;
    }
    npl_vthread_sched_unlock();
    CTX->logical_thread = NULL;
    /* The wait never reaches the poller, so nothing else will release the
     * armer's resource. Invoke the lease captured before submission so a
     * resumed carrier cannot have its next wait's lease clobbered. */
    if (abandoned && abandoned_lease) abandoned_lease(abandoned_lease_ctx);
    if (register_sleep)
        npl_io_poller_register_vthread_sleep(sleep_deadline_ms, vt);
    if (register_io)
        npl_io_poller_register_vthread(io_fd, io_events, io_timeout, vt);
}

void npl_vthread_park(NplVal continuation)
{
    continuation = raw_continuation(continuation);
    NplVirtualThread *vt = (NplVirtualThread *)CTX->logical_thread;
    if (!vt || npl_vthread_state(vt) != NPL_VTHREAD_RUNNING)
        npl_primitive_error("virtual-thread-yield!",
                            "no active virtual thread", npl_nil());
    if (!npl_is_nil(vt->continuation))
        npl_primitive_error("virtual-thread-yield!",
                            "scheduler continuation already suspended",
                            npl_nil());
    if (!tagged(continuation, BOX_CLOSURE))
        npl_primitive_error("virtual-thread-yield!",
                            "invalid scheduler continuation", continuation);

    npl_vthread_set_field(vt, &vt->continuation, continuation);
    npl_vthread_set_field(vt, &vt->resume_value, npl_unspecified());
    npl_vthread_save_state(vt);

    if (vt->wait_join_target || vt->sleep_armed || vt->io_wait_armed) {
        park_blocked(vt);
        return;
    }

    /* Plain yield. This is the hot path, so it takes no scheduler lock: the
     * record is owned by this carrier, and the push only needs the queue's
     * own lock plus (when some carrier is parked) a wake. */
    npl_vthread_set_state(vt, NPL_VTHREAD_SUSPENDED);
    vt->park_count++;
    int count = npl_vthread_sched_queue_count();
    if (count <= 0)
        npl_primitive_error("virtual-thread-yield!",
                            "scheduler queues are not initialized", npl_nil());
    int target = vt->carrier_index;
    if (npl_vthread_sched_force_migrate())
        target = (vt->carrier_index + 1) % count;
    npl_vthread_sched_push_local(target, vt);
    CTX->logical_thread = NULL;
    /* Deliberately no npl_tail_request: the trampoline breaks. */
}

/* final increment: park a virtual thread until a synchronous blocking
 * operation completes on a helper pthread. `work` is a 0-argument thunk;
 * `continuation` is the raw CPS continuation of the virtual thread. Outside a
 * virtual thread the work runs synchronously (no substrate involved). */
void npl_vthread_await(NplVal work, NplVal continuation)
{
    NplVirtualThread *vt = (NplVirtualThread *)CTX->logical_thread;
    if (!vt) {
        npl_tail_request_closure(work, 1, &continuation);
        return;
    }
    if (npl_vthread_state(vt) != NPL_VTHREAD_RUNNING)
        npl_primitive_error("virtual-thread-block!",
                            "no active virtual thread", npl_nil());
    if (!npl_is_nil(vt->continuation))
        npl_primitive_error("virtual-thread-block!",
                            "scheduler continuation already suspended",
                            npl_nil());
    if (!tagged(work, BOX_CLOSURE))
        npl_primitive_error("virtual-thread-block!", "expected a procedure",
                            work);
    continuation = raw_continuation(continuation);
    if (!tagged(continuation, BOX_CLOSURE))
        npl_primitive_error("virtual-thread-block!",
                            "invalid scheduler continuation", continuation);

    npl_vthread_set_field(vt, &vt->continuation, continuation);
    npl_vthread_set_field(vt, &vt->work, work);
    npl_vthread_set_field(vt, &vt->resume_value, npl_unspecified());
    npl_vthread_save_state(vt);
    /* The record is owned by this carrier, so publishing it needs no
     * scheduler lock; the helper queue has its own. */
    npl_vthread_set_state(vt, NPL_VTHREAD_SUSPENDED);
    vt->park_count++;
    npl_vthread_helper_submit(vt);
    CTX->logical_thread = NULL;
    /* Deliberately no npl_tail_request: the carrier loop regains control. */
}

/* ---- scheduler lifetime ---- */

static void *carrier_entry(void *argument);

static void start_carriers(void)
{
    npl_vthread_sched_lock();
    int count = npl_vthread_sched_ensure_locked();
    npl_vthread_sched_unlock();
    g_carrier_handles = (pthread_t *)calloc((size_t)count, sizeof(pthread_t));
    if (!g_carrier_handles) npl_runtime_oom_internal();
    for (int i = 0; i < count; i++) {
        if (pthread_create(&g_carrier_handles[i], NULL,
                           carrier_entry, (void *)(intptr_t)i) != 0) {
            fprintf(stderr, "virtual thread: cannot start carrier\n");
            exit(1);
        }
    }
    npl_vthread_helper_configure();
    npl_vthread_helper_start();
}

NplVal npl_vthread_start(NplVal value)
{
    NplVirtualThread *vt = require_vthread(value, "virtual-thread-start!");
    int already = 0;
    /* Claim the NEW state under the lock: a concurrent second start must not
     * enqueue the same record twice (self-loop / double resume). */
    npl_vthread_sched_lock();
    int count = npl_vthread_sched_ensure_locked();
    if (npl_vthread_state(vt) != NPL_VTHREAD_NEW) {
        already = 1;
    } else {
        npl_vthread_registry_add_locked(value); /* rooted once schedulable */
        npl_vthread_set_state(vt, NPL_VTHREAD_RUNNABLE);
        int target = (int)(g_next_carrier % (unsigned)count);
        g_next_carrier++;
        npl_vthread_sched_push_locked(target, vt);
        if (npl_vthread_sched_force_migrate())
            npl_vthread_sched_wake_carrier_locked(target);
        else
            npl_vthread_sched_wake_one_locked();
    }
    npl_vthread_sched_unlock();
    if (already)
        npl_primitive_error("virtual-thread-start!",
                            "virtual thread already started", value);
    /* A started virtual thread must run without requiring a join first. */
    if (!g_defer_start) npl_virtual_thread_run();
    return value;
}

/* Carriers normally start with the first virtual-thread-start!. The C
 * acceptance harness enqueues a whole batch before starting them so its
 * round-robin ordering is deterministic. */
void npl_virtual_thread_defer_start(void)
{
    g_defer_start = 1;
    npl_vthread_sched_lock();
    npl_vthread_sched_force_migrate_set(1);
    npl_vthread_sched_unlock();
}

void npl_virtual_thread_run(void)
{
    g_defer_start = 0;
    pthread_once(&g_carrier_once, start_carriers);
}

NplVal npl_vthread_join(NplVal value)
{
    NplVirtualThread *vt = require_vthread(value, "virtual-thread-join!");
    npl_virtual_thread_run();
    /* The caller is a native thread or a helper worker (virtual callers go
     * through virtual-thread-block! in the library). Publish a safe snapshot
     * so a collection never waits on this wait. */
    /* The caller is a native thread or a helper worker (virtual callers go
     * through virtual-thread-block! in the library). The scheduler publishes a
     * safe snapshot for the whole wait, so a collection never waits on it. */
    NplVal result = npl_unspecified();
    NplVal exc = npl_false();
    npl_vthread_sched_join_blocking(vt, &result, &exc);
    /* Mirror native thread-join!: re-raise the target's uncaught exception
     * instead of silently returning an unspecified end result. */
    if (!npl_is_false(exc)) npl_raise_record(exc);
    return result;
}

NplVal npl_vthread_try_join(NplVal value, NplVal sentinel)
{
    NplVirtualThread *vt = require_vthread(value, "virtual-thread-join!");
    npl_virtual_thread_run();
    npl_vthread_sched_lock();
    if (npl_vthread_state(vt) != NPL_VTHREAD_TERMINATED) {
        npl_vthread_sched_unlock();
        return sentinel;
    }
    NplVal result = vt->end_result;
    NplVal exc = vt->end_exception;
    npl_vthread_sched_unlock();
    if (!npl_is_false(exc)) npl_raise_record(exc);
    return result;
}

NplVal npl_vthread_arm_join(NplVal target_val)
{
    NplVirtualThread *vt = (NplVirtualThread *)CTX->logical_thread;
    NplVirtualThread *target = require_vthread(target_val, "virtual-thread-join!");
    if (vt) vt->wait_join_target = target;
    return npl_unspecified();
}

NplVal npl_vthread_arm_sleep(NplVal timeout)
{
    struct timespec deadline;
    int has_deadline = 0;
    (void)npl_thread_timeout(timeout, &deadline, &has_deadline,
                             "virtual-thread-sleep!");
    if (!has_deadline)
        npl_primitive_error("virtual-thread-sleep!",
                            "timeout cannot be #f", timeout);
    NplVirtualThread *vt = (NplVirtualThread *)CTX->logical_thread;
    if (vt) {
        vt->sleep_deadline = deadline;
        vt->sleep_armed = 1;
    }
    return npl_unspecified();
}

/* Cancel a virtual thread that armed an I/O wait on `fd` but has not parked
 * yet. npl_io_poller_cancel_fd only reaches waiters already linked into the
 * poller, so a close landing in the arm-to-park window would otherwise leave
 * the thread to register on a descriptor the OS may have reused. */
void npl_vthread_cancel_armed_io(intptr_t fd)
{
    npl_vthread_sched_lock();
    npl_vthread_registry_cancel_armed_io_locked(fd);
    npl_vthread_sched_unlock();
}

void npl_vthread_io_resume(NplVirtualThread *vt, int result)
{
    void (*lease_release)(void *) = NULL;
    void *lease_ctx = NULL;
    npl_vthread_sched_lock();
    /* Capture and clear this completed wait's lease before submitting vt so
     * another carrier resuming vt cannot install a new lease that we then
     * clobber after unlocking. */
    lease_release = vt->io_wait_release;
    lease_ctx = vt->io_wait_release_context;
    vt->io_wait_release = NULL;
    vt->io_wait_release_context = NULL;
    if (!npl_vthread_sched_shutting_down() &&
        npl_vthread_state(vt) == NPL_VTHREAD_SUSPENDED) {
        __atomic_store_n(&vt->resume_value, npl_fixnum(result), __ATOMIC_RELEASE);
        npl_vthread_set_state(vt, NPL_VTHREAD_RUNNABLE);
        int count = npl_vthread_sched_ensure_locked();
        npl_vthread_sched_submit_locked(vt, vt->carrier_index % count);
    }
    npl_vthread_sched_unlock();
    if (lease_release) lease_release(lease_ctx);
}

void npl_virtual_thread_set_carriers(int count)
{
    npl_vthread_sched_lock();
    npl_vthread_sched_set_carriers_locked(count);
    npl_vthread_sched_unlock();
}

void npl_virtual_thread_set_force_migrate(int enabled)
{
    npl_vthread_sched_force_migrate_set(enabled);
}

void npl_virtual_thread_shutdown(void)
{
    npl_vthread_sched_lock();
    npl_vthread_sched_begin_shutdown_locked();
    npl_vthread_sched_unlock();
    npl_vthread_helper_shutdown();
    if (g_carrier_handles) {
        /* pthread_join is an unwrapped C wait with no poll site. */
        npl_gc_exclude();
        int count = npl_vthread_sched_queue_count();
        for (int i = 0; i < count; i++)
            (void)pthread_join(g_carrier_handles[i], NULL);
        npl_gc_include();
        free(g_carrier_handles);
        g_carrier_handles = NULL;
    }
    /* Drain and stop the poller before dropping the virtual-thread GC root
     * list so no sleeping or I/O-waiting record remains referenced by the
     * poller after npl_vthread_sched_release clears g_all_head. */
    npl_io_poller_shutdown();
    npl_vthread_sched_release();
}

/* ---- the carrier loop ---- */

/* Claim a dequeued record. The carrier owns it from here: no other thread
 * can reach it, so no lock is needed even though a joiner may be reading
 * `state` concurrently (which is why state access is atomic). */
static void claim_record(NplVirtualThread *vt, int *first, int *invalid)
{
    int fresh = npl_vthread_state(vt) == NPL_VTHREAD_RUNNABLE &&
                vt->resume_count == 0 && vt->park_count == 0;
    *first = fresh;
    npl_vthread_set_state(vt, NPL_VTHREAD_RUNNING);
    *invalid = !fresh && npl_is_nil(vt->continuation);
    if (!*invalid && !fresh && vt->carrier_context != (void *)npl_ctx())
        vt->migration_count++;
}

static void *carrier_entry(void *argument)
{
    int index = (int)(intptr_t)argument;
    uintptr_t marker = 0;
    (void)npl_thread_attach_exact(
        (uintptr_t)(void *)&marker + sizeof(marker));
    npl_vthread_clear_carrier_state();

    for (;;) {
        /* Poll safepoint once per dispatch so a busy carrier never stalls STW. */
        npl_safepoint_poll();

        /* Fast path: this carrier's own queue, without the scheduler lock. */
        NplVirtualThread *vt = NULL;
        if (!npl_vthread_sched_shutting_down())
            vt = npl_vthread_sched_pop_local(index);
        /* Slow path: park until work appears anywhere -- this queue again,
         * the injection queue, or another carrier's queue to steal from. */
        if (!vt) vt = npl_vthread_sched_park_for_work(index);
        if (!vt) break;

        int first = 0;
        int invalid = 0;
        claim_record(vt, &first, &invalid);
        if (invalid) {
            fprintf(stderr,
                    "virtual thread: one-shot scheduler continuation "
                    "resumed twice\n");
            exit(1);
        }

        /* A root abort may happen inside a synchronous library callback,
         * where a tail call cannot leave the nested trampoline. The mount
         * landing pad unwinds that C stack; the root finisher has already
         * published the virtual thread's result. */
        jmp_buf mount_jump;
        int saved_root_count = npl_gc_root_count_internal();
        int saved_handle_count = npl_handle_count_internal();
        uintptr_t saved_stack_bottom = npl_gc_stack_bottom_internal();
        NplSyncFrame *volatile saved_sync_frame = CTX->sync_frame;
        CTX->mount_jump = &mount_jump;
        if (setjmp(mount_jump) == 0) {
            NplVal argv[1];
            if (first) {
                npl_vthread_mount_new(vt);
                argv[0] = npl_vthread_root_finish_closure(vt->root);
                (void)npl_apply(vt->thunk, 1, argv);
            } else {
                NplVal token = vt->continuation;
                vt->continuation = npl_nil();
                vt->resume_count++;
                npl_vthread_restore_state(vt);
                /* A yield resumes with an unspecified value; an await resumes
                 * with the helper's work result. */
                argv[0] = vt->resume_value;
                vt->resume_value = npl_nil();
                (void)npl_apply(token, 1, argv);
            }
        } else {
            npl_shared_release_all();
            npl_trampoline_release_abandoned();
            CTX->sync_frame = saved_sync_frame;
            npl_gc_restore_root_count_internal(saved_root_count);
            npl_handle_restore_count_internal(saved_handle_count);
            (void)npl_gc_swap_stack_bottom(saved_stack_bottom);
        }
        CTX->mount_jump = NULL;
        /* npl_apply returned: either a yield (park saved the state) or the
         * private root/uncaught handler finished the thread. Clear the
         * carrier so the next virtual thread starts from its own state. */
        npl_vthread_clear_carrier_state();
    }

    npl_thread_detach();
    return NULL;
}
