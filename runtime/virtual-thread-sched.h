/*
 * virtual-thread-sched.h — virtual-thread scheduler state.
 *
 * Owns what a carrier needs to find work and what the collector needs to
 * keep suspended virtual threads alive:
 *
 *   - the scheduler lock, which protects the strong-root registry, the
 *     injection queue, the timer list, the join condvar, the shutdown flag
 *     and each carrier's `parked` flag;
 *   - one run queue per carrier, each with its OWN lock, so the hot path
 *     (a carrier dequeuing its own work, or re-enqueueing the virtual thread
 *     it just ran) never touches the scheduler lock;
 *   - the injection queue, where work submitted from outside a carrier
 *     (a helper pthread finishing blocking work, the io-poller, the timer
 *     thread, virtual-thread-start!) waits for whichever carrier is free.
 *
 * Lock order: scheduler lock -> carrier queue lock. Nothing takes the
 * scheduler lock while holding a queue lock. Queue critical sections are a
 * few pointer writes with no NPL allocation and no safepoint poll, so a
 * mutator blocked on one cannot hold up a world stop.
 *
 * Not part of the runtime public ABI.
 */
#ifndef NPL_VIRTUAL_THREAD_SCHED_H
#define NPL_VIRTUAL_THREAD_SCHED_H

#include "thread-sched.h"
#include <time.h>

/* SRFI 18 virtual-thread states are read by joiners under the scheduler
 * lock while a carrier writes them under its own queue lock, so every
 * access goes through these. */
static inline int npl_vthread_state(const NplVirtualThread *vt)
{
    return __atomic_load_n(&vt->state, __ATOMIC_ACQUIRE);
}

static inline void npl_vthread_set_state(NplVirtualThread *vt, int state)
{
    __atomic_store_n(&vt->state, state, __ATOMIC_RELEASE);
}

void npl_vthread_sched_lock(void);
void npl_vthread_sched_unlock(void);

/* Create the queues on first use and freeze the carrier count; returns it.
 * Must be called with the scheduler lock held. */
int npl_vthread_sched_ensure_locked(void);
/* The frozen carrier count, or 0 before the first ensure. Safe to read
 * without the lock once a carrier exists: the count never changes after
 * the freeze. */
int npl_vthread_sched_queue_count(void);
/* Only effective before the freeze; ignored afterwards. */
void npl_vthread_sched_set_carriers_locked(int count);
/* 1 when every park hands the virtual thread to the next carrier and no
 * carrier steals (the deterministic acceptance-harness mode). */
int npl_vthread_sched_force_migrate(void);
void npl_vthread_sched_force_migrate_set(int enabled);

/* ---- strong-root registry ---- */
void npl_vthread_registry_add_locked(NplVal value);
void npl_vthread_registry_remove_locked(NplVirtualThread *vt);
/* Flag every registered virtual thread whose armed I/O wait names fd. */
void npl_vthread_registry_cancel_armed_io_locked(intptr_t fd);

/* ---- run queues ---- */
/* Re-enqueue into a carrier queue without the scheduler lock. This is the
 * park fast path: it wakes a parked carrier only when one exists, and the
 * scheduler lock is taken only for that wake. */
void npl_vthread_sched_push_local(int index, NplVirtualThread *vt);
/* Dequeue from a carrier's own queue without the scheduler lock. */
NplVirtualThread *npl_vthread_sched_pop_local(int index);
void npl_vthread_sched_push_locked(int index, NplVirtualThread *vt);
/* Take one runnable virtual thread for carrier `index`: the injection queue
 * first, then its own queue, then (unless migration is forced) a bounded
 * steal from the other carriers. Returns NULL when there is no work. */
NplVirtualThread *npl_vthread_sched_claim_locked(int index);
/* Submit work from outside a carrier. In force-migrate mode it goes to
 * `target`'s queue and wakes that carrier; otherwise it goes to the
 * injection queue and wakes one parked carrier. */
void npl_vthread_sched_submit_locked(NplVirtualThread *vt, int target);

void npl_vthread_sched_wake_carrier_locked(int index);
void npl_vthread_sched_wake_one_locked(void);
void npl_vthread_sched_wake_all_locked(void);

/* ---- blocking waits ----
 * Each of these owns its whole wait: the calling thread is GC-parked (or
 * excluded) for the duration and never holds the scheduler lock while
 * parked, because a mutator that holds it while parked would stall every
 * other thread that needs it and deadlock a world stop. Callers must not
 * hold the scheduler lock. */

/* A carrier's slow path: block until this carrier has work -- its own queue
 * again, the injection queue, or a steal -- or until shutdown is requested.
 * Returns NULL on shutdown. */
NplVirtualThread *npl_vthread_sched_park_for_work(int index);
/* Block until vt has terminated, then publish its end result and exception. */
void npl_vthread_sched_join_blocking(NplVirtualThread *vt, NplVal *result,
                                     NplVal *exception);
/* Wake every thread blocked in join_blocking. Requires the scheduler lock. */
void npl_vthread_sched_join_broadcast_locked(void);

/* ---- sleep timers ---- */
void npl_vthread_sched_timer_insert_locked(NplVirtualThread *vt);
/* The timer thread's whole loop: expire every due timer (submitting each
 * virtual thread back to the scheduler), then wait for the next one. Returns
 * once shutdown has been requested. */
void npl_vthread_sched_timer_wait_next(void);

/* ---- shutdown ---- */
int npl_vthread_sched_shutting_down(void);
void npl_vthread_sched_begin_shutdown_locked(void);
/* Free the queues and the registry. Only after every carrier, helper and
 * timer thread has been joined. */
void npl_vthread_sched_release(void);

#endif /* NPL_VIRTUAL_THREAD_SCHED_H */
