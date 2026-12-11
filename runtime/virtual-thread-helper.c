/*
 * virtual-thread-helper.c — the helper-worker pool for synchronous blocking
 * work. Split out of virtual-thread.c so the carrier loop and the object
 * lifecycle do not also own a second thread pool.
 *
 * Work items are virtual-thread records (their `work` field holds the thunk),
 * so they are already strong roots through the scheduler registry and this
 * queue needs no GC root of its own. A helper is a normal attached mutator;
 * it parks with npl_gc_block_begin/end while idle. The pool grows up to a
 * bounded cap when every helper is busy, so a queued item is never left
 * without a helper just because the existing ones are all blocked.
 */
#define _POSIX_C_SOURCE 200809L

#include "npl.h"
#include "thread.h"
#include "thread-sched.h"
#include "virtual-thread-helper.h"
#include "virtual-thread-internal.h"
#include "virtual-thread-sched.h"
#include <errno.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

#define CTX npl_ctx()

#define NPL_VTHREAD_HELPERS 2
#define NPL_VTHREAD_DEFAULT_MAX_HELPERS 64

static int g_helper_max = NPL_VTHREAD_DEFAULT_MAX_HELPERS;
static NplVirtualThread *g_work_head;
static NplVirtualThread *g_work_tail;
static int g_helper_queued;     /* items no helper has claimed yet */
static int g_helper_idle;       /* helpers waiting for work */
static pthread_mutex_t g_helper_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t g_helper_cond = PTHREAD_COND_INITIALIZER;
static pthread_t *g_helper_handles;
static int g_helper_count;
static int g_helper_capacity;
static int g_helpers_started;
static int g_helper_shutdown;

static void helper_spawn(void);
static void *helper_entry(void *argument);

static NplVal boxed_vthread(NplVirtualThread *vt)
{
    return (NplVal)(uintptr_t)vt | TAG_BOXED;
}

void npl_vthread_helper_configure(void)
{
    const char *max_h = getenv("NPL_VTHREAD_MAX_HELPERS");
    if (!max_h || !*max_h) return;
    char *end = NULL;
    errno = 0;
    long cap = strtol(max_h, &end, 10);
    if (errno == 0 && end != max_h && *end == '\0' &&
        cap >= NPL_VTHREAD_HELPERS && cap <= 1024)
        g_helper_max = (int)cap;
}

static void helper_enqueue(NplVirtualThread *vt)
{
    vt->queue_next = NULL;
    if (g_work_tail) g_work_tail->queue_next = vt;
    else g_work_head = vt;
    g_work_tail = vt;
    g_helper_queued++;
}

static NplVirtualThread *helper_dequeue(void)
{
    NplVirtualThread *vt = g_work_head;
    if (!vt) return NULL;
    g_work_head = vt->queue_next;
    if (!g_work_head) g_work_tail = NULL;
    vt->queue_next = NULL;
    g_helper_queued--;
    return vt;
}

/* Called with g_helper_lock held. */
static void helper_spawn(void)
{
    if (g_helper_shutdown) return;   /* nothing new during shutdown */
    if (g_helper_count == g_helper_capacity) {
        int capacity = g_helper_capacity ? g_helper_capacity * 2 : 8;
        pthread_t *grown = (pthread_t *)realloc(
            g_helper_handles, (size_t)capacity * sizeof(pthread_t));
        if (!grown) npl_runtime_oom_internal();
        g_helper_handles = grown;
        g_helper_capacity = capacity;
    }
    if (pthread_create(&g_helper_handles[g_helper_count], NULL,
                       helper_entry, NULL) != 0) {
        fprintf(stderr, "virtual thread: cannot start helper\n");
        exit(1);
    }
    g_helper_count++;
}

void npl_vthread_helper_start(void)
{
    pthread_mutex_lock(&g_helper_lock);
    for (int i = 0; i < NPL_VTHREAD_HELPERS; i++)
        helper_spawn();
    g_helpers_started = 1;
    pthread_mutex_unlock(&g_helper_lock);
}

