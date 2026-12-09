/*
 * virtual-thread-sched.c — run queues, injection queue, strong-root
 * registry, timer list and the lock that protects them.
 *
 * Split out of virtual-thread.c so the object lifecycle (make / park / await
 * / finish) and the carrier loop do not also own the scheduler's shared
 * state. See virtual-thread-sched.h for the locking contract.
 *
 * Two properties matter and are easy to break:
 *
 *   1. No lost wakeup. Work pushed into a carrier queue is only found by
 *      another carrier through stealing, so a parked carrier has to be
 *      woken. A pusher therefore pushes, then fences, then reads the parked
 *      count; a parker increments the parked count (a seq_cst RMW), then
 *      scans every queue under the real queue locks before waiting. If the
 *      scan saw the push, the parker never sleeps; if it did not, the
 *      pusher's read is ordered after the increment and it signals.
 *
 *   2. No world-stop stall. Every critical section here is a few pointer
 *      writes: no NPL allocation, no safepoint poll. A mutator blocked on
 *      any of these locks is released by a holder that never waits on the
 *      collector, so the collector's stop-the-world cannot deadlock on it.
 */
#if defined(__APPLE__)
/* Darwin hides sysconf's _SC_NPROCESSORS_ONLN under a strict _POSIX_C_SOURCE;
 * _DARWIN_C_SOURCE re-exposes the BSD/Darwin extensions. */
#define _DARWIN_C_SOURCE
#else
#define _POSIX_C_SOURCE 200809L
#endif

#include "diag.h"
#include "npl.h"
#include "thread.h"
#include "thread-sched.h"
#include "virtual-thread-sched.h"
#include "model-trace.h"
#include <errno.h>
#include <pthread.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#ifdef _WIN32
#include <windows.h>
#else
#include <unistd.h>
#endif

#define NPL_VTHREAD_MAX_CARRIERS 256

/* `head`/`tail` are guarded by this queue's own lock; `parked` is guarded by
 * the scheduler lock. */
typedef struct {
    NplVirtualThread *head;
    NplVirtualThread *tail;
    int parked;
    pthread_mutex_t lock;
    pthread_cond_t cond;
} VThreadQueue;

static pthread_mutex_t g_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t g_join_cond = PTHREAD_COND_INITIALIZER;
static pthread_cond_t g_timer_cond = PTHREAD_COND_INITIALIZER;

static VThreadQueue *g_queues;
static int g_queue_count;         /* frozen at the first ensure */
static int g_carrier_count;       /* 0 = derive from the CPU count */
static int g_carrier_count_explicit;
static int g_force_migrate;

/* Work submitted from outside a carrier. FIFO, so an external resume is
 * never starved behind a carrier's own backlog. */
static NplVirtualThread *g_inject_head;
static NplVirtualThread *g_inject_tail;

/* Carriers parked on their own condvar. Written under g_lock with a seq_cst
 * RMW and read lock-free by pushers; see property 1 above. */
static int g_parked;
static int g_wake_cursor;

static int g_shutdown;
static NplVirtualThread *g_timer_head;

/* Every schedulable virtual thread, as a strong GC root. */
static NplVal *g_all;
static int g_all_count;
static int g_all_capacity;

void npl_vthread_sched_lock(void) { pthread_mutex_lock(&g_lock); }
void npl_vthread_sched_unlock(void) { pthread_mutex_unlock(&g_lock); }

int npl_vthread_sched_shutting_down(void)
{
    return __atomic_load_n(&g_shutdown, __ATOMIC_ACQUIRE);
}

int npl_vthread_sched_force_migrate(void)
{
    return __atomic_load_n(&g_force_migrate, __ATOMIC_ACQUIRE);
}

void npl_vthread_sched_force_migrate_set(int enabled)
{
    __atomic_store_n(&g_force_migrate, enabled ? 1 : 0, __ATOMIC_RELEASE);
}

int npl_vthread_diag_parked(void)
{
    return __atomic_load_n(&g_parked, __ATOMIC_RELAXED);
}

int npl_vthread_sched_queue_count(void)
{
    return __atomic_load_n(&g_queue_count, __ATOMIC_ACQUIRE);
}

