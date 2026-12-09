/*
 * virtual-thread-timer.h — the timer thread that wakes sleeping virtual
 * threads.
 *
 * One pure-C thread owns the ordered deadline list. It never allocates and
 * never holds an NplVal, so it is excluded from the collector while it waits.
 */
#ifndef NPL_VIRTUAL_THREAD_TIMER_H
#define NPL_VIRTUAL_THREAD_TIMER_H

#include "thread-sched.h"

/* Spawn the timer thread. Returns 0 when the platform refuses. */
int npl_vthread_timer_start(void);
/* Join the timer thread. The caller must already have requested scheduler
 * shutdown, which is what makes the thread's wait return. */
void npl_vthread_timer_shutdown(void);

#endif /* NPL_VIRTUAL_THREAD_TIMER_H */
