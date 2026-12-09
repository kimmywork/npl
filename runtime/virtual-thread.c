/*
 * virtual-thread.c — M:N virtual-thread substrate over carrier pthreads.
 *
 * M carrier pthreads each own a run queue; a virtual thread is handed to the
 * next carrier in round-robin order on every park, so cross-carrier migration
 * is deterministic. A virtual thread suspends only at a CPS boundary:
 * npl_vthread_park stores the raw CPS continuation (argv[argc-1]) in the
 * virtual-thread record and returns WITHOUT a tail request, so the trampoline
 * breaks and the carrier loop regains control. No C stack frame is retained
 * for a suspended thread; the continuation and its dynamic state are heap
 * objects reached from the virtual-thread record (marked by
 * npl_virtual_thread_mark_roots).
 *
 * The private CPS root (vthread_done) is a C closure bound to the record, so
 * a user call/cc continuation ends at the virtual thread's own boundary
 * instead of escaping into the carrier loop. The scheduler token is one-shot
 * and is cleared as soon as a carrier mounts it. On a cross-carrier mount the
 * saved parameter bindings are re-stamped for the new carrier's ownership.
 *
 * A virtual thread that must block submits work to a helper-worker pool and
 * parks (npl_vthread_await). The helper runs the synchronous operation on its
 * own pthread/C stack and re-enqueues the virtual thread with the result, so
 * no carrier is blocked and the suspended virtual thread retains no C frame.
 *
 * Work stealing (moving work between the per-carrier queues) and a
 * CPU-derived carrier count are later tuning; set_carriers() selects M.
 */
#if defined(__APPLE__)
/* Darwin hides sysconf's _SC_NPROCESSORS_ONLN under a strict _POSIX_C_SOURCE;
 * _DARWIN_C_SOURCE re-exposes the BSD/Darwin extensions. */
#define _DARWIN_C_SOURCE
#else
#define _POSIX_C_SOURCE 200809L
#endif

#include "npl.h"
#include "io-poller.h"
#include "thread.h"
#include "thread-sched.h"
#include "virtual-thread-internal.h"
#include <errno.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#ifdef _WIN32
#include <windows.h>
#else
#include <unistd.h>
#endif

#define CTX npl_ctx()

static NplVal boxed(void *header)
{
    return (NplVal)(uintptr_t)header | TAG_PTR;
}

static int tagged(NplVal value, uint32_t tag)
{
    return npl_is_ptr(value) && npl_header(value)->tag == tag;
}

/* ---- process-wide registry and per-carrier run queues ----
 *
 * Every virtual-thread object is registered in a malloc'd C array and marked
 * explicitly by npl_virtual_thread_mark_roots (called from the collector's
 * root pass, with all mutators parked). The run queues are C-side linked
 * lists into that same set, so they need no separate GC root.
 *
 * All critical sections are short and perform no NPL allocation or safepoint
 * polls, so a plain mutex cannot hold up a world stop. */
typedef struct {
    NplVirtualThread *head;
    NplVirtualThread *tail;
} VThreadQueue;

static NplVal *g_all;
static int g_all_count;
static int g_all_capacity;
static VThreadQueue *g_queues;
static int g_queues_count;      /* fixed once the first item is enqueued */
static int g_total_queued;      /* total runnable virtual threads across queues */
static int g_idle_carriers;     /* carriers currently sleeping in g_work_cond */
static unsigned int g_next_carrier; /* round-robin for newly started threads */
static pthread_mutex_t g_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t g_work_cond = PTHREAD_COND_INITIALIZER;
static pthread_cond_t g_join_cond = PTHREAD_COND_INITIALIZER;
static pthread_cond_t g_timer_cond = PTHREAD_COND_INITIALIZER;
static NplVirtualThread *g_timer_head;
static pthread_t g_timer_handle;
static int g_timer_started;
static int g_shutdown;
static int g_carrier_count = 0; /* 0 = derive from available CPUs */
static int g_carrier_count_explicit;
static int g_force_migrate;     /* 1 = deterministic round-robin migration */
static pthread_t *g_carrier_handles;
static pthread_once_t g_carrier_once = PTHREAD_ONCE_INIT;
static int g_defer_start;       /* harness-only: batch before starting carriers */

