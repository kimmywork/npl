/*
 * io-poller.c — Cross-platform nonblocking I/O readiness poller.
 *
 * Dedicated background poller thread (npl_gc_exclude(), zero NPL allocations):
 *   - Linux:   epoll_create1 / epoll_wait + eventfd wakeup
 *   - macOS:   kqueue / kevent + EVFILT_USER wakeup
 *   - Windows: WSAPoll + loopback TCP wakeup socket
 *
 * Two indexes keep every operation off a scan of all waiters:
 *   - waiters are grouped per descriptor (io-fd-table.c), so registering,
 *     dispatching readiness and cancelling by descriptor only touch one
 *     descriptor's list, and the backend interest mask is a pair of counters
 *     rather than a walk;
 *   - waiters with a deadline live in a min-heap, so the next timeout is the
 *     heap top and expiry pops in deadline order.
 *
 * A virtual thread's waiter is embedded in its record, so parking on I/O
 * allocates nothing and completion frees nothing. A native thread's waiter
 * lives on its own stack, with the condvar kept out of the shared shape.
 *
 * Every critical section below is a few pointer writes: no NPL allocation, no
 * safepoint poll, so a mutator blocked on the poller lock cannot stall a
 * world stop.
 */
#define _POSIX_C_SOURCE 200809L

#ifdef _WIN32
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
#else
#include <errno.h>
#include <fcntl.h>
#include <unistd.h>
#ifdef __linux__
#include <sys/epoll.h>
#include <sys/eventfd.h>
#elif defined(__APPLE__)
#include <sys/event.h>
#else
#include <poll.h>
#endif
#endif

#include "diag.h"
#include "io-poller.h"
#include "io-fd-table.h"
#include "io-waiter.h"
#include "model-trace.h"
#include "thread-sched.h"
#include "virtual-thread-sched.h"
#include <limits.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#define CTX npl_ctx()

typedef struct {
    pthread_mutex_t lock;
    NplIoFdTable fds;
    NplIoDeadlineHeap deadlines;
    size_t waiters;         /* diagnostic: linked waiters */
    int shutdown;
    int started;
    int ready;
    pthread_t thread;
#ifdef _WIN32
    SOCKET wake_rd;
    SOCKET wake_wr;
#elif defined(__linux__)
    int epfd;
    int wake_fd;
#elif defined(__APPLE__)
    int kqfd;
#else
    int wake_pipe[2];
#endif
} NplIoPoller;

static NplIoPoller g_poller = {
    .lock = PTHREAD_MUTEX_INITIALIZER,
#ifdef _WIN32
    .wake_rd = INVALID_SOCKET,
    .wake_wr = INVALID_SOCKET,
#elif defined(__linux__)
    .epfd = -1,
    .wake_fd = -1,
#elif defined(__APPLE__)
    .kqfd = -1,
#else
    .wake_pipe = {-1, -1},
#endif
};

static int64_t monotonic_now_ms(void)
{
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (int64_t)ts.tv_sec * 1000 + (int64_t)(ts.tv_nsec / 1000000L);
}

static int claim_waiter_once(NplIoWaiter *w)
{
    int expected = 0;
    return __atomic_compare_exchange_n(
        &w->completed, &expected, 1, 0, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE);
}

size_t npl_io_poller_diag_waiters(void)
{
    return __atomic_load_n(&g_poller.waiters, __ATOMIC_RELAXED);
}

static void poller_wakeup(NplIoPoller *p)
{
    NPL_DIAG_ADD(poller_wakeups, 1);
#ifdef _WIN32
    if (p->wake_wr != INVALID_SOCKET) {
        char b = 1;
        (void)send(p->wake_wr, &b, 1, 0);
    }
#elif defined(__linux__)
    if (p->wake_fd >= 0) {
        uint64_t one = 1;
        ssize_t r = write(p->wake_fd, &one, sizeof(one));
        (void)r;
    }
#elif defined(__APPLE__)
    if (p->kqfd >= 0) {
        struct kevent ev;
        EV_SET(&ev, 1, EVFILT_USER, 0, NOTE_TRIGGER, 0, NULL);
        (void)kevent(p->kqfd, &ev, 1, NULL, 0, NULL);
    }
#else
    if (p->wake_pipe[1] >= 0) {
        char b = 1;
        ssize_t r = write(p->wake_pipe[1], &b, 1);
        (void)r;
    }
#endif
}

#if !defined(__APPLE__)
/* macOS wakes the poller through an EVFILT_USER event registered with
 * EV_CLEAR, so kevent() consumes the trigger itself and there is nothing to
 * drain. Every other backend leaves a readable byte behind. */
static void poller_drain_wakeup(NplIoPoller *p)
{
#ifdef _WIN32
    char buf[64];
    while (recv(p->wake_rd, buf, (int)sizeof(buf), 0) > 0) {}
#elif defined(__linux__)
    uint64_t val = 0;
    while (read(p->wake_fd, &val, sizeof(val)) > 0) {}
#else
    char buf[64];
    while (read(p->wake_pipe[0], buf, sizeof(buf)) > 0) {}
#endif
}
#endif

/* Register the aggregate interest of fd's waiters with the backend. Returns 0,
 * or -1 when the backend refuses the descriptor. A failure must reach the
 * caller: a waiter with no deadline blocks in the poll call forever, so a
 * silently discarded registration error is a permanent hang. */