void npl_vthread_sched_set_carriers_locked(int count)
{
    /* Only effective before the freeze: queue indices already handed to a
     * carrier or to a parked virtual thread would otherwise be invalid. */
    if (count > 0 && !g_queues && count <= NPL_VTHREAD_MAX_CARRIERS) {
        g_carrier_count = count;
        g_carrier_count_explicit = 1;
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
    /* Cap the default at 4: beyond that the extra carriers mostly contend
     * for the scheduler lock on injection and stealing. */
    if (cpus > 4) cpus = 4;
    return cpus;
}

/* Read once, under g_lock, before the carrier count is frozen. */
static void configure_from_environment(void)
{
    const char *migrate = getenv("NPL_VTHREAD_FORCE_MIGRATE");
    if (migrate && migrate[0] == '1' && migrate[1] == '\0')
        npl_vthread_sched_force_migrate_set(1);
    if (g_carrier_count_explicit) return;
    const char *text = getenv("NPL_VTHREAD_CARRIERS");
    if (text && *text) {
        char *end = NULL;
        errno = 0;
        long count = strtol(text, &end, 10);
        if (errno == 0 && end != text && *end == '\0' &&
            count > 0 && count <= NPL_VTHREAD_MAX_CARRIERS) {
            g_carrier_count = (int)count;
            return;
        }
    }
    if (g_carrier_count <= 0) g_carrier_count = detect_cpu_carriers();
}

int npl_vthread_sched_ensure_locked(void)
{
    if (g_queues) return g_queue_count;
    configure_from_environment();
    g_queue_count = g_carrier_count > 0 ? g_carrier_count : detect_cpu_carriers();
    g_queues = (VThreadQueue *)calloc((size_t)g_queue_count,
                                      sizeof(VThreadQueue));
    if (!g_queues) npl_runtime_oom_internal();
    for (int i = 0; i < g_queue_count; i++) {
        pthread_mutex_init(&g_queues[i].lock, NULL);
        pthread_cond_init(&g_queues[i].cond, NULL);
    }
    __atomic_store_n(&g_queue_count, g_queue_count, __ATOMIC_RELEASE);
    return g_queue_count;
}

/* ---- strong-root registry ---- */

void npl_virtual_thread_mark_roots(void)
{
    for (int i = 0; i < g_all_count; i++)
        npl_gc_mark_candidate_internal(g_all[i]);
}

void npl_vthread_registry_add_locked(NplVal value)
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

/* A terminated virtual thread no longer needs to be a strong root: a live
 * joiner still holds its value, and the running trampoline reaches it
 * through the root closure. */
void npl_vthread_registry_remove_locked(NplVirtualThread *vt)
{
    NplVal value = (NplVal)(uintptr_t)vt | TAG_PTR;
    for (int i = 0; i < g_all_count; i++) {
        if (g_all[i] == value) {
            g_all[i] = g_all[--g_all_count];
            return;
        }
    }
}

void npl_vthread_registry_cancel_armed_io_locked(intptr_t fd)
{
    for (int i = 0; i < g_all_count; i++) {
        NplVirtualThread *vt = (NplVirtualThread *)npl_header(g_all[i]);
        if (vt->io_wait_armed && vt->io_wait_fd == fd)
            vt->io_wait_cancelled = 1;
    }
}

/* ---- run queues ---- */

/* Both require the queue's own lock. */
static void link_tail(VThreadQueue *queue, NplVirtualThread *vt)
{
    vt->queue_next = NULL;
    if (queue->tail) queue->tail->queue_next = vt;
    else queue->head = vt;
    queue->tail = vt;
}

static NplVirtualThread *unlink_head(VThreadQueue *queue)
{
    NplVirtualThread *vt = queue->head;
    if (!vt) return NULL;
    queue->head = vt->queue_next;
    if (!queue->head) queue->tail = NULL;
    vt->queue_next = NULL;
    return vt;
}

static void inject_push(NplVirtualThread *vt)
{
    vt->queue_next = NULL;
    if (g_inject_tail) g_inject_tail->queue_next = vt;
    else g_inject_head = vt;
    g_inject_tail = vt;
}

static NplVirtualThread *inject_pop(void)
{
    NplVirtualThread *vt = g_inject_head;
    if (!vt) return NULL;
    g_inject_head = vt->queue_next;
    if (!g_inject_head) g_inject_tail = NULL;
    vt->queue_next = NULL;
    return vt;
}

void npl_vthread_sched_wake_carrier_locked(int index)
{
    if (index < 0 || index >= g_queue_count) return;
    if (g_queues[index].parked)
        pthread_cond_signal(&g_queues[index].cond);
}

void npl_vthread_sched_wake_one_locked(void)
{
    for (int i = 0; i < g_queue_count; i++) {
        int index = (g_wake_cursor + i) % g_queue_count;
        if (g_queues[index].parked) {
            pthread_cond_signal(&g_queues[index].cond);
            g_wake_cursor = index + 1;
            return;
        }
    }
}

void npl_vthread_sched_wake_all_locked(void)
{
    for (int i = 0; i < g_queue_count; i++)
        if (g_queues[i].parked)
            pthread_cond_broadcast(&g_queues[i].cond);
}

void npl_vthread_sched_push_locked(int index, NplVirtualThread *vt)
{
    VThreadQueue *queue = &g_queues[index];
    pthread_mutex_lock(&queue->lock);
    link_tail(queue, vt);
    vt->carrier_index = index;
    pthread_mutex_unlock(&queue->lock);
    NPL_MODEL_TRACE_EVENT("sched_wakeup", (uint64_t)index, "push_local",
                          "running", "running");
}

void npl_vthread_sched_push_local(int index, NplVirtualThread *vt)
{
    VThreadQueue *queue = &g_queues[index];
    pthread_mutex_lock(&queue->lock);
    link_tail(queue, vt);
    vt->carrier_index = index;
    pthread_mutex_unlock(&queue->lock);
    NPL_MODEL_TRACE_EVENT("sched_wakeup", (uint64_t)index, "push_local",
                          "running", "running");
    /* Only a parked carrier can miss this work, and it finds it by
     * stealing (or, in force-migrate mode, because it owns this queue).
     * The fence pairs with the parker's seq_cst increment: either the
     * parker's scan sees this push, or this read sees the parker. */
    __atomic_thread_fence(__ATOMIC_SEQ_CST);
    if (__atomic_load_n(&g_parked, __ATOMIC_SEQ_CST) <= 0) return;
    npl_vthread_sched_lock();
    if (npl_vthread_sched_force_migrate())
        npl_vthread_sched_wake_carrier_locked(index);
    else
        npl_vthread_sched_wake_one_locked();
    npl_vthread_sched_unlock();
}

NplVirtualThread *npl_vthread_sched_pop_local(int index)
{
    VThreadQueue *queue = &g_queues[index];
    pthread_mutex_lock(&queue->lock);
    NplVirtualThread *vt = unlink_head(queue);
    pthread_mutex_unlock(&queue->lock);
    return vt;
}

/* Bounded: one pass over the other carriers, oldest queue first. A victim
 * that empties between the check and the pop is simply skipped. */
static NplVirtualThread *steal_locked(int self_index)
{
    for (int offset = 1; offset < g_queue_count; offset++) {
        int victim = (self_index + offset) % g_queue_count;
        VThreadQueue *queue = &g_queues[victim];
        pthread_mutex_lock(&queue->lock);
        NplVirtualThread *vt = unlink_head(queue);
        pthread_mutex_unlock(&queue->lock);
        if (vt) {
            vt->carrier_index = self_index;
            return vt;
        }
    }
    return NULL;
}

NplVirtualThread *npl_vthread_sched_claim_locked(int index)
{
    NplVirtualThread *vt;
    /* The injection queue is empty in force-migrate mode: external work is
     * routed to a specific carrier there, so round-robin stays
     * deterministic. */
    if (!npl_vthread_sched_force_migrate()) {
        vt = inject_pop();
        if (vt) {
            vt->carrier_index = index;
            return vt;
        }
    }
    VThreadQueue *queue = &g_queues[index];
    pthread_mutex_lock(&queue->lock);
    vt = unlink_head(queue);
    pthread_mutex_unlock(&queue->lock);
    if (vt) return vt;
    if (npl_vthread_sched_force_migrate()) return NULL;
    return steal_locked(index);
}

void npl_vthread_sched_submit_locked(NplVirtualThread *vt, int target)
{
    if (npl_vthread_sched_force_migrate()) {
        npl_vthread_sched_push_locked(target, vt);
        npl_vthread_sched_wake_carrier_locked(target);
        return;
    }
    inject_push(vt);
    npl_vthread_sched_wake_one_locked();
}

/* ---- blocking waits ---- */

NplVirtualThread *npl_vthread_sched_park_for_work(int index)
{
    /* Parked before the lock: a mutator that held the scheduler lock while
     * GC-parked would stall every thread waiting for it, and the collector
     * waits for those threads. */
    npl_gc_block_begin();
    npl_vthread_sched_lock();
    g_queues[index].parked = 1;
    __atomic_fetch_add(&g_parked, 1, __ATOMIC_SEQ_CST);
    NPL_MODEL_TRACE_EVENT("sched_wakeup", (uint64_t)index, "announce_park",
                          "running", "announced_park");
    NplVirtualThread *vt = NULL;
    int did_sleep = 0;
    while (!npl_vthread_sched_shutting_down()) {
        vt = npl_vthread_sched_claim_locked(index);
        if (vt) break;
        if (!did_sleep) {
            did_sleep = 1;
            NPL_MODEL_TRACE_EVENT("sched_wakeup", (uint64_t)index, "commit_park",
                                  "announced_park", "parked");
        }
        pthread_cond_wait(&g_queues[index].cond, &g_lock);
    }
    if (did_sleep) {
        NPL_MODEL_TRACE_EVENT("sched_wakeup", (uint64_t)index, "wake_carrier",
                              "parked", "running");
    } else {
        NPL_MODEL_TRACE_EVENT("sched_wakeup", (uint64_t)index, "recheck_abort",
                              "announced_park", "running");
    }
    g_queues[index].parked = 0;
    __atomic_fetch_sub(&g_parked, 1, __ATOMIC_SEQ_CST);
    npl_vthread_sched_unlock();
    npl_gc_block_end();
    return vt;
}

void npl_vthread_sched_join_blocking(NplVirtualThread *vt, NplVal *result,
                                     NplVal *exception)
{
    npl_gc_block_begin();
    npl_vthread_sched_lock();
    while (npl_vthread_state(vt) != NPL_VTHREAD_TERMINATED)
        pthread_cond_wait(&g_join_cond, &g_lock);
    *result = vt->end_result;
    *exception = vt->end_exception;
    npl_vthread_sched_unlock();
    npl_gc_block_end();
}

void npl_vthread_sched_join_broadcast_locked(void)
{
    pthread_cond_broadcast(&g_join_cond);
}

/* ---- sleep timers ---- */

static int ts_less(struct timespec a, struct timespec b)
{
    return a.tv_sec < b.tv_sec ||
           (a.tv_sec == b.tv_sec && a.tv_nsec < b.tv_nsec);
}

/* Keep the list ordered by deadline so the timer thread only ever looks at
 * the head. */
void npl_vthread_sched_timer_insert_locked(NplVirtualThread *vt)
{
    NplVirtualThread **link = &g_timer_head;
    while (*link && !ts_less(vt->sleep_deadline, (*link)->sleep_deadline))
        link = &(*link)->wait_next;
    vt->wait_next = *link;
    *link = vt;
    if (g_timer_head == vt)
        pthread_cond_signal(&g_timer_cond);
}

/* pthread_cond_timedwait is portable only on CLOCK_REALTIME, so convert the
 * remaining CLOCK_MONOTONIC interval (the deadline is monotonic) into an
 * absolute realtime deadline. */
static struct timespec realtime_deadline(struct timespec deadline,
                                         struct timespec mono_now)
{
    int64_t rem_sec = (int64_t)deadline.tv_sec - (int64_t)mono_now.tv_sec;
    int64_t rem_nsec = (int64_t)deadline.tv_nsec - (int64_t)mono_now.tv_nsec;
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
    return rt_now;
}

void npl_vthread_sched_timer_wait_next(void)
{
    /* The timer thread holds no NplVal and never polls, so exclude it from
     * STW GC for the whole loop rather than parking it per wait. */
    npl_gc_exclude();
    npl_vthread_sched_lock();
    while (!npl_vthread_sched_shutting_down()) {
        NplVirtualThread *head = g_timer_head;
        if (!head) {
            pthread_cond_wait(&g_timer_cond, &g_lock);
            continue;
        }
        struct timespec mono_now;
        clock_gettime(CLOCK_MONOTONIC, &mono_now);
        if (!ts_less(mono_now, head->sleep_deadline)) {
            int count = npl_vthread_sched_ensure_locked();
            do {
                NplVirtualThread *vt = g_timer_head;
                g_timer_head = vt->wait_next;
                vt->wait_next = NULL;
                npl_vthread_sched_submit_locked(vt, vt->carrier_index % count);
                head = g_timer_head;
            } while (head && !ts_less(mono_now, head->sleep_deadline));
            continue;
        }
        struct timespec deadline = realtime_deadline(head->sleep_deadline,
                                                     mono_now);
        pthread_cond_timedwait(&g_timer_cond, &g_lock, &deadline);
    }
    npl_vthread_sched_unlock();
    npl_gc_include();
}

/* ---- shutdown ---- */

void npl_vthread_sched_begin_shutdown_locked(void)
{
    __atomic_store_n(&g_shutdown, 1, __ATOMIC_RELEASE);
    npl_vthread_sched_wake_all_locked();
    pthread_cond_broadcast(&g_join_cond);
    pthread_cond_broadcast(&g_timer_cond);
}

void npl_vthread_sched_release(void)
{
    if (g_queues) {
        for (int i = 0; i < g_queue_count; i++) {
            pthread_cond_destroy(&g_queues[i].cond);
            pthread_mutex_destroy(&g_queues[i].lock);
        }
        free(g_queues);
        g_queues = NULL;
        __atomic_store_n(&g_queue_count, 0, __ATOMIC_RELEASE);
    }
    free(g_all);
    g_all = NULL;
    g_all_count = 0;
    g_all_capacity = 0;
    g_inject_head = NULL;
    g_inject_tail = NULL;
    g_timer_head = NULL;
    __atomic_store_n(&g_parked, 0, __ATOMIC_SEQ_CST);
    g_wake_cursor = 0;
}