void npl_vthread_helper_submit(NplVirtualThread *vt)
{
    pthread_mutex_lock(&g_helper_lock);
    helper_enqueue(vt);
    /* Grow when more items are queued than helpers can still claim. A
     * broadcast wakes every idle helper but g_helper_idle is not decremented
     * until they reacquire this lock, so comparing against it alone
     * under-counts a burst; g_helper_queued counts items no helper has
     * dequeued yet. */
    if (g_helper_queued > g_helper_idle && g_helper_count < g_helper_max)
        helper_spawn();
    pthread_cond_signal(&g_helper_cond);
    pthread_mutex_unlock(&g_helper_lock);
}

void npl_vthread_helper_shutdown(void)
{
    pthread_mutex_lock(&g_helper_lock);
    g_helper_shutdown = 1;
    pthread_cond_broadcast(&g_helper_cond);
    pthread_mutex_unlock(&g_helper_lock);
    if (!g_helpers_started) return;
    npl_gc_exclude();
    for (int i = 0; i < g_helper_count; i++)
        (void)pthread_join(g_helper_handles[i], NULL);
    npl_gc_include();
    g_helpers_started = 0;
    free(g_helper_handles);
    g_helper_handles = NULL;
    g_helper_count = 0;
    g_helper_capacity = 0;
}

/* Completion of a work thunk on a helper pthread: store the result and hand
 * the virtual thread back to the scheduler. In force-migrate mode it goes to
 * the NEXT carrier, so the await resumes as a migrated scheduler token. */
static NplVal helper_done(NplVal environment, int64_t argc, NplVal *argv)
{
    (void)argc;
    NplVirtualThread *vt = (NplVirtualThread *)npl_header(environment);
    npl_vthread_set_field(vt, &vt->resume_value, argv[0]);
    npl_vthread_set_field(vt, &vt->work, npl_nil());
    npl_vthread_sched_lock();
    int count = npl_vthread_sched_ensure_locked();
    npl_vthread_sched_submit_locked(vt, (vt->carrier_index + 1) % count);
    npl_vthread_sched_unlock();
    return npl_nil();   /* ends the helper's trampoline */
}

static void *helper_entry(void *argument)
{
    (void)argument;
    uintptr_t marker = 0;
    /* This frame is the top of the helper's C stack: the pthread start frames
     * above it hold no NplVal, and the trampoline frames for the work thunk
     * are below it. A hardcoded +4096 slack could point past the stack
     * mapping into a guard page, so keep the exact bound from attach. */
    (void)npl_thread_attach_exact(
        (uintptr_t)(void *)&marker + sizeof(marker));

    for (;;) {
        npl_gc_block_begin();
        pthread_mutex_lock(&g_helper_lock);
        while (!g_work_head && !g_helper_shutdown) {
            g_helper_idle++;
            pthread_cond_wait(&g_helper_cond, &g_helper_lock);
            g_helper_idle--;
        }
        NplVirtualThread *vt = g_helper_shutdown ? NULL : helper_dequeue();
        pthread_mutex_unlock(&g_helper_lock);
        npl_gc_block_end();
        if (!vt) break;

        if (!npl_is_boxed(vt->work) ||
            npl_header(vt->work)->tag != BOX_CLOSURE) {
            fprintf(stderr, "virtual thread: invalid await work thunk\n");
            exit(1);
        }
        /* A raise inside the blocking thunk must terminate the virtual thread
         * with an uncaught exception (and wake joiners), not exit the
         * process. The helper's fresh context has an empty handler chain
         * otherwise. */
        NplVal handler = npl_make_closure(npl_vthread_uncaught,
                                          boxed_vthread(vt), 2);
        npl_gc_root(&handler);
        CTX->current_handler = npl_nil();
        CTX->initial_handler = npl_handler_push_initial(handler);
        npl_gc_unroot(&handler);
        NplVal done = npl_make_closure(helper_done, boxed_vthread(vt), 1);
        /* Root the completion closure for the whole trampoline run: it is the
         * work thunk's trailing continuation and must survive any collection
         * triggered by a concurrent collector. */
        npl_gc_root(&done);
        NplVal argv[1] = { done };
        /* The thunk runs on this helper's own trampoline/C stack. No carrier
         * is blocked and the suspended virtual thread retains no C frame. */
        (void)npl_apply(vt->work, 1, argv);
        npl_gc_unroot(&done);
        CTX->current_handler = npl_nil();
        CTX->initial_handler = npl_nil();
    }

    npl_thread_detach();
    return NULL;
}
