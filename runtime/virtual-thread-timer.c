/*
 * virtual-thread-timer.c — the timer thread for virtual-thread-sleep!.
 *
 * The deadline list and the wait loop live in virtual-thread-sched.c, next
 * to the queues and the parked-carrier bookkeeping they have to be ordered
 * against. This file owns only the thread's lifetime.
 */
#define _POSIX_C_SOURCE 200809L

#include "npl.h"
#include "thread.h"
#include "thread-sched.h"
#include "virtual-thread-sched.h"
#include "virtual-thread-timer.h"
#include <pthread.h>

static pthread_t g_timer_handle;
static int g_timer_started;

static void *timer_entry(void *argument)
{
    (void)argument;
    /* Pure C timer thread: no NPL allocations, no stack roots. The wait loop
     * excludes it from STW GC. */
    (void)npl_thread_attach();
    npl_vthread_sched_timer_wait_next();
    npl_thread_detach();
    return NULL;
}

int npl_vthread_timer_start(void)
{
    if (pthread_create(&g_timer_handle, NULL, timer_entry, NULL) != 0)
        return 0;
    g_timer_started = 1;
    return 1;
}

void npl_vthread_timer_shutdown(void)
{
    if (!g_timer_started) return;
    npl_gc_exclude();
    (void)pthread_join(g_timer_handle, NULL);
    npl_gc_include();
    g_timer_started = 0;
}
