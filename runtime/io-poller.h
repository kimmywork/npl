/*
 * io-poller.h — Cross-platform nonblocking I/O readiness poller.
 *
 * Dedicated background poller thread (npl_gc_exclude(), zero NPL allocations):
 *   - Linux:   epoll_create1 / epoll_wait + eventfd wakeup
 *   - macOS:   kqueue / kevent + EVFILT_USER wakeup
 *   - Windows: WSAPoll + loopback TCP wakeup socket
 *
 * Supports both M:N virtual threads (via armed-park in virtual-thread.c)
 * and 1:1 native threads (via npl_gc_block_begin/end).
 */
#ifndef NPL_IO_POLLER_H
#define NPL_IO_POLLER_H

#include "npl.h"
#include "io-waiter.h"
#include <stdint.h>

struct NplVirtualThread;

void npl_io_poller_init(void);
void npl_io_poller_shutdown(void);

/* Block current native thread until fd is ready, timeout expires, fd is
 * closed/cancelled, or thread is interrupted/cancelled. timeout_ms < 0 means
 * infinite wait. */
int npl_io_poller_wait_native(npl_io_fd_t fd, int events, int timeout_ms);

/* Register an armed virtual thread with the poller. Called from
 * npl_vthread_park() after the virtual thread is suspended. The waiter is
 * the record's embedded one, so this allocates nothing. */
void npl_io_poller_register_vthread(npl_io_fd_t fd, int events, int timeout_ms,
                                    struct NplVirtualThread *vt);

/* Register a timer-only sleep waiter on the poller's O(log N) deadline heap. */
void npl_io_poller_register_vthread_sleep(int64_t deadline_ms,
                                          struct NplVirtualThread *vt);

/* Cancel all pending waiters on fd (called when a socket handle is closed). */
void npl_io_poller_cancel_fd(npl_io_fd_t fd);

/* Cancel any pending native waiter owned by the given NplThread (opaque
 * pointer to avoid circular header dependency). */
void npl_io_poller_wake_thread(void *thread_ptr);

/* Cancel any pending waiter owned by the given virtual thread, so
 * thread-interrupt! / thread-terminate! reach a virtual thread parked on
 * network I/O instead of leaving it suspended. */
void npl_io_poller_wake_vthread(struct NplVirtualThread *vt);

/* The argument checks the primitives below apply, for a caller that reaches
 * the poller through a socket handle and must reject the same inputs. */
int npl_io_require_events(NplVal value, const char *who);
int npl_io_require_timeout(NplVal value, const char *who);

/* Scheme-callable primitives for (npl net). */
NplVal npl_io_arm_wait(NplVal fd_val, NplVal events_val, NplVal timeout_ms_val);
NplVal npl_io_wait_native_prim(NplVal fd_val, NplVal events_val,
                               NplVal timeout_ms_val);

#endif /* NPL_IO_POLLER_H */
