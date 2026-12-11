/*
 * thread-entry.c — native thread pthread entry, initial continuation and
 * termination landing pad.
 *
 * Split from thread-lifecycle.c so the lifecycle/scheduler operations and the
 * thread's own root protocol stay separate.  The entry inherits the
 * creation-time dynamic state (legacy binding chain, ordinary
 * parameterization and thread-local cells) under the new logical thread.
 */
#define _POSIX_C_SOURCE 200809L
#include "npl.h"
#include "thread.h"
#include "thread-sched.h"
#include <pthread.h>
#include <setjmp.h>
#include <stdio.h>
#include <stdlib.h>

static NplVal boxed(void *header)
{
    return (NplVal)(uintptr_t)header | TAG_BOXED;
}

/* SRFI 18: the initial continuation stores its result in the end-result
 * field of the (then) current thread and terminates it. Resolve the thread
 * at call time: this closure sits at the bottom of the CPS chain, so a
 * continuation captured on one thread and invoked on another reaches it on
 * the invoking thread. */
static NplVal thread_done(NplVal environment, int64_t argc, NplVal *argv)
{
    (void)environment;
    (void)argc;
    NplVal self = npl_thread_current_object();
    NplThread *thread = (NplThread *)npl_header(self);
    thread->end_result = argv[0];
    npl_gc_write_barrier(thread, argv[0]);
    /* Returning with no pending tail request ends the *current* thread's
     * outermost trampoline; the post-setjmp termination path then abandons
     * its mutexes, marks it terminated and wakes joiners. */
    return npl_nil();
}

/* SRFI 18: the initial exception handler records an uncaught-exception
 * object in the (then) current thread and terminates it. It never longjmps
 * to a jmp_buf captured from another (possibly dead) thread. */
static NplVal thread_uncaught(NplVal environment, int64_t argc, NplVal *argv)
{
    (void)environment;
    (void)argc;
    NplVal exc = npl_thread_exception(NPL_EXC_UNCAUGHT, argv[0]);
    npl_thread_finish_current(exc);
    /* The primordial thread has no setjmp target: fall through so raise
     * reports the error object and exits, as it did before. */
    return npl_nil();
}

/* Boot the thread's thunk through a real trampoline so non-closure procedures
 * (parameter objects) can dispatch through npl_tail_request_closure. */
static NplVal thread_boot(NplVal environment, int64_t argc, NplVal *argv)
{
    npl_tail_request_closure(environment, argc, argv);
    return npl_nil();
}

/* The thread's initial continuation also closes the default prompt: a
 * composable invocation that reaches the thread root returns through its
 * one-shot override, and an abort to the default prompt ends the thread with
 * the handler's values. */
static NplVal thread_root_return(NplVal environment, int64_t argc,
                                 NplVal *argv)
{
    NplVal result = argc > 1 ? argv[0] : npl_nil();
    npl_tail_request_closure(environment, 1, &result);
    return npl_nil();
}

static NplVal thread_root_finish(NplVal environment, int64_t argc,
                                 NplVal *argv)
{
    if (argc != 1) {
        fprintf(stderr, "thread: invalid root result\n");
        exit(1);
    }
    NplVal result = npl_default_prompt_finish_value(argv[0]);
    npl_tail_request_closure(environment, 1, &result);
    return npl_nil();
}

