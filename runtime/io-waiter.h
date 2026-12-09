/*
 * io-waiter.h — one I/O readiness wait, the constants that describe it, and
 * the indexes it is linked into.
 *
 * A waiter is either embedded in a virtual-thread record (a virtual thread
 * parks on I/O without allocating) or lives on the stack of a native thread
 * blocked in npl_io_poller_wait_native. Both shapes share the same list and
 * heap links, so the poller never needs to know which it is holding.
 *
 * This header holds what the poller, the descriptor index and a
 * virtual-thread record all need, so none of them has to include the
 * poller's API to name a waiter.
 */
#ifndef NPL_IO_WAITER_H
#define NPL_IO_WAITER_H

#include "npl.h"
#include <pthread.h>
#include <stdint.h>

#define NPL_IO_READ  1
#define NPL_IO_WRITE 2

#define NPL_IO_RES_READY        1
#define NPL_IO_RES_TIMEOUT      0
#define NPL_IO_RES_CLOSED      -1
#define NPL_IO_RES_ERROR       -2
#define NPL_IO_RES_INTERRUPTED -3

typedef intptr_t npl_io_fd_t;

struct NplVirtualThread;

typedef struct NplIoWaiter {
    npl_io_fd_t fd;
    int events;
    int has_deadline;
    int64_t deadline_ms;
    int completed;                  /* claimed once, by whoever completes it */
    int result;
    struct NplVirtualThread *vt;    /* set for a virtual-thread waiter */
    void *native_thread;            /* NplThread *, for a native waiter */
    /* Waiters on the same descriptor (NplIoFdEntry). */
    struct NplIoWaiter *fd_prev;
    struct NplIoWaiter *fd_next;
    /* Position in the deadline min-heap, or -1 without a deadline. */
    int heap_index;
    /* Resume list link. Only used once the waiter is detached from every
     * index, so it never aliases fd_next. */
    struct NplIoWaiter *resume_next;
} NplIoWaiter;

/* A native waiter's condvar cannot live in the shared shape: a virtual
 * thread would carry a condvar it never uses. The base must stay first so
 * the poller can hold a NplIoWaiter * and still reach the condvar. */
typedef struct {
    NplIoWaiter waiter;
    pthread_cond_t cond;
} NplNativeIoWaiter;

#endif /* NPL_IO_WAITER_H */