/* ---- helper-worker pool for synchronous blocking work ----
 *
 * Work items are virtual-thread records (their `work` field holds the thunk).
 * The records are already in g_all / marked, so the helper queue needs no
 * separate GC root. A helper is a normal attached mutator; it parks with
 * npl_gc_block_begin/end while idle. The pool grows up to a bounded cap
 * when all helpers are busy. */
#define NPL_VTHREAD_HELPERS 2
#define NPL_VTHREAD_DEFAULT_MAX_HELPERS 64
static int g_helper_max = NPL_VTHREAD_DEFAULT_MAX_HELPERS;
static NplVirtualThread *g_work_head;
static NplVirtualThread *g_work_tail;
static int g_helper_queued;     /* work items no helper has claimed yet */
static pthread_mutex_t g_helper_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t g_helper_cond = PTHREAD_COND_INITIALIZER;
static pthread_t *g_helper_handles;
static int g_helper_count;
static int g_helper_capacity;
static int g_helper_idle;       /* helpers waiting for work, under g_helper_lock */
static int g_helpers_started;
static int g_helper_shutdown;
static void helper_spawn(void);  /* defined with the helper loop, used by await */

/* Every virtual-thread record is a strong root while it can still be
 * scheduled; finish_vt() removes terminated ones under g_lock. */
void npl_virtual_thread_mark_roots(void)
{
    for (int i = 0; i < g_all_count; i++)
        npl_gc_mark_candidate_internal(g_all[i]);
}

static void registry_add(NplVal value)
{
    if (g_all_count == g_all_capacity) {
        int capacity = g_all_capacity ? g_all_capacity * 2 : 16;
        NplVal *grown = (NplVal *)realloc(
            g_all, (size_t)capacity * sizeof(NplVal));
        if (!grown) npl_runtime_oom_internal();
        g_all = grown;
        g_all_capacity = capacity;
    }
    g_all[g_all_count++] = value;
}

/* Called under g_lock. A terminated virtual thread no longer needs to be a
 * strong root: a live joiner still holds its value on its own stack, and the
 * currently running trampoline reaches it through the root closure. */
static void registry_remove(NplVirtualThread *vt)
{
    NplVal value = boxed(vt);
    for (int i = 0; i < g_all_count; i++) {
        if (g_all[i] == value) {
            g_all[i] = g_all[--g_all_count];
            return;
        }
    }
}

static int detect_cpu_carriers(void)
{
    int cpus = 2;
#ifdef _WIN32
    SYSTEM_INFO info;
    GetSystemInfo(&info);
    if (info.dwNumberOfProcessors > 0) cpus = (int)info.dwNumberOfProcessors;
#else
    long n = sysconf(_SC_NPROCESSORS_ONLN);
    if (n > 0) cpus = (int)n;
#endif
    if (cpus < 2) cpus = 2;
    /* Cap default carriers at 4 to avoid global queue-lock contention on
 * high-core hosts; NPL_VTHREAD_CARRIERS overrides up to 256. */
    if (cpus > 4) cpus = 4;
    return cpus;
}

/* Test/tuning override read once while the queues are created. An explicit
 * npl_virtual_thread_set_carriers call takes precedence. Called under
 * g_lock before the queue count is frozen. */
static void carrier_count_from_environment(void)
{
    const char *migrate = getenv("NPL_VTHREAD_FORCE_MIGRATE");
    if (migrate && migrate[0] == '1' && migrate[1] == '\0')
        g_force_migrate = 1;
    const char *max_h = getenv("NPL_VTHREAD_MAX_HELPERS");
    if (max_h && *max_h) {
        char *end = NULL;
        errno = 0;
        long cap = strtol(max_h, &end, 10);
        if (errno == 0 && end != max_h && *end == '\0' &&
            cap >= NPL_VTHREAD_HELPERS && cap <= 1024)
            g_helper_max = (int)cap;
    }
    if (g_carrier_count_explicit) return;
    const char *text = getenv("NPL_VTHREAD_CARRIERS");
    if (text && *text) {
        char *end = NULL;
        errno = 0;
        long count = strtol(text, &end, 10);
        if (errno == 0 && end != text && *end == '\0' &&
            count > 0 && count <= 256) {
            g_carrier_count = (int)count;
            return;
        }
    }
    if (g_carrier_count <= 0) g_carrier_count = detect_cpu_carriers();
}