static int sync_fd_interest_locked(NplIoPoller *p, npl_io_fd_t fd)
{
    NplIoFdEntry *entry = npl_io_fd_table_find(&p->fds, fd);
    if (!entry) return 0;
    int mask = npl_io_fd_entry_mask(entry);
    int previous = entry->registered_mask;
    if (mask == previous) return 0;
#ifdef __linux__
    if (p->epfd < 0) return -1;
    if (mask == 0) {
        if (epoll_ctl(p->epfd, EPOLL_CTL_DEL, (int)fd, NULL) != 0 &&
            errno != ENOENT)
            return -1;
        entry->registered_mask = 0;
        return 0;
    }
    struct epoll_event ev;
    memset(&ev, 0, sizeof(ev));
    ev.data.u64 = ((uint64_t)(uint32_t)(int)fd) |
                  ((entry->gen & 0xFFFFFFFFULL) << 32);
    if (mask & NPL_IO_READ) ev.events |= EPOLLIN;
    if (mask & NPL_IO_WRITE) ev.events |= EPOLLOUT;
    int op = previous ? EPOLL_CTL_MOD : EPOLL_CTL_ADD;
    if (epoll_ctl(p->epfd, op, (int)fd, &ev) != 0) {
        if (op != EPOLL_CTL_MOD || errno != ENOENT) return -1;
        if (epoll_ctl(p->epfd, EPOLL_CTL_ADD, (int)fd, &ev) != 0) return -1;
    }
    entry->registered_mask = mask;
    return 0;
#elif defined(__APPLE__)
    if (p->kqfd < 0) return -1;
    struct kevent ev;
    /* An EV_DELETE for a filter that was never added is expected to fail
     * with ENOENT; only a failed EV_ADD is a real error. */
    if (mask & NPL_IO_READ) {
        EV_SET(&ev, (uintptr_t)fd, EVFILT_READ, EV_ADD | EV_ENABLE, 0, 0,
               (void *)(uintptr_t)entry->gen);
        if (kevent(p->kqfd, &ev, 1, NULL, 0, NULL) != 0) return -1;
    } else if (previous & NPL_IO_READ) {
        EV_SET(&ev, (uintptr_t)fd, EVFILT_READ, EV_DELETE, 0, 0, NULL);
        (void)kevent(p->kqfd, &ev, 1, NULL, 0, NULL);
    }
    if (mask & NPL_IO_WRITE) {
        EV_SET(&ev, (uintptr_t)fd, EVFILT_WRITE, EV_ADD | EV_ENABLE, 0, 0,
               (void *)(uintptr_t)entry->gen);
        if (kevent(p->kqfd, &ev, 1, NULL, 0, NULL) != 0) return -1;
    } else if (previous & NPL_IO_WRITE) {
        EV_SET(&ev, (uintptr_t)fd, EVFILT_WRITE, EV_DELETE, 0, 0, NULL);
        (void)kevent(p->kqfd, &ev, 1, NULL, 0, NULL);
    }
    entry->registered_mask = mask;
    return 0;
#else
    /* WSAPoll / poll rebuild the descriptor array every iteration, so there
     * is nothing to register with. */
    entry->registered_mask = mask;
    return 0;
#endif
}

static void attach_waiter_locked(NplIoPoller *p, NplIoWaiter *w)
{
    if (w->events != 0)
        npl_io_fd_entry_attach(npl_io_fd_table_get(&p->fds, w->fd), w);
    if (w->has_deadline) {
        npl_io_deadline_heap_push(&p->deadlines, w);
    } else {
        w->heap_index = -1;
    }
    __atomic_fetch_add(&p->waiters, 1, __ATOMIC_RELAXED);
    NPL_MODEL_TRACE_EVENT("net_poller", npl_ctx()->id, "waiter_attach",
                          "armed", "registered");
}

/* Detach a waiter from both indexes. The descriptor entry goes away with its
 * last waiter, so the backend registration is dropped at the same time. */
static void detach_waiter_locked(NplIoPoller *p, NplIoWaiter *w)
{
    if (w->events != 0) {
        NplIoFdEntry *entry = npl_io_fd_table_find(&p->fds, w->fd);
        if (entry) {
            npl_io_fd_entry_detach(entry, w);
            (void)sync_fd_interest_locked(p, w->fd);
            if (!entry->head) npl_io_fd_table_remove(&p->fds, entry);
        }
    }
    npl_io_deadline_heap_remove(&p->deadlines, w);
    __atomic_fetch_sub(&p->waiters, 1, __ATOMIC_RELAXED);
}

static void complete_waiter_locked(NplIoPoller *p, NplIoWaiter *w, int result,
                                   NplIoWaiter **resumes)
{
    if (!claim_waiter_once(w)) return;
    detach_waiter_locked(p, w);
    w->result = result;
    NPL_MODEL_TRACE_EVENT("net_poller", npl_ctx()->id,
                          result == NPL_IO_RES_CLOSED ? "waiter_cancel" : "waiter_complete",
                          "registered",
                          result == NPL_IO_RES_CLOSED ? "cancelled" : "completed");
    if (w->vt) {
        /* A virtual thread's waiter is embedded in its record, so it is
         * handed back for resume delivery instead of being freed. */
        w->vt->io_wait_registered = 0;
        w->resume_next = *resumes;
        *resumes = w;
    } else {
        pthread_cond_signal(&((NplNativeIoWaiter *)w)->cond);
    }
}

