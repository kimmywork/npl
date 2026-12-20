/*
 * shared-lock.c — one recursive lock for process-wide mutable native objects
 * (ports, FFI blocks, directory handles, the symbol intern table).
 *
 * A plain pthread_mutex_lock here would deadlock a world stop: a mutator
 * blocked on this lock is not at a poll site, so the collector would wait for
 * it forever. Callers instead loop on pthread_mutex_trylock with a safepoint
 * poll, so every waiter parks when a collection is requested.
 *
 * npl_primitive_error can longjmp out of a locked region; every longjmp
 * landing calls npl_shared_release_all, which drops the calling thread's
 * whole lock depth before the handler runs.
 */
#define _POSIX_C_SOURCE 200809L

#include "npl.h"
#include "thread.h"
#include <pthread.h>
#include <sched.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#ifdef _WIN32
#include <windows.h>
#endif

#define NPL_PORT_LOCK_STRIPES 64

static pthread_mutex_t g_shared_lock;
static pthread_mutex_t g_symbol_lock;
static pthread_mutex_t g_ffi_lock;
static pthread_mutex_t g_port_locks[NPL_PORT_LOCK_STRIPES];
static pthread_once_t g_shared_once = PTHREAD_ONCE_INIT;
/* Acceptance hook: counts entries into the bounded retry path, so a test
 * can prove the waiter reached the GC-blocked loop before cancelling it. */
static uint64_t g_shared_lock_retries;

uint64_t npl_shared_lock_retries(void)
{
    return __atomic_load_n(&g_shared_lock_retries, __ATOMIC_RELAXED);
}

static void init_shared_lock(void)
{
    pthread_mutexattr_t attr;
    pthread_mutexattr_init(&attr);
    pthread_mutexattr_settype(&attr, PTHREAD_MUTEX_RECURSIVE);
    pthread_mutex_init(&g_shared_lock, &attr);
    pthread_mutex_init(&g_symbol_lock, &attr);
    pthread_mutex_init(&g_ffi_lock, &attr);
    for (int i = 0; i < NPL_PORT_LOCK_STRIPES; i++)
        pthread_mutex_init(&g_port_locks[i], &attr);
    pthread_mutexattr_destroy(&attr);
}

/* Exponential backoff bounded at 1 ms: low tail latency under short
 * contention while still waking promptly so cancellation is observed even
 * when another thread holds the lock across a blocking read. */
static void shared_lock_pause(int attempt)
{
#ifdef _WIN32
    if (attempt < 3) {
        SwitchToThread();
    } else {
        Sleep(1);
    }
#else
    static const long backoff_ns[4] = {
        10000L,   /* 10 us */
        50000L,   /* 50 us */
        200000L,  /* 200 us */
        1000000L, /* 1 ms */
    };
    int idx = attempt < 0 ? 0 : (attempt > 3 ? 3 : attempt);
    struct timespec pause = { 0, backoff_ns[idx] };
    (void)nanosleep(&pause, NULL);
#endif
}

static void record_held_lock(NplThreadContext *context, pthread_mutex_t *mutex)
{
    if (!context->held_locks) {
        context->held_locks = context->held_locks_inline;
        context->held_locks_capacity = 32;
    }
    if (context->shared_depth >= context->held_locks_capacity) {
        int next_cap = context->held_locks_capacity * 2;
        if (next_cap <= context->held_locks_capacity)
            npl_runtime_oom_internal();
        void **grown;
        if (context->held_locks == context->held_locks_inline) {
            grown = (void **)malloc((size_t)next_cap * sizeof(void *));
            if (!grown) npl_runtime_oom_internal();
            memcpy(grown, context->held_locks_inline,
                   (size_t)context->shared_depth * sizeof(void *));
        } else {
            grown = (void **)realloc(context->held_locks,
                                     (size_t)next_cap * sizeof(void *));
            if (!grown) npl_runtime_oom_internal();
        }
        context->held_locks = grown;
        context->held_locks_capacity = next_cap;
    }
    context->held_locks[context->shared_depth++] = (void *)mutex;
}