void *npl_thread_entry(void *argument)
{
    NplThread *thread = (NplThread *)argument;
    NplVal self = boxed(thread);
    /* pthread_create makes a joinable pthread; nobody joins a worker, so
     * detach it to release its native resources on exit. */
    (void)pthread_detach(pthread_self());
    uintptr_t marker = 0;
    /* The top of an NPL thread's C stack is this frame (pthread's start
     * frames above hold no NplVal), so this is the exact conservative bound. */
    NplThreadContext *context = npl_thread_attach_exact(
        (uintptr_t)(void *)&marker + sizeof(marker));
    context->current_thread_object = self;
    thread->context = context;
    /* The object is now rooted by this thread's own context; drop the
     * independent startup root so a cancelled creator cannot strand it. */
    npl_pending_thread_remove(self);
    /* Release the creator's startup handshake: from now on this object is
     * rooted by this thread's own context. */
    __sync_synchronize();
    __sync_fetch_and_add(&thread->registered, 1);

    /* SRFI 18: inherit the dynamic environment, but with a fresh initial
     * exception handler and an empty dynamic-wind stack. The initial
     * continuation and initial handler act on the (then) current thread, so
     * their closures are thread-agnostic (environment = nil) and resolve
     * npl_ctx() when invoked; the initial handler frame is marked so a
     * captured chain can replace it with the invoking thread's own. */
    context->current_parameters =
        npl_clone_parameter_bindings(thread->parameters);
    context->current_parameterization = thread->parameterization;
    context->parameter_cells =
        npl_parameterization_cells(thread->parameterization);
    context->thread_local_cells = thread->thread_cells;
    context->current_wind = npl_nil();
    context->current_handler = npl_nil();
    NplVal handler = npl_make_closure(thread_uncaught, npl_nil(), 2);
    context->initial_handler = npl_handler_push_initial(handler);

    size_t saved_roots = npl_gc_root_count_internal();
    int saved_cleanup = npl_cleanup_depth();
    if (setjmp(thread->terminate_jump) == 0) {
        /* The jump target is live now. Publish `armed` under the scheduler
         * lock so npl_thread_terminate can start forwarding cancellations to
         * the coordinator flag; before this point a forwarded request could
         * longjmp on a still-zeroed jmp_buf. Then replay any request that
         * arrived during the startup window (before context was published). */
        npl_sched_lock_enter();
        thread->armed = 1;
        int cancelled = thread->cancel_requested;
        npl_sched_lock_leave();
        if (cancelled) npl_safepoint_cancelled();
        NplVal continuation = npl_make_closure(thread_done, npl_nil(), 1);
        npl_default_prompt_begin();
        npl_default_prompt_set_root(self, NPL_PROMPT_ROOT_NATIVE);
        NplVal prompt = npl_default_prompt_current();
        NplVal root_return =
            npl_make_closure(thread_root_return, continuation, -1);
        npl_prompt_set_escape(prompt, root_return);
        npl_prompt_set_return(prompt, root_return);
        NplVal root_finish =
            npl_make_closure(thread_root_finish, continuation, 1);
        NplVal arguments[1] = { root_finish };
        (void)npl_trampoline(thread_boot, thread->thunk, 1, arguments);
    }

    /* Unified termination: normal return, uncaught raise (longjmp), or
     * cooperative cancellation (longjmp). A longjmp may have skipped frames
     * holding the shared-object lock or a blocked-GC region, and
     * npl_thread_finish_current / npl_thread_terminate excluded this thread
     * before jumping. Re-include before allocating terminated_exception so
     * the heap allocation participates normally in STW coordination. */
    npl_shared_release_all();
    npl_cleanup_release_to(saved_cleanup);
    npl_gc_restore_root_count_internal(saved_roots);
    if (context->blocked || context->blocked_depth > 0) {
        context->blocked_depth = 1;
        npl_gc_block_end();
    }
    npl_gc_include();
    /* A termination request can arrive after this thread's last poll. The
     * terminator sets cancel_requested under npl_sched_lock and waits for
     * TERMINATED, so resolve the pending request under that same lock BEFORE
     * publishing termination; otherwise thread-join! returns the normal
     * result instead of raising a terminated-thread exception. Allocate the
     * exception outside the lock. */
    NplVal terminated_exception =
        npl_thread_exception(NPL_EXC_TERMINATED_THREAD, npl_unspecified());
    npl_gc_root(&terminated_exception);
    npl_sched_lock_enter();
    if (thread->cancel_requested && npl_is_false(thread->end_exception)) {
        thread->end_exception = terminated_exception;
        npl_gc_write_barrier(thread, terminated_exception);
    }
    thread->armed = 0;
    npl_sched_abandon_mutexes(thread);
    npl_sched_finish(thread, 1);
    npl_sched_lock_leave();
    npl_gc_unroot(&terminated_exception);

    /* A longjmp may have skipped trampoline epilogues; free their argument
     * buffers, then drop every pointer to those dead C frames. */
    npl_trampoline_release_abandoned();
    context->sync_frame = NULL;
    context->escape_depth = 0;
    context->current_handler = npl_nil();
    context->current_wind = npl_nil();
    context->current_parameters = npl_nil();
    npl_thread_detach();
    return NULL;
}