/* Complete every waiter on one descriptor. The last completion drops the
 * entry, so the successor link is captured before it runs. */
static void complete_entry_locked(NplIoPoller *p, NplIoFdEntry *entry,
                                  int result, NplIoWaiter **resumes)
{
    NplIoWaiter *w = entry->head;
    while (w) {
        NplIoWaiter *next = w->fd_next;
        complete_waiter_locked(p, w, result, resumes);
        w = next;
    }
}

/* Complete every waiter in the poller. Bucket chains survive; entries do not,
 * so each successor is captured before the entry is drained. */
static void complete_all_locked(NplIoPoller *p, int result,
                                NplIoWaiter **resumes)
{
    for (size_t b = 0; b < p->fds.bucket_count; b++) {
        NplIoFdEntry *entry = p->fds.buckets[b];
        while (entry) {
            NplIoFdEntry *next_entry = entry->bucket_next;
            complete_entry_locked(p, entry, result, resumes);
            entry = next_entry;
        }
    }
    /* Also drain timer-only sleep waiters (events == 0) from the deadline heap. */
    while (p->deadlines.count > 0) {
        NplIoWaiter *top = npl_io_deadline_heap_peek(&p->deadlines);
        if (!top) break;
        complete_waiter_locked(p, top, result, resumes);
    }
}

static void flush_vt_resumes(NplIoWaiter *head)
{
    while (head) {
        NplIoWaiter *next = head->resume_next;
        NplVirtualThread *vt = head->vt;
        int result = head->result;
        head->resume_next = NULL;
        npl_vthread_io_resume(vt, result);
        head = next;
    }
}

static int compute_next_timeout_locked(const NplIoPoller *p, int64_t now_ms)
{
    NplIoWaiter *top = npl_io_deadline_heap_peek(&p->deadlines);
    if (!top) return -1;
    int64_t diff = top->deadline_ms - now_ms;
    if (diff <= 0) return 0;
    return diff > 60000 ? 60000 : (int)diff;
}

static void expire_timeouts_locked(NplIoPoller *p, int64_t now_ms,
                                   NplIoWaiter **resumes)
{
    for (;;) {
        NplIoWaiter *top = npl_io_deadline_heap_peek(&p->deadlines);
        if (!top || top->deadline_ms > now_ms) return;
        complete_waiter_locked(p, top, NPL_IO_RES_TIMEOUT, resumes);
    }
}

static void dispatch_fd_ready_locked(NplIoPoller *p, npl_io_fd_t fd,
                                     uint64_t expected_gen, int ready_mask,
                                     int is_err, NplIoWaiter **resumes)
{
    NplIoFdEntry *entry = npl_io_fd_table_find(&p->fds, fd);
    if (!entry) return;
    /* Reject stale kernel events delivered after fd close + OS fd reuse. */
    if (expected_gen != 0 &&
        (entry->gen & 0xFFFFFFFFULL) != (expected_gen & 0xFFFFFFFFULL))
        return;
    NplIoWaiter *w = entry->head;
    while (w) {
        NplIoWaiter *next = w->fd_next;
        if (is_err || (w->events & ready_mask))
            complete_waiter_locked(p, w, NPL_IO_RES_READY, resumes);
        w = next;
    }
}