static void acquire_mutex(pthread_mutex_t *mutex)
{
    pthread_once(&g_shared_once, init_shared_lock);
    NplThreadContext *context = npl_ctx();
    for (int spins = 0; spins < 16; spins++) {
        if (pthread_mutex_trylock(mutex) == 0) {
            record_held_lock(context, mutex);
            return;
        }
        npl_safepoint_poll();
        sched_yield();
    }
    /* Publish ONE blocking snapshot for STW GC, then keep every wait
 * bounded: retry the lock between short sleeps instead of sleeping in
 * pthread_mutex_lock until the holder finishes. A cancelled waiter can
 * therefore be terminated while another thread still holds the lock.
 * npl_safepoint_poll skips the GC park for a blocked thread and the
 * cooperative-termination landing in thread-entry.c calls
 * npl_gc_block_end() if a poll longjmps out of here. */
    npl_gc_block_begin();
    int attempt = 0;
    for (;;) {
        __atomic_fetch_add(&g_shared_lock_retries, 1, __ATOMIC_RELAXED);
        if (pthread_mutex_trylock(mutex) == 0) {
            record_held_lock(context, mutex);
            break;
        }
        npl_safepoint_poll();
        shared_lock_pause(attempt);
        if (attempt < 3) attempt++;
    }
    npl_gc_block_end();
}

static pthread_mutex_t *port_stripe_mutex(NplVal port)
{
    uintptr_t h = (uintptr_t)port & ~(uintptr_t)7;
    h ^= h >> 13;
    return &g_port_locks[(h >> 5) & (NPL_PORT_LOCK_STRIPES - 1)];
}

void npl_shared_lock(void) { acquire_mutex(&g_shared_lock); }
void npl_symbol_lock(void) { acquire_mutex(&g_symbol_lock); }
void npl_ffi_lock(void)    { acquire_mutex(&g_ffi_lock); }
void npl_port_lock(NplVal port) { acquire_mutex(port_stripe_mutex(port)); }

void npl_shared_unlock(void)
{
    NplThreadContext *context = npl_ctx();
    if (context->shared_depth > 0) {
        context->shared_depth--;
        pthread_mutex_t *mutex =
            (pthread_mutex_t *)context->held_locks[context->shared_depth];
        pthread_mutex_unlock(mutex);
    }
}

void npl_symbol_unlock(void) { npl_shared_unlock(); }
void npl_ffi_unlock(void)    { npl_shared_unlock(); }
void npl_port_unlock(NplVal port) { (void)port; npl_shared_unlock(); }

/* Pop and unlock all consecutive acquisitions of port's stripe lock at the
 * top of this thread's LIFO lock stack, returning how many were released.
 * Used before invoking blocking/re-entrant Scheme custom-port callbacks so
 * another thread touching a port on the same stripe cannot deadlock. */
int npl_port_unlock_all(NplVal port)
{
    NplThreadContext *context = npl_ctx();
    pthread_mutex_t *target = port_stripe_mutex(port);
    int released = 0;
    int write_idx = 0;
    for (int i = 0; i < context->shared_depth; i++) {
        if (context->held_locks[i] == (void *)target) {
            pthread_mutex_unlock(target);
            released++;
        } else {
            context->held_locks[write_idx++] = context->held_locks[i];
        }
    }
    context->shared_depth = write_idx;
    return released;
}

int npl_shared_depth(void)
{
    return npl_ctx()->shared_depth;
}

/* Release only acquisitions made since `depth` was captured, so a caught
 * error does not drop a shared lock held by a surviving outer caller. */
void npl_shared_release_to(int depth)
{
    NplThreadContext *context = npl_ctx();
    while (context->shared_depth > depth) {
        npl_shared_unlock();
    }
}

void npl_shared_release_all(void)
{
    NplThreadContext *context = npl_ctx();
    /* Every longjmp landing calls this; release C scratch buffers whose
 * owning frames were skipped by the unwind. */
    npl_cleanup_release_all();
    npl_shared_release_to(0);
    (void)context;
}
