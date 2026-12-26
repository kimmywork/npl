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
#include "dap.h"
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

/* Every schedulable virtual thread, as a strong GC root (O(1) doubly-linked). */
static NplVirtualThread *g_all_head;

/* Armed I/O waiters indexed by fd so close-cancel is O(1) instead of O(N). */
#define NPL_ARMED_IO_BUCKETS 64
static NplVirtualThread *g_armed_buckets[NPL_ARMED_IO_BUCKETS];

static size_t armed_fd_bucket(intptr_t fd)
{
    uint64_t key = (uint64_t)fd;
    key ^= key >> 33;
    key *= 0xff51afd7ed558ccdULL;
    key ^= key >> 33;
    return (size_t)(key & (NPL_ARMED_IO_BUCKETS - 1));
}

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

/* ---- strong-root registry (O(1) intrusive doubly-linked list) ---- */

void npl_virtual_thread_mark_roots(void)
{
    for (NplVirtualThread *vt = g_all_head; vt; vt = vt->all_next)
        npl_gc_mark_candidate_internal((NplVal)(uintptr_t)vt | TAG_BOXED);
}

void npl_vthread_registry_add_locked(NplVal value)
{
    NplVirtualThread *vt = (NplVirtualThread *)npl_header(value);
    if (vt->in_registry) return;
    vt->all_prev = NULL;
    vt->all_next = g_all_head;
    if (g_all_head) g_all_head->all_prev = vt;
    g_all_head = vt;
    vt->in_registry = 1;
}

/* A terminated virtual thread no longer needs to be a strong root: O(1) unlink. */
void npl_vthread_registry_remove_locked(NplVirtualThread *vt)
{
    if (!vt->in_registry) return;
    if (vt->all_prev) vt->all_prev->all_next = vt->all_next;
    else g_all_head = vt->all_next;
    if (vt->all_next) vt->all_next->all_prev = vt->all_prev;
    vt->all_prev = NULL;
    vt->all_next = NULL;
    vt->in_registry = 0;
}

void npl_vthread_registry_arm_io_locked(NplVirtualThread *vt)
{
    if (vt->in_armed_table)
        npl_vthread_registry_unarm_io_locked(vt);
    size_t b = armed_fd_bucket(vt->io_wait_fd);
    vt->armed_prev = NULL;
    vt->armed_next = g_armed_buckets[b];
    if (g_armed_buckets[b]) g_armed_buckets[b]->armed_prev = vt;
    g_armed_buckets[b] = vt;
    vt->in_armed_table = 1;
}

void npl_vthread_registry_unarm_io_locked(NplVirtualThread *vt)
{
    if (!vt->in_armed_table) return;
    size_t b = armed_fd_bucket(vt->io_wait_fd);
    if (vt->armed_prev) vt->armed_prev->armed_next = vt->armed_next;
    else g_armed_buckets[b] = vt->armed_next;
    if (vt->armed_next) vt->armed_next->armed_prev = vt->armed_prev;
    vt->armed_prev = NULL;
    vt->armed_next = NULL;
    vt->in_armed_table = 0;
}