/* Called under g_lock. The queue count is frozen at the first enqueue so a
 * late set_carriers() cannot invalidate indices already handed to carriers. */
static void ensure_queues(void)
{
    if (g_queues) return;
    carrier_count_from_environment();
    g_queues_count = g_carrier_count;
    g_queues = (VThreadQueue *)calloc(
        (size_t)g_queues_count, sizeof(VThreadQueue));
    if (!g_queues) npl_runtime_oom_internal();
}

static void enqueue_to(NplVirtualThread *vt, int index)
{
    VThreadQueue *queue = &g_queues[index];
    vt->queue_next = NULL;
    vt->carrier_index = index;
    if (queue->tail) queue->tail->queue_next = vt;
    else queue->head = vt;
    queue->tail = vt;
    g_total_queued++;
}

static NplVirtualThread *dequeue_from(int index)
{
    VThreadQueue *queue = &g_queues[index];
    NplVirtualThread *vt = queue->head;
    if (!vt) return NULL;
    queue->head = vt->queue_next;
    if (!queue->head) queue->tail = NULL;
    vt->queue_next = NULL;
    g_total_queued--;
    return vt;
}

static NplVirtualThread *try_steal(int self_index)
{
    for (int offset = 1; offset < g_queues_count; offset++) {
        int victim = (self_index + offset) % g_queues_count;
        if (g_queues[victim].head) {
            NplVirtualThread *vt = dequeue_from(victim);
            if (vt) {
                vt->carrier_index = self_index;
                return vt;
            }
        }
    }
    return NULL;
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

static NplVirtualThread *require_vthread(NplVal value, const char *who)
{
    if (!tagged(value, BOX_VIRTUAL_THREAD))
        npl_primitive_error(who, "not a virtual thread", value);
    return (NplVirtualThread *)npl_header(value);
}

/* ---- private CPS root and virtual-thread uncaught handler ----
 *
 * Both return npl_nil() without setting pending, so npl_trampoline breaks
 * and npl_apply returns to the carrier loop. Neither longjmps, so no C frame
 * is skipped and the carrier pthread stays alive. */

static int ts_less(struct timespec a, struct timespec b)
{
    return a.tv_sec < b.tv_sec ||
           (a.tv_sec == b.tv_sec && a.tv_nsec < b.tv_nsec);
}

static void timer_insert_locked(NplVirtualThread *vt)
{
    NplVirtualThread **link = &g_timer_head;
    while (*link && !ts_less(vt->sleep_deadline, (*link)->sleep_deadline))
        link = &(*link)->wait_next;
    vt->wait_next = *link;
    *link = vt;
    if (g_timer_head == vt)
        pthread_cond_signal(&g_timer_cond);
}

static void finish_vt(NplVirtualThread *vt, NplVal result, NplVal exception)
{
    pthread_mutex_lock(&g_lock);
    npl_vthread_set_field(vt, &vt->end_result, result);
    npl_vthread_set_field(vt, &vt->end_exception, exception);
    vt->state = NPL_VTHREAD_TERMINATED;
    vt->continuation = npl_nil();
    /* wake any virtual threads parked directly on join_waiters. */
    NplVirtualThread *waiter = vt->join_waiters;
    vt->join_waiters = NULL;
    int woke = 0;
    while (waiter) {
        NplVirtualThread *next = waiter->wait_next;
        waiter->wait_next = NULL;
        enqueue_to(waiter, waiter->carrier_index % g_queues_count);
        woke = 1;
        waiter = next;
    }
    if (woke && g_idle_carriers > 0)
        pthread_cond_broadcast(&g_work_cond);
    registry_remove(vt);
    pthread_cond_broadcast(&g_join_cond);
    pthread_mutex_unlock(&g_lock);
}

/* The saved-state/root module publishes a completed virtual thread without
 * owning the registry lock. */
void npl_vthread_finish_record(NplVirtualThread *vt, NplVal result,
                               NplVal exception)
{
    finish_vt(vt, result, exception);
}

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

/* Completion of a synchronous work thunk on a helper pthread. It stores the
 * result and returns the virtual thread to the NEXT carrier queue, so the
 * await resumes as a normal (possibly migrated) scheduler token. */
static NplVal helper_done(NplVal environment, int64_t argc, NplVal *argv)
{
    (void)argc;
    NplVirtualThread *vt = (NplVirtualThread *)npl_header(environment);
    npl_vthread_set_field(vt, &vt->resume_value, argv[0]);
    npl_vthread_set_field(vt, &vt->work, npl_nil());
    pthread_mutex_lock(&g_lock);
    enqueue_to(vt, (vt->carrier_index + 1) % g_queues_count);
    if (g_idle_carriers > 0) {
        if (g_force_migrate) pthread_cond_broadcast(&g_work_cond);
        else pthread_cond_signal(&g_work_cond);
    }
    pthread_mutex_unlock(&g_lock);
    return npl_nil();   /* ends the helper's trampoline */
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
    while (npl_is_ptr(continuation) &&
           npl_header(continuation)->tag == BOX_CONTINUATION_SEGMENT)
        continuation = ((NplContinuationSegment *)
                            npl_header(continuation))->closure;
    return continuation;
}

void npl_vthread_park(NplVal continuation)
{
    continuation = raw_continuation(continuation);
    NplVirtualThread *vt = (NplVirtualThread *)CTX->logical_thread;
    if (!vt || vt->state != NPL_VTHREAD_RUNNING)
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
    pthread_mutex_lock(&g_lock);
    vt->state = NPL_VTHREAD_SUSPENDED;
    vt->park_count++;
    if (vt->wait_join_target) {
        NplVirtualThread *target = vt->wait_join_target;
        vt->wait_join_target = NULL;
        if (target->state == NPL_VTHREAD_TERMINATED) {
            enqueue_to(vt, vt->carrier_index % g_queues_count);
            if (g_idle_carriers > 0) pthread_cond_signal(&g_work_cond);
        } else {
            vt->wait_next = target->join_waiters;
            target->join_waiters = vt;
        }
    } else if (vt->sleep_armed) {
        vt->sleep_armed = 0;
        timer_insert_locked(vt);
    } else if (vt->io_wait_armed && vt->io_wait_cancelled) {
        /* The descriptor was closed after this thread armed but before it
         * parked. Registering now would wait on a descriptor the OS may
         * already have handed to an unrelated socket, so resume as closed
         * instead. */
        vt->io_wait_armed = 0;
        vt->io_wait_cancelled = 0;
        npl_vthread_set_field(vt, &vt->resume_value,
                              npl_fixnum(NPL_IO_RES_CLOSED));
        enqueue_to(vt, vt->carrier_index % g_queues_count);
        if (g_idle_carriers > 0) pthread_cond_signal(&g_work_cond);
    } else if (vt->io_wait_armed) {
        intptr_t io_fd = vt->io_wait_fd;
        int io_ev = vt->io_wait_events;
        int io_to = vt->io_wait_timeout_ms;
        vt->io_wait_armed = 0;
        pthread_mutex_unlock(&g_lock);
        CTX->logical_thread = NULL;
        npl_io_poller_register_vthread(io_fd, io_ev, io_to, vt);
        return;
    } else if (g_force_migrate) {
        /* Deterministic migration test mode: hand off to the next carrier. */
        enqueue_to(vt, (vt->carrier_index + 1) % g_queues_count);
        if (g_idle_carriers > 0) pthread_cond_broadcast(&g_work_cond);
    } else {
        /* prefer local enqueue for cache locality; idle carriers steal. */
        enqueue_to(vt, vt->carrier_index % g_queues_count);
        if (g_idle_carriers > 0) pthread_cond_signal(&g_work_cond);
    }
    pthread_mutex_unlock(&g_lock);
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
    if (vt->state != NPL_VTHREAD_RUNNING)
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
    pthread_mutex_lock(&g_lock);
    vt->state = NPL_VTHREAD_SUSPENDED;
    vt->park_count++;
    pthread_mutex_unlock(&g_lock);
    pthread_mutex_lock(&g_helper_lock);
    helper_enqueue(vt);
    /* Grow when more items are queued than helpers can still claim. A
 * broadcast wakes all idle helpers but they are not decremented until
 * they reacquire this lock, so comparing against g_helper_idle alone
 * under-counts work queued in a burst. g_helper_queued counts items no
 * helper has dequeued yet. */
    if (g_helper_queued > g_helper_idle && g_helper_count < g_helper_max)
        helper_spawn();
    pthread_cond_signal(&g_helper_cond);
    pthread_mutex_unlock(&g_helper_lock);
    CTX->logical_thread = NULL;
    /* Deliberately no npl_tail_request: the carrier loop regains control. */
}

static void *carrier_entry(void *argument);
static void *helper_entry(void *argument);
static void *timer_entry(void *argument);

/* Called with g_helper_lock held. Grows the pool so a queued work item is
 * never left without a helper while every existing helper is blocked. */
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

static void start_carriers(void)
{
    pthread_mutex_lock(&g_lock);
    ensure_queues();
    int count = g_queues_count;
    pthread_mutex_unlock(&g_lock);
    g_carrier_handles = (pthread_t *)calloc(
        (size_t)count, sizeof(pthread_t));
    if (!g_carrier_handles) npl_runtime_oom_internal();
    for (int i = 0; i < count; i++) {
        if (pthread_create(&g_carrier_handles[i], NULL,
                           carrier_entry, (void *)(intptr_t)i) != 0) {
            fprintf(stderr, "virtual thread: cannot start carrier\n");
            exit(1);
        }
    }
    pthread_mutex_lock(&g_helper_lock);
    for (int i = 0; i < NPL_VTHREAD_HELPERS; i++)
        helper_spawn();
    pthread_mutex_unlock(&g_helper_lock);
    g_helpers_started = 1;
    if (pthread_create(&g_timer_handle, NULL, timer_entry, NULL) == 0)
        g_timer_started = 1;
}

NplVal npl_vthread_start(NplVal value)
{
    NplVirtualThread *vt = require_vthread(value, "virtual-thread-start!");
    int already = 0;
    /* Claim the NEW state under the lock: a concurrent second start must not
 * enqueue the same record twice (self-loop / double resume). */
    pthread_mutex_lock(&g_lock);
    ensure_queues();
    if (vt->state != NPL_VTHREAD_NEW) {
        already = 1;
    } else {
        registry_add(value);   /* rooted from the moment it can be scheduled */
        vt->state = NPL_VTHREAD_RUNNABLE;
        enqueue_to(vt, g_next_carrier % g_queues_count);
        g_next_carrier++;
        if (g_idle_carriers > 0) {
            if (g_force_migrate) pthread_cond_broadcast(&g_work_cond);
            else pthread_cond_signal(&g_work_cond);
        }
    }
    pthread_mutex_unlock(&g_lock);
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
    g_force_migrate = 1;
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
    npl_gc_block_begin();
    pthread_mutex_lock(&g_lock);
    while (vt->state != NPL_VTHREAD_TERMINATED)
        pthread_cond_wait(&g_join_cond, &g_lock);
    NplVal result = vt->end_result;
    NplVal exc = vt->end_exception;
    pthread_mutex_unlock(&g_lock);
    npl_gc_block_end();
    /* Mirror native thread-join!: re-raise the target's uncaught exception
 * instead of silently returning an unspecified end result. */
    if (!npl_is_false(exc)) npl_raise_record(exc);
    return result;
}

NplVal npl_vthread_try_join(NplVal value, NplVal sentinel)
{
    NplVirtualThread *vt = require_vthread(value, "virtual-thread-join!");
    npl_virtual_thread_run();
    pthread_mutex_lock(&g_lock);
    if (vt->state != NPL_VTHREAD_TERMINATED) {
        pthread_mutex_unlock(&g_lock);
        return sentinel;
    }
    NplVal result = vt->end_result;
    NplVal exc = vt->end_exception;
    pthread_mutex_unlock(&g_lock);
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

static void *timer_entry(void *argument)
{
    (void)argument;
    /* Pure C timer thread: no NPL allocations or stack roots; exclude from
 * STW GC while waiting on g_timer_cond. */
    (void)npl_thread_attach();
    npl_gc_exclude();
    pthread_mutex_lock(&g_lock);
    while (!g_shutdown) {
        if (!g_timer_head) {
            pthread_cond_wait(&g_timer_cond, &g_lock);
            continue;
        }
        struct timespec mono_now;
        clock_gettime(CLOCK_MONOTONIC, &mono_now);
        if (!ts_less(mono_now, g_timer_head->sleep_deadline)) {
            int woke = 0;
            while (g_timer_head && !ts_less(mono_now, g_timer_head->sleep_deadline)) {
                NplVirtualThread *vt = g_timer_head;
                g_timer_head = vt->wait_next;
                vt->wait_next = NULL;
                enqueue_to(vt, vt->carrier_index % g_queues_count);
                woke = 1;
            }
            if (woke && g_idle_carriers > 0)
                pthread_cond_broadcast(&g_work_cond);
            continue;
        }
        /* Convert remaining CLOCK_MONOTONIC interval to CLOCK_REALTIME for
 * portable pthread_cond_timedwait (Linux/macOS/Windows winpthreads). */
        int64_t rem_sec = (int64_t)g_timer_head->sleep_deadline.tv_sec -
                          (int64_t)mono_now.tv_sec;
        int64_t rem_nsec = (int64_t)g_timer_head->sleep_deadline.tv_nsec -
                           (int64_t)mono_now.tv_nsec;
        if (rem_nsec < 0) {
            rem_sec--;
            rem_nsec += 1000000000L;
        }
        struct timespec rt_now;
        clock_gettime(CLOCK_REALTIME, &rt_now);
        rt_now.tv_sec += (time_t)rem_sec;
        rt_now.tv_nsec += (long)rem_nsec;
        if (rt_now.tv_nsec >= 1000000000L) {
            rt_now.tv_sec++;
            rt_now.tv_nsec -= 1000000000L;
        }
        (void)pthread_cond_timedwait(&g_timer_cond, &g_lock, &rt_now);
    }
    pthread_mutex_unlock(&g_lock);
    npl_gc_include();
    npl_thread_detach();
    return NULL;
}

/* Cancel a virtual thread that armed an I/O wait on `fd` but has not parked
 * yet. npl_io_poller_cancel_fd only reaches waiters already linked into the
 * poller, so a close landing in the arm-to-park window would otherwise leave
 * the thread to register on a descriptor the OS may have reused. */
void npl_vthread_cancel_armed_io(intptr_t fd)
{
    pthread_mutex_lock(&g_lock);
    for (int i = 0; i < g_all_count; i++) {
        NplVirtualThread *vt = (NplVirtualThread *)npl_header(g_all[i]);
        if (vt->io_wait_armed && vt->io_wait_fd == (intptr_t)fd)
            vt->io_wait_cancelled = 1;
    }
    pthread_mutex_unlock(&g_lock);
}

void npl_vthread_io_resume(NplVirtualThread *vt, int result)
{
    pthread_mutex_lock(&g_lock);
    if (!g_shutdown && vt->state == NPL_VTHREAD_SUSPENDED) {
        vt->resume_value = npl_fixnum(result);
        vt->state = NPL_VTHREAD_RUNNABLE;
        enqueue_to(vt, vt->carrier_index % g_queues_count);
        if (g_idle_carriers > 0) pthread_cond_signal(&g_work_cond);
    }
    pthread_mutex_unlock(&g_lock);
}

void npl_virtual_thread_set_carriers(int count)
{
    /* Only effective before any thread has been enqueued and before carriers
 * start; otherwise queue indices already in flight would be invalid.
 * Serialize with the first npl_vthread_start / start_carriers path, which
 * reads these fields under g_lock. */
    pthread_mutex_lock(&g_lock);
    if (count > 0 && !g_queues && !g_carrier_handles) {
        g_carrier_count = count;
        g_carrier_count_explicit = 1;
    }
    pthread_mutex_unlock(&g_lock);
}

void npl_virtual_thread_shutdown(void)
{
    pthread_mutex_lock(&g_lock);
    g_shutdown = 1;
    pthread_cond_broadcast(&g_work_cond);
    pthread_cond_broadcast(&g_join_cond);
    pthread_cond_broadcast(&g_timer_cond);
    pthread_mutex_unlock(&g_lock);
    if (g_timer_started) {
        npl_gc_exclude();
        (void)pthread_join(g_timer_handle, NULL);
        npl_gc_include();
        g_timer_started = 0;
        g_timer_head = NULL;
    }
    pthread_mutex_lock(&g_helper_lock);
    g_helper_shutdown = 1;
    pthread_cond_broadcast(&g_helper_cond);
    pthread_mutex_unlock(&g_helper_lock);
    if (g_helpers_started) {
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
    if (g_carrier_handles) {
        /* pthread_join is an unwrapped C wait with no poll site. */
        npl_gc_exclude();
        for (int i = 0; i < g_queues_count; i++)
            (void)pthread_join(g_carrier_handles[i], NULL);
        npl_gc_include();
        free(g_carrier_handles);
        g_carrier_handles = NULL;
    }
    free(g_all);
    g_all = NULL;
    g_all_count = 0;
    g_all_capacity = 0;
    free(g_queues);
    g_queues = NULL;
    g_queues_count = 0;
}

/* ---- the helper-worker loop ---- */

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

        if (!tagged(vt->work, BOX_CLOSURE)) {
            fprintf(stderr,
                    "virtual thread: invalid await work thunk\n");
            exit(1);
        }
        /* A raise inside the blocking thunk must terminate the virtual thread
 * with an uncaught exception (and wake joiners), not exit the process.
 * The helper's fresh context has an empty handler chain otherwise. */
        NplVal handler = npl_make_closure(npl_vthread_uncaught, boxed(vt), 2);
        npl_gc_root(&handler);
        CTX->current_handler = npl_nil();
        CTX->initial_handler = npl_handler_push_initial(handler);
        npl_gc_unroot(&handler);
        NplVal done = npl_make_closure(helper_done, boxed(vt), 1);
        /* Root the completion closure for the whole trampoline run: it is
 * the work thunk's trailing continuation and must survive any GC
 * triggered by the concurrent collector. */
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

/* ---- the carrier loop ---- */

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

        /* Fast path: claim runnable work without setjmp + g_coord_lock. */
        pthread_mutex_lock(&g_lock);
        NplVirtualThread *vt = NULL;
        if (!g_shutdown) {
            vt = dequeue_from(index);
            if (!vt && !g_force_migrate) vt = try_steal(index);
        }
        int first = 0;
        int invalid = 0;
        if (vt || g_shutdown) {
            if (vt) {
                first = vt->state == NPL_VTHREAD_RUNNABLE &&
                        vt->resume_count == 0 && vt->park_count == 0;
                vt->state = NPL_VTHREAD_RUNNING;
                invalid = !first && npl_is_nil(vt->continuation);
                if (!invalid && !first &&
                    vt->carrier_context != (void *)npl_ctx())
                    vt->migration_count++;
            }
            pthread_mutex_unlock(&g_lock);
        } else {
            pthread_mutex_unlock(&g_lock);
            /* Slow path: no runnable work — publish GC snapshot and sleep. */
            npl_gc_block_begin();
            pthread_mutex_lock(&g_lock);
            g_idle_carriers++;
            while (!g_shutdown &&
                   (g_force_migrate ? !g_queues[index].head
                                    : g_total_queued == 0))
                pthread_cond_wait(&g_work_cond, &g_lock);
            g_idle_carriers--;
            if (!g_shutdown) {
                vt = dequeue_from(index);
                if (!vt && !g_force_migrate) vt = try_steal(index);
            }
            /* Claim the record under the lock: a joiner reads state under the
 * same lock, so the transition must be atomic with the dequeue. */
            if (vt) {
                first = vt->state == NPL_VTHREAD_RUNNABLE &&
                        vt->resume_count == 0 && vt->park_count == 0;
                vt->state = NPL_VTHREAD_RUNNING;
                invalid = !first && npl_is_nil(vt->continuation);
                if (!invalid && !first &&
                    vt->carrier_context != (void *)npl_ctx())
                    vt->migration_count++;
            }
            pthread_mutex_unlock(&g_lock);
            npl_gc_block_end();
        }
        if (!vt) break;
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
        uintptr_t saved_stack_bottom = npl_gc_stack_bottom_internal();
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
            npl_gc_restore_root_count_internal(saved_root_count);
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