#ifdef _WIN32
static int init_win_wakeup(NplIoPoller *p)
{
    WSADATA wsa;
    if (WSAStartup(MAKEWORD(2, 2), &wsa) != 0) return -1;
    SOCKET listener = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    if (listener == INVALID_SOCKET) return -1;
    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    addr.sin_port = 0;
    if (bind(listener, (struct sockaddr *)&addr, sizeof(addr)) != 0 ||
        listen(listener, 1) != 0) {
        closesocket(listener);
        return -1;
    }
    int alen = (int)sizeof(addr);
    if (getsockname(listener, (struct sockaddr *)&addr, &alen) != 0) {
        closesocket(listener);
        return -1;
    }
    p->wake_wr = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    if (p->wake_wr == INVALID_SOCKET) {
        closesocket(listener);
        return -1;
    }
    if (connect(p->wake_wr, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
        closesocket(p->wake_wr);
        closesocket(listener);
        p->wake_wr = INVALID_SOCKET;
        return -1;
    }
    p->wake_rd = accept(listener, NULL, NULL);
    closesocket(listener);
    if (p->wake_rd == INVALID_SOCKET) {
        closesocket(p->wake_wr);
        p->wake_wr = INVALID_SOCKET;
        return -1;
    }
    u_long nb = 1;
    ioctlsocket(p->wake_rd, FIONBIO, &nb);
    ioctlsocket(p->wake_wr, FIONBIO, &nb);
    int nodelay = 1;
    (void)setsockopt(p->wake_wr, IPPROTO_TCP, TCP_NODELAY,
                     (const char *)&nodelay, sizeof(nodelay));
    (void)setsockopt(p->wake_rd, IPPROTO_TCP, TCP_NODELAY,
                     (const char *)&nodelay, sizeof(nodelay));
    return 0;
}
#endif

static void poller_cleanup_resources(NplIoPoller *p)
{
#ifdef _WIN32
    if (p->wake_rd != INVALID_SOCKET) { closesocket(p->wake_rd); p->wake_rd = INVALID_SOCKET; }
    if (p->wake_wr != INVALID_SOCKET) { closesocket(p->wake_wr); p->wake_wr = INVALID_SOCKET; }
#elif defined(__linux__)
    if (p->epfd >= 0) { close(p->epfd); p->epfd = -1; }
    if (p->wake_fd >= 0) { close(p->wake_fd); p->wake_fd = -1; }
#elif defined(__APPLE__)
    if (p->kqfd >= 0) { close(p->kqfd); p->kqfd = -1; }
#else
    if (p->wake_pipe[0] >= 0) { close(p->wake_pipe[0]); p->wake_pipe[0] = -1; }
    if (p->wake_pipe[1] >= 0) { close(p->wake_pipe[1]); p->wake_pipe[1] = -1; }
#endif
    npl_io_fd_table_release(&p->fds);
    npl_io_deadline_heap_release(&p->deadlines);
}

static void *poller_main(void *arg)
{
    NplIoPoller *p = (NplIoPoller *)arg;
    (void)npl_thread_attach();
    npl_gc_exclude();

#if defined(_WIN32)
    WSAPOLLFD *pfds = NULL;
    uint64_t *pfd_gens = NULL;
    int pfds_cap = 0;
#elif defined(__linux__)
    struct epoll_event events[64];
#elif defined(__APPLE__)
    struct kevent events[64];
#else
    struct pollfd *pfds = NULL;
    uint64_t *pfd_gens = NULL;
    int pfds_cap = 0;
#endif

    for (;;) {
        NplIoWaiter *resumes = NULL;

        pthread_mutex_lock(&p->lock);
        if (p->shutdown) {
            pthread_mutex_unlock(&p->lock);
            break;
        }
        int64_t now = monotonic_now_ms();
        expire_timeouts_locked(p, now, &resumes);
        int timeout_ms = compute_next_timeout_locked(p, now);

#if defined(_WIN32) || (!defined(__linux__) && !defined(__APPLE__))
        /* One pollfd per descriptor, taken from the index instead of being
         * merged out of the waiter list. */
        int needed = (int)p->fds.entry_count + 1;
        if (needed > pfds_cap) {
            int ncap = needed < 32 ? 32 : needed * 2;
            void *grown = realloc(pfds, (size_t)ncap * sizeof(*pfds));
            uint64_t *grown_gens = grown
                ? (uint64_t *)realloc(pfd_gens, (size_t)ncap * sizeof(*pfd_gens))
                : NULL;
            if (grown && grown_gens) {
                pfds = grown;
                pfd_gens = grown_gens;
                pfds_cap = ncap;
            } else if (grown) {
                pfds = grown;
            }
        }
        int nfds = 0;
        if (pfds && pfd_gens && pfds_cap >= 1) {
#ifdef _WIN32
            pfds[nfds].fd = p->wake_rd;
            pfds[nfds].events = POLLRDNORM;
#else
            pfds[nfds].fd = p->wake_pipe[0];
            pfds[nfds].events = POLLIN;
#endif
            pfds[nfds].revents = 0;
            pfd_gens[nfds] = 0;
            nfds++;
            for (size_t b = 0; b < p->fds.bucket_count; b++) {
                NplIoFdEntry *entry = p->fds.buckets[b];
                while (entry) {
                    NplIoFdEntry *next_entry = entry->bucket_next;
                    if (nfds >= pfds_cap) {
                        /* The array could not be grown: fail these waiters
                         * rather than poll a descriptor we cannot watch. */
                        complete_entry_locked(p, entry, NPL_IO_RES_ERROR,
                                              &resumes);
                        entry = next_entry;
                        continue;
                    }
                    int mask = npl_io_fd_entry_mask(entry);
                    short ev = 0;
#ifdef _WIN32
                    if (mask & NPL_IO_READ) ev |= POLLRDNORM;
                    if (mask & NPL_IO_WRITE) ev |= POLLWRNORM;
                    pfds[nfds].fd = (SOCKET)entry->fd;
#else
                    if (mask & NPL_IO_READ) ev |= POLLIN;
                    if (mask & NPL_IO_WRITE) ev |= POLLOUT;
                    pfds[nfds].fd = (int)entry->fd;
#endif
                    pfds[nfds].events = ev;
                    pfds[nfds].revents = 0;
                    pfd_gens[nfds] = entry->gen;
                    nfds++;
                    entry = next_entry;
                }
            }
        } else {
            complete_all_locked(p, NPL_IO_RES_ERROR, &resumes);
        }
#endif
        pthread_mutex_unlock(&p->lock);
        if (resumes) { flush_vt_resumes(resumes); resumes = NULL; }

#if defined(_WIN32)
        int nready = (pfds && nfds > 0) ? WSAPoll(pfds, (ULONG)nfds, timeout_ms) : 0;
        if (nready > 0) {
            if (pfds[0].revents & POLLRDNORM) poller_drain_wakeup(p);
            pthread_mutex_lock(&p->lock);
            for (int i = 1; i < nfds; i++) {
                SHORT rev = pfds[i].revents;
                if (!rev) continue;
                int rmask = 0;
                if (rev & (POLLRDNORM | POLLHUP)) rmask |= NPL_IO_READ;
                if (rev & POLLWRNORM) rmask |= NPL_IO_WRITE;
                int is_err = (rev & (POLLERR | POLLNVAL | POLLHUP)) != 0;
                dispatch_fd_ready_locked(p, (npl_io_fd_t)pfds[i].fd,
                                         pfd_gens[i], rmask, is_err, &resumes);
            }
            pthread_mutex_unlock(&p->lock);
        }
#elif defined(__linux__)
        int nready = epoll_wait(p->epfd, events, 64, timeout_ms);
        if (nready > 0) {
            pthread_mutex_lock(&p->lock);
            for (int i = 0; i < nready; i++) {
                if (events[i].data.u64 == 0) {
                    poller_drain_wakeup(p);
                    continue;
                }
                int rmask = 0;
                if (events[i].events & (EPOLLIN | EPOLLHUP | EPOLLRDHUP))
                    rmask |= NPL_IO_READ;
                if (events[i].events & EPOLLOUT)
                    rmask |= NPL_IO_WRITE;
                int is_err = (events[i].events & (EPOLLERR | EPOLLHUP)) != 0;
                npl_io_fd_t ev_fd = (npl_io_fd_t)(int)(uint32_t)(
                    events[i].data.u64 & 0xFFFFFFFFULL);
                uint64_t ev_gen = events[i].data.u64 >> 32;
                dispatch_fd_ready_locked(p, ev_fd, ev_gen, rmask, is_err,
                                         &resumes);
            }
            pthread_mutex_unlock(&p->lock);
        }
#elif defined(__APPLE__)
        struct timespec ts;
        struct timespec *tsp = NULL;
        if (timeout_ms >= 0) {
            ts.tv_sec = timeout_ms / 1000;
            ts.tv_nsec = (long)(timeout_ms % 1000) * 1000000L;
            tsp = &ts;
        }
        int nready = kevent(p->kqfd, NULL, 0, events, 64, tsp);
        if (nready > 0) {
            pthread_mutex_lock(&p->lock);
            for (int i = 0; i < nready; i++) {
                if (events[i].filter == EVFILT_USER) continue;
                int rmask = 0;
                if (events[i].filter == EVFILT_READ) rmask |= NPL_IO_READ;
                if (events[i].filter == EVFILT_WRITE) rmask |= NPL_IO_WRITE;
                int is_err = (events[i].flags & (EV_EOF | EV_ERROR)) != 0;
                uint64_t ev_gen = (uint64_t)(uintptr_t)events[i].udata;
                dispatch_fd_ready_locked(p, (npl_io_fd_t)events[i].ident,
                                         ev_gen, rmask, is_err, &resumes);
            }
            pthread_mutex_unlock(&p->lock);
        }
#else
        int nready = (pfds && nfds > 0) ? poll(pfds, (nfds_t)nfds, timeout_ms) : 0;
        if (nready > 0) {
            if (pfds[0].revents & POLLIN) poller_drain_wakeup(p);
            pthread_mutex_lock(&p->lock);
            for (int i = 1; i < nfds; i++) {
                if (!pfds[i].revents) continue;
                int rmask = 0;
                if (pfds[i].revents & (POLLIN | POLLHUP)) rmask |= NPL_IO_READ;
                if (pfds[i].revents & POLLOUT) rmask |= NPL_IO_WRITE;
                int is_err = (pfds[i].revents & (POLLERR | POLLNVAL | POLLHUP)) != 0;
                dispatch_fd_ready_locked(p, (npl_io_fd_t)pfds[i].fd,
                                         pfd_gens[i], rmask, is_err, &resumes);
            }
            pthread_mutex_unlock(&p->lock);
        }
#endif
        if (resumes) flush_vt_resumes(resumes);
    }

#if defined(_WIN32) || (!defined(__linux__) && !defined(__APPLE__))
    free(pfds);
    free(pfd_gens);
#endif
    npl_gc_include();
    npl_thread_detach();
    return NULL;
}

static void poller_start_locked(NplIoPoller *p)
{
    p->shutdown = 0;
    npl_io_fd_table_init(&p->fds);
    npl_io_deadline_heap_init(&p->deadlines);
#ifdef _WIN32
    if (init_win_wakeup(p) != 0) { poller_cleanup_resources(p); return; }
#elif defined(__linux__)
    p->epfd = epoll_create1(EPOLL_CLOEXEC);
    p->wake_fd = eventfd(0, EFD_NONBLOCK | EFD_CLOEXEC);
    if (p->epfd < 0 || p->wake_fd < 0) { poller_cleanup_resources(p); return; }
    struct epoll_event ev;
    memset(&ev, 0, sizeof(ev));
    ev.events = EPOLLIN;
    ev.data.u64 = 0;
    if (epoll_ctl(p->epfd, EPOLL_CTL_ADD, p->wake_fd, &ev) != 0) {
        poller_cleanup_resources(p);
        return;
    }
#elif defined(__APPLE__)
    p->kqfd = kqueue();
    if (p->kqfd < 0) return;
    struct kevent ev;
    EV_SET(&ev, 1, EVFILT_USER, EV_ADD | EV_CLEAR, 0, 0, NULL);
    if (kevent(p->kqfd, &ev, 1, NULL, 0, NULL) != 0) {
        poller_cleanup_resources(p);
        return;
    }
#else
    if (pipe(p->wake_pipe) != 0) return;
    fcntl(p->wake_pipe[0], F_SETFL, O_NONBLOCK);
    fcntl(p->wake_pipe[1], F_SETFL, O_NONBLOCK);
#endif
    if (pthread_create(&p->thread, NULL, poller_main, p) == 0) {
        p->started = 1;
        __atomic_store_n(&p->ready, 1, __ATOMIC_RELEASE);
        NPL_MODEL_TRACE_EVENT("net_poller", npl_ctx()->id, "poller_init",
                              "stopped", "ready");
    } else {
        poller_cleanup_resources(p);
    }
}

void npl_io_poller_init(void)
{
    NplIoPoller *p = &g_poller;
    if (__atomic_load_n(&p->ready, __ATOMIC_ACQUIRE)) return;
    pthread_mutex_lock(&p->lock);
    if (!p->started && !p->shutdown)
        poller_start_locked(p);
    pthread_mutex_unlock(&p->lock);
}

void npl_io_poller_shutdown(void)
{
    NplIoPoller *p = &g_poller;
    pthread_mutex_lock(&p->lock);
    if (!p->started || p->shutdown) {
        pthread_mutex_unlock(&p->lock);
        return;
    }
    p->shutdown = 1;
    __atomic_store_n(&p->ready, 0, __ATOMIC_RELEASE);
    pthread_t th = p->thread;
    NplIoWaiter *resumes = NULL;
    complete_all_locked(p, NPL_IO_RES_CLOSED, &resumes);
    pthread_mutex_unlock(&p->lock);
    poller_wakeup(p);
    npl_gc_exclude();
    (void)pthread_join(th, NULL);
    npl_gc_include();
    if (resumes) flush_vt_resumes(resumes);
    /* Release backend resources and clear started/shutdown under p->lock so
     * a subsequent npl_io_poller_init can cleanly start a fresh poller. */
    pthread_mutex_lock(&p->lock);
    poller_cleanup_resources(p);
    p->started = 0;
    p->shutdown = 0;
    NPL_MODEL_TRACE_EVENT("net_poller", npl_ctx()->id, "poller_shutdown",
                          "ready", "stopped");
    pthread_mutex_unlock(&p->lock);
}

int npl_io_poller_wait_native(npl_io_fd_t fd, int events, int timeout_ms)
{
    NplIoPoller *p = &g_poller;
    npl_io_poller_init();
    NPL_DIAG_ADD(poller_waits, 1);
    if (!__atomic_load_n(&p->ready, __ATOMIC_ACQUIRE))
        return NPL_IO_RES_ERROR;
    NplVal self_val = npl_thread_current_object();
    NplThread *self = (NplThread *)npl_header(self_val);
    if (__atomic_load_n(&self->cancel_requested, __ATOMIC_ACQUIRE))
        npl_safepoint_poll();
    if (__atomic_load_n(&self->interrupt_pending, __ATOMIC_ACQUIRE))
        return NPL_IO_RES_INTERRUPTED;

    NplNativeIoWaiter native;
    memset(&native, 0, sizeof(native));
    NplIoWaiter *w = &native.waiter;
    w->fd = fd;
    w->events = events;
    w->has_deadline = timeout_ms >= 0;
    w->deadline_ms = timeout_ms >= 0 ? monotonic_now_ms() + timeout_ms : 0;
    w->vt = NULL;
    w->native_thread = self;
    w->heap_index = -1;
    pthread_cond_init(&native.cond, NULL);

    npl_gc_block_begin();
    pthread_mutex_lock(&p->lock);
    if (p->shutdown) {
        w->completed = 1;
        w->result = NPL_IO_RES_CLOSED;
    } else if (__atomic_load_n(&self->cancel_requested, __ATOMIC_ACQUIRE) ||
               __atomic_load_n(&self->interrupt_pending, __ATOMIC_ACQUIRE)) {
        w->completed = 1;
        w->result = NPL_IO_RES_INTERRUPTED;
    } else {
        NplIoWaiter *resumes = NULL;
        /* Published under the poller lock: npl_io_poller_wake_thread reads it
         * under the same lock, and it must be cleared before this stack frame
         * goes away. */
        self->io_waiter = w;
        attach_waiter_locked(p, w);
        if (sync_fd_interest_locked(p, fd) != 0) {
            self->io_waiter = NULL;
            complete_waiter_locked(p, w, NPL_IO_RES_ERROR, &resumes);
        } else if (__atomic_load_n(&self->cancel_requested, __ATOMIC_ACQUIRE) ||
                   __atomic_load_n(&self->interrupt_pending, __ATOMIC_ACQUIRE)) {
            /* A cancellation that landed after the check above cannot have
             * woken this wait: npl_io_poller_wake_thread scans for a linked
             * waiter, and this one did not exist yet. Without this re-check a
             * thread terminated in that window sleeps here forever, and
             * thread-terminate! -- which waits for acknowledgement -- hangs
             * with it. */
            self->io_waiter = NULL;
            complete_waiter_locked(p, w, NPL_IO_RES_INTERRUPTED, &resumes);
        } else {
            poller_wakeup(p);
            while (!__atomic_load_n(&w->completed, __ATOMIC_ACQUIRE))
                pthread_cond_wait(&native.cond, &p->lock);
            self->io_waiter = NULL;
        }
    }
    int res = w->result;
    pthread_mutex_unlock(&p->lock);
    npl_gc_block_end();

    pthread_cond_destroy(&native.cond);
    if (__atomic_load_n(&self->cancel_requested, __ATOMIC_ACQUIRE))
        npl_safepoint_poll();
    return res;
}

void npl_io_poller_register_vthread(npl_io_fd_t fd, int events, int timeout_ms,
                                    struct NplVirtualThread *vt)
{
    NplIoPoller *p = &g_poller;
    npl_io_poller_init();
    NPL_DIAG_ADD(poller_waits, 1);
    if (!__atomic_load_n(&p->ready, __ATOMIC_ACQUIRE)) {
        npl_vthread_io_resume(vt, NPL_IO_RES_ERROR);
        return;
    }
    /* The waiter is part of the virtual thread's record: no allocation, and
     * nothing to free when it completes. */
    NplIoWaiter *w = &vt->io_waiter;
    memset(w, 0, sizeof(*w));
    w->fd = fd;
    w->events = events;
    w->has_deadline = timeout_ms >= 0;
    w->deadline_ms = timeout_ms >= 0 ? monotonic_now_ms() + timeout_ms : 0;
    w->vt = vt;
    w->heap_index = -1;

    NplIoWaiter *resumes = NULL;
    pthread_mutex_lock(&p->lock);
    if (p->shutdown) {
        pthread_mutex_unlock(&p->lock);
        npl_vthread_io_resume(vt, NPL_IO_RES_CLOSED);
        return;
    }
    attach_waiter_locked(p, w);
    vt->io_wait_registered = 1;
    if (sync_fd_interest_locked(p, fd) != 0)
        complete_waiter_locked(p, w, NPL_IO_RES_ERROR, &resumes);
    pthread_mutex_unlock(&p->lock);
    if (resumes) {
        flush_vt_resumes(resumes);
        return;
    }
    poller_wakeup(p);
}

void npl_io_poller_register_vthread_sleep(int64_t deadline_ms,
                                          struct NplVirtualThread *vt)
{
    NplIoPoller *p = &g_poller;
    npl_io_poller_init();
    if (!__atomic_load_n(&p->ready, __ATOMIC_ACQUIRE)) {
        /* Poller startup failed; preserve the requested sleep duration via a
         * GC-excluded timed fallback instead of waking early. */
        npl_gc_exclude();
        for (;;) {
            int64_t rem = deadline_ms - monotonic_now_ms();
            if (rem <= 0) break;
#ifdef _WIN32
            Sleep((DWORD)(rem > 0x7fffffff ? 0x7fffffff : rem));
#else
            struct timespec ts;
            ts.tv_sec = (time_t)(rem / 1000);
            ts.tv_nsec = (long)((rem % 1000) * 1000000L);
            (void)nanosleep(&ts, NULL);
#endif
        }
        npl_gc_include();
        npl_vthread_io_resume(vt, NPL_IO_RES_TIMEOUT);
        return;
    }
    NplIoWaiter *w = &vt->io_waiter;
    memset(w, 0, sizeof(*w));
    w->fd = (npl_io_fd_t)-1;
    w->events = 0;
    w->has_deadline = 1;
    w->deadline_ms = deadline_ms;
    w->vt = vt;
    w->heap_index = -1;

    pthread_mutex_lock(&p->lock);
    if (p->shutdown) {
        pthread_mutex_unlock(&p->lock);
        npl_vthread_io_resume(vt, NPL_IO_RES_CLOSED);
        return;
    }
    attach_waiter_locked(p, w);
    vt->io_wait_registered = 1;
    pthread_mutex_unlock(&p->lock);
    poller_wakeup(p);
}

void npl_io_poller_cancel_fd(npl_io_fd_t fd)
{
    NplIoPoller *p = &g_poller;
    NplIoWaiter *resumes = NULL;
    pthread_mutex_lock(&p->lock);
    NplIoFdEntry *entry = npl_io_fd_table_find(&p->fds, fd);
    if (entry) complete_entry_locked(p, entry, NPL_IO_RES_CLOSED, &resumes);
    pthread_mutex_unlock(&p->lock);
    if (resumes) flush_vt_resumes(resumes);
    poller_wakeup(p);
}

void npl_io_poller_wake_thread(void *thread_ptr)
{
    if (!thread_ptr) return;
    NplIoPoller *p = &g_poller;
    NplThread *thread = (NplThread *)thread_ptr;
    NplIoWaiter *resumes = NULL;
    pthread_mutex_lock(&p->lock);
    if (thread->io_waiter)
        complete_waiter_locked(p, thread->io_waiter, NPL_IO_RES_INTERRUPTED,
                               &resumes);
    pthread_mutex_unlock(&p->lock);
    if (resumes) flush_vt_resumes(resumes);
}

/* A virtual thread parked on I/O is a poller waiter like any other, so
 * thread-interrupt! / thread-terminate! must reach it. Matching only native
 * waiters left such a thread suspended until its deadline -- or forever when
 * it had none. */
void npl_io_poller_wake_vthread(struct NplVirtualThread *vt)
{
    if (!vt) return;
    NplIoPoller *p = &g_poller;
    NplIoWaiter *resumes = NULL;
    pthread_mutex_lock(&p->lock);
    if (vt->io_wait_registered)
        complete_waiter_locked(p, &vt->io_waiter, NPL_IO_RES_INTERRUPTED,
                               &resumes);
    pthread_mutex_unlock(&p->lock);
    if (resumes) flush_vt_resumes(resumes);
}

/* A fixnum is 62 bits, so an unchecked cast to int turns 2^32 into 0: that
 * reads as "expire immediately" for a timeout and as "register nothing" for
 * an events mask, and a waiter with no deadline then blocks forever. */
static int require_io_int_status(NplVal value, const char *who,
                                 const char *what, int *val_out,
                                 NplVal *err_out)
{
    if (!npl_is_fixnum(value)) {
        *err_out = npl_make_error_object_internal("error", who, what, value);
        return 1;
    }
    int64_t raw = npl_fixnum_value(value);
    if (raw < INT_MIN || raw > INT_MAX) {
        *err_out = npl_make_error_object_internal("error", who,
                                                  "integer out of range", value);
        return 1;
    }
    *val_out = (int)raw;
    return 0;
}

int npl_io_require_events_status(NplVal value, const char *who,
                                 int *events_out, NplVal *err_out)
{
    int events = 0;
    if (require_io_int_status(value, who, "expected fixnum events",
                              &events, err_out) != 0)
        return 1;
    if (events == 0 || (events & ~(NPL_IO_READ | NPL_IO_WRITE)) != 0) {
        *err_out = npl_make_error_object_internal(
            "error", who, "expected IO-READ and/or IO-WRITE", value);
        return 1;
    }
    *events_out = events;
    return 0;
}

int npl_io_require_timeout_status(NplVal value, const char *who,
                                  int *timeout_out, NplVal *err_out)
{
    if (npl_is_false(value)) {
        *timeout_out = -1;
        return 0;
    }
    return require_io_int_status(value, who, "expected fixnum or #f timeout",
                                 timeout_out, err_out);
}

/* Exported so a caller that reaches the poller through a socket handle
 * validates its arguments exactly as the primitives below do, instead of
 * casting a 62-bit fixnum to int and parking on an empty events mask. */
int npl_io_require_events(NplVal value, const char *who)
{
    int events = 0;
    NplVal err = npl_false();
    if (npl_io_require_events_status(value, who, &events, &err) != 0)
        npl_raise_record(err);
    return events;
}

int npl_io_require_timeout(NplVal value, const char *who)
{
    int timeout = 0;
    NplVal err = npl_false();
    if (npl_io_require_timeout_status(value, who, &timeout, &err) != 0)
        npl_raise_record(err);
    return timeout;
}

int npl_io_arm_wait_status(NplVal fd_val, NplVal events_val,
                           NplVal timeout_ms_val, NplVal *out)
{
    if (!npl_is_fixnum(fd_val)) {
        *out = npl_make_error_object_internal("error", "io-arm-wait",
                                              "expected fixnum fd", fd_val);
        return 1;
    }
    int events = 0, timeout_ms = 0;
    if (npl_io_require_events_status(events_val, "io-arm-wait", &events, out) != 0)
        return 1;
    if (npl_io_require_timeout_status(timeout_ms_val, "io-arm-wait", &timeout_ms, out) != 0)
        return 1;
    NplVirtualThread *vt = (NplVirtualThread *)CTX->logical_thread;
    if (!vt) {
        *out = npl_unspecified();
        return 0;
    }
    /* Written under the scheduler lock because
     * npl_vthread_registry_cancel_armed_io_locked reads these fields under
     * it, from another thread, to find a thread that armed a wait on a
     * descriptor that is being closed. */
    npl_vthread_sched_lock();
    vt->io_wait_fd = (intptr_t)npl_fixnum_value(fd_val);
    vt->io_wait_events = events;
    vt->io_wait_timeout_ms = timeout_ms;
    vt->io_wait_armed = 1;
    vt->io_wait_cancelled = 0;
    npl_vthread_registry_arm_io_locked(vt);
    npl_vthread_sched_unlock();
    *out = npl_unspecified();
    return 0;
}

NplVal npl_io_arm_wait(NplVal fd_val, NplVal events_val, NplVal timeout_ms_val)
{
    NplVal out = npl_false();
    if (npl_io_arm_wait_status(fd_val, events_val, timeout_ms_val, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_io_wait_native_prim_status(NplVal fd_val, NplVal events_val,
                                   NplVal timeout_ms_val, NplVal *out)
{
    if (!npl_is_fixnum(fd_val)) {
        *out = npl_make_error_object_internal("error", "io-wait-native",
                                              "expected fixnum fd", fd_val);
        return 1;
    }
    int events = 0, timeout_ms = 0;
    if (npl_io_require_events_status(events_val, "io-wait-native", &events, out) != 0)
        return 1;
    if (npl_io_require_timeout_status(timeout_ms_val, "io-wait-native", &timeout_ms, out) != 0)
        return 1;
    int res = npl_io_poller_wait_native(
        (npl_io_fd_t)npl_fixnum_value(fd_val), events, timeout_ms);
    *out = npl_fixnum(res);
    return 0;
}

NplVal npl_io_wait_native_prim(NplVal fd_val, NplVal events_val,
                               NplVal timeout_ms_val)
{
    NplVal out = npl_false();
    if (npl_io_wait_native_prim_status(fd_val, events_val, timeout_ms_val, &out) != 0)
        npl_raise_record(out);
    return out;
}