void npl_vthread_registry_cancel_armed_io_locked(intptr_t fd)
{
    size_t b = armed_fd_bucket(fd);
    for (NplVirtualThread *vt = g_armed_buckets[b]; vt; vt = vt->armed_next) {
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
    NPL_MODEL_TRACE_EVENT("sched_wakeup", (uint64_t)index, "push_local",
                          "running", "running");
    pthread_mutex_unlock(&queue->lock);
}

void npl_vthread_sched_push_local(int index, NplVirtualThread *vt)
{
    VThreadQueue *queue = &g_queues[index];
    pthread_mutex_lock(&queue->lock);
    link_tail(queue, vt);
    vt->carrier_index = index;
    NPL_MODEL_TRACE_EVENT("sched_wakeup", (uint64_t)index, "push_local",
                          "running", "running");
    pthread_mutex_unlock(&queue->lock);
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
    if (vt)
        NPL_MODEL_TRACE_EVENT("sched_wakeup", (uint64_t)index, "pop_local",
                              "running", "running");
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
        if (vt)
            NPL_MODEL_TRACE_EVENT("sched_wakeup", (uint64_t)self_index,
                                  "pop_local", "running", "running");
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
    if (vt)
        NPL_MODEL_TRACE_EVENT("sched_wakeup", (uint64_t)index, "pop_local",
                              "running", "running");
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
    /* Keep vt strongly rooted across the wait and npl_gc_block_end():
     * termination removes vt from the scheduler's strong-root registry, and
     * npl_gc_block_end() can collect before we read completion fields. */
    NplVal vt_root = (NplVal)(uintptr_t)vt | TAG_BOXED;
    npl_gc_root(&vt_root);
    npl_gc_block_begin();
    npl_vthread_sched_lock();
    while (npl_vthread_state(vt) != NPL_VTHREAD_TERMINATED)
        pthread_cond_wait(&g_join_cond, &g_lock);
    npl_vthread_sched_unlock();
    npl_gc_block_end();
    /* Read GC-managed fields only after leaving the GC-blocked region;
     * otherwise a concurrent minor GC can evacuate a young pair in
     * vt->end_result after scanning this thread's parked stack. */
    npl_vthread_sched_lock();
    *result = vt->end_result;
    *exception = vt->end_exception;
    npl_vthread_sched_unlock();
    npl_gc_unroot(&vt_root);
}

void npl_vthread_sched_join_broadcast_locked(void)
{
    pthread_cond_broadcast(&g_join_cond);
}

/* ---- shutdown ---- */

void npl_vthread_sched_begin_shutdown_locked(void)
{
    __atomic_store_n(&g_shutdown, 1, __ATOMIC_RELEASE);
    npl_vthread_sched_wake_all_locked();
    pthread_cond_broadcast(&g_join_cond);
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
    g_all_head = NULL;
    memset(g_armed_buckets, 0, sizeof(g_armed_buckets));
    g_inject_head = NULL;
    g_inject_tail = NULL;
    __atomic_store_n(&g_parked, 0, __ATOMIC_SEQ_CST);
    g_wake_cursor = 0;
}

size_t npl_vthread_snapshot_all(NplDapVtInfo *out, size_t max_count)
{
    if (!out || max_count == 0) return 0;
    size_t n = 0;
    pthread_mutex_lock(&g_lock);
    for (NplVirtualThread *vt = g_all_head; vt && n < max_count; vt = vt->all_next) {
        NplDapVtInfo *info = &out[n++];
        memset(info, 0, sizeof(*info));
        info->id = vt->id;
        info->state = vt->state;
        info->park_count = vt->park_count;
        info->resume_count = vt->resume_count;
        info->migration_count = vt->migration_count;
        info->carrier_index = vt->carrier_index;
        if (npl_is_boxed(vt->name) && npl_header(vt->name)->tag == BOX_STRING &&
            !(npl_header(vt->name)->flags & NPL_FLAG_OUT_OF_LINE)) {
            NplString *str = (NplString *)npl_header(vt->name);
            snprintf(info->name, sizeof(info->name), "%.*s",
                     (int)str->length, str->data);
        } else {
            snprintf(info->name, sizeof(info->name), "vthread-%llu",
                     (unsigned long long)vt->id);
        }
        if (npl_is_boxed(vt->continuation) &&
            npl_header(vt->continuation)->tag == BOX_CLOSURE) {
            NplClosure *c = (NplClosure *)npl_header(vt->continuation);
            info->cont_fn = (uintptr_t)c->function;
        }
        if (npl_is_boxed(vt->thunk) &&
            npl_header(vt->thunk)->tag == BOX_CLOSURE) {
            NplClosure *c = (NplClosure *)npl_header(vt->thunk);
            info->thunk_fn = (uintptr_t)c->function;
        }
    }
    pthread_mutex_unlock(&g_lock);
    return n;
}
