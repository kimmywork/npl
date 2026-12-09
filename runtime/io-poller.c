/*
 * io-poller.c — Cross-platform nonblocking I/O readiness poller.
 *
 * Dedicated background poller thread (npl_gc_exclude(), zero NPL allocations):
 *   - Linux:   epoll_create1 / epoll_wait + eventfd wakeup
 *   - macOS:   kqueue / kevent + EVFILT_USER wakeup
 *   - Windows: WSAPoll + loopback TCP wakeup socket
 *
 * All poller state is encapsulated in NplIoPoller; helpers take NplIoPoller *p.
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

#include "io-poller.h"
#include "thread-sched.h"
#include <limits.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#define CTX npl_ctx()

typedef struct NplIoWaiter {
    npl_io_fd_t fd;
    int events;
    int has_deadline;
    int64_t deadline_ms;
    int completed;
    int result;
    int is_vthread;
    NplVirtualThread *vt;
    void *native_thread;
    pthread_cond_t cond;
    struct NplIoWaiter *prev;
    struct NplIoWaiter *next;
} NplIoWaiter;

typedef struct {
    pthread_mutex_t lock;
    NplIoWaiter *waiters_head;
    NplIoWaiter *waiters_tail;
    int waiter_count;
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
static pthread_once_t g_poller_once = PTHREAD_ONCE_INIT;

static int64_t monotonic_now_ms(void)
{
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (int64_t)ts.tv_sec * 1000 + (int64_t)(ts.tv_nsec / 1000000L);
}

static void waiter_link_locked(NplIoPoller *p, NplIoWaiter *w)
{
    w->prev = p->waiters_tail;
    w->next = NULL;
    if (p->waiters_tail) p->waiters_tail->next = w;
    else p->waiters_head = w;
    p->waiters_tail = w;
    p->waiter_count++;
}

static void waiter_unlink_locked(NplIoPoller *p, NplIoWaiter *w)
{
    if (w->prev) w->prev->next = w->next;
    else if (p->waiters_head == w) p->waiters_head = w->next;
    if (w->next) w->next->prev = w->prev;
    else if (p->waiters_tail == w) p->waiters_tail = w->prev;
    w->prev = NULL;
    w->next = NULL;
    p->waiter_count--;
}

static int claim_waiter_once(NplIoWaiter *w)
{
    int expected = 0;
    return __atomic_compare_exchange_n(
        &w->completed, &expected, 1, 0, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE);
}

static void poller_wakeup(NplIoPoller *p)
{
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

#if defined(__linux__) || defined(__APPLE__)
static int aggregate_events_locked(const NplIoPoller *p, npl_io_fd_t fd)
{
    int mask = 0;
    for (const NplIoWaiter *w = p->waiters_head; w; w = w->next) {
        if (w->fd == fd) mask |= w->events;
    }
    return mask;
}
#endif

/* Register `fd` for the aggregate interest of its waiters. Returns 0, or -1
 * when the backend refuses the descriptor. A failure must reach the caller:
 * a waiter with no deadline blocks in the poll call forever, so a silently
 * discarded registration error is a permanent hang. */
static int sync_fd_interest_locked(NplIoPoller *p, npl_io_fd_t fd)
{
#ifdef __linux__
    if (p->epfd < 0) return -1;
    int mask = aggregate_events_locked(p, fd);
    if (mask == 0) {
        (void)epoll_ctl(p->epfd, EPOLL_CTL_DEL, (int)fd, NULL);
        return 0;
    }
    struct epoll_event ev;
    memset(&ev, 0, sizeof(ev));
    ev.data.fd = (int)fd;
    if (mask & NPL_IO_READ) ev.events |= EPOLLIN;
    if (mask & NPL_IO_WRITE) ev.events |= EPOLLOUT;
    if (epoll_ctl(p->epfd, EPOLL_CTL_MOD, (int)fd, &ev) == 0) return 0;
    if (errno != ENOENT) return -1;
    return epoll_ctl(p->epfd, EPOLL_CTL_ADD, (int)fd, &ev) == 0 ? 0 : -1;
#elif defined(__APPLE__)
    if (p->kqfd < 0) return -1;
    int mask = aggregate_events_locked(p, fd);
    struct kevent ev;
    /* An EV_DELETE for a filter that was never added is expected to fail
     * with ENOENT; only a failed EV_ADD is a real error. */
    if (mask & NPL_IO_READ) {
        EV_SET(&ev, (uintptr_t)fd, EVFILT_READ, EV_ADD | EV_ENABLE, 0, 0, NULL);
        if (kevent(p->kqfd, &ev, 1, NULL, 0, NULL) != 0) return -1;
    } else {
        EV_SET(&ev, (uintptr_t)fd, EVFILT_READ, EV_DELETE, 0, 0, NULL);
        (void)kevent(p->kqfd, &ev, 1, NULL, 0, NULL);
    }
    if (mask & NPL_IO_WRITE) {
        EV_SET(&ev, (uintptr_t)fd, EVFILT_WRITE, EV_ADD | EV_ENABLE, 0, 0, NULL);
        if (kevent(p->kqfd, &ev, 1, NULL, 0, NULL) != 0) return -1;
    } else {
        EV_SET(&ev, (uintptr_t)fd, EVFILT_WRITE, EV_DELETE, 0, 0, NULL);
        (void)kevent(p->kqfd, &ev, 1, NULL, 0, NULL);
    }
    return 0;
#else
    (void)p;
    (void)fd;
    return 0;
#endif
}

static void complete_waiter_locked(NplIoPoller *p, NplIoWaiter *w, int result,
                                   NplIoWaiter **vt_resumes)
{
    if (!claim_waiter_once(w)) return;
    npl_io_fd_t fd = w->fd;
    waiter_unlink_locked(p, w);
    (void)sync_fd_interest_locked(p, fd);
    w->result = result;
    if (w->is_vthread) {
        /* Reuse detached waiter node for zero-allocation resume delivery. */
        w->next = *vt_resumes;
        *vt_resumes = w;
    } else {
        pthread_cond_signal(&w->cond);
    }
}

static void flush_vt_resumes(NplIoWaiter *head)
{
    while (head) {
        NplIoWaiter *next = head->next;
        NplVirtualThread *vt = head->vt;
        int result = head->result;
        free(head);
        npl_vthread_io_resume(vt, result);
        head = next;
    }
}

static int compute_next_timeout_locked(const NplIoPoller *p, int64_t now_ms)
{
    int min_ms = -1;
    for (const NplIoWaiter *w = p->waiters_head; w; w = w->next) {
        if (!w->has_deadline) continue;
        int64_t diff = w->deadline_ms - now_ms;
        if (diff <= 0) return 0;
        int d = diff > 60000 ? 60000 : (int)diff;
        if (min_ms < 0 || d < min_ms) min_ms = d;
    }
    return min_ms;
}

static void expire_timeouts_locked(NplIoPoller *p, int64_t now_ms,
                                   NplIoWaiter **vt_resumes)
{
    NplIoWaiter *w = p->waiters_head;
    while (w) {
        NplIoWaiter *next = w->next;
        if (w->has_deadline && w->deadline_ms <= now_ms) {
            complete_waiter_locked(p, w, NPL_IO_RES_TIMEOUT, vt_resumes);
        }
        w = next;
    }
}

static void dispatch_fd_ready_locked(NplIoPoller *p, npl_io_fd_t fd,
                                     int ready_mask, int is_err,
                                     NplIoWaiter **vt_resumes)
{
    NplIoWaiter *w = p->waiters_head;
    while (w) {
        NplIoWaiter *next = w->next;
        if (w->fd == fd && (is_err || (w->events & ready_mask))) {
            complete_waiter_locked(p, w, NPL_IO_RES_READY, vt_resumes);
        }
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
}

static void *poller_main(void *arg)
{
    NplIoPoller *p = (NplIoPoller *)arg;
    (void)npl_thread_attach();
    npl_gc_exclude();

#ifdef _WIN32
    WSAPOLLFD *pfds = NULL;
    int pfds_cap = 0;
#elif defined(__linux__)
    struct epoll_event events[64];
#elif defined(__APPLE__)
    struct kevent events[64];
#else
    struct pollfd *pfds = NULL;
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

#ifdef _WIN32
        int needed = p->waiter_count + 1;
        if (needed > pfds_cap) {
            int ncap = needed < 32 ? 32 : needed * 2;
            WSAPOLLFD *grown = (WSAPOLLFD *)realloc(
                pfds, (size_t)ncap * sizeof(WSAPOLLFD));
            if (grown) { pfds = grown; pfds_cap = ncap; }
        }
        int nfds = 0;
        if (pfds && pfds_cap >= 1) {
            pfds[nfds].fd = p->wake_rd;
            pfds[nfds].events = POLLRDNORM;
            pfds[nfds].revents = 0;
            nfds++;
            NplIoWaiter *w = p->waiters_head;
            while (w) {
                NplIoWaiter *next = w->next;
                SHORT ev = 0;
                if (w->events & NPL_IO_READ) ev |= POLLRDNORM;
                if (w->events & NPL_IO_WRITE) ev |= POLLWRNORM;
                int merged = 0;
                for (int i = 1; i < nfds; i++) {
                    if (pfds[i].fd == (SOCKET)w->fd) {
                        pfds[i].events |= ev;
                        merged = 1;
                        break;
                    }
                }
                if (!merged) {
                    if (nfds < pfds_cap) {
                        pfds[nfds].fd = (SOCKET)w->fd;
                        pfds[nfds].events = ev;
                        pfds[nfds].revents = 0;
                        nfds++;
                    } else {
                        complete_waiter_locked(p, w, NPL_IO_RES_ERROR, &resumes);
                    }
                }
                w = next;
            }
        } else {
            while (p->waiters_head) {
                complete_waiter_locked(p, p->waiters_head, NPL_IO_RES_ERROR, &resumes);
            }
        }
        pthread_mutex_unlock(&p->lock);
        if (resumes) { flush_vt_resumes(resumes); resumes = NULL; }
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
                dispatch_fd_ready_locked(p, (npl_io_fd_t)pfds[i].fd, rmask, is_err,
                                         &resumes);
            }
            pthread_mutex_unlock(&p->lock);
        }
#elif defined(__linux__)
        pthread_mutex_unlock(&p->lock);
        if (resumes) { flush_vt_resumes(resumes); resumes = NULL; }
        int nready = epoll_wait(p->epfd, events, 64, timeout_ms);
        if (nready > 0) {
            pthread_mutex_lock(&p->lock);
            for (int i = 0; i < nready; i++) {
                if (events[i].data.fd == p->wake_fd) {
                    poller_drain_wakeup(p);
                    continue;
                }
                int rmask = 0;
                if (events[i].events & (EPOLLIN | EPOLLHUP | EPOLLRDHUP))
                    rmask |= NPL_IO_READ;
                if (events[i].events & EPOLLOUT)
                    rmask |= NPL_IO_WRITE;
                int is_err = (events[i].events & (EPOLLERR | EPOLLHUP)) != 0;
                dispatch_fd_ready_locked(p, (npl_io_fd_t)events[i].data.fd,
                                         rmask, is_err, &resumes);
            }
            pthread_mutex_unlock(&p->lock);
        }
#elif defined(__APPLE__)
        pthread_mutex_unlock(&p->lock);
        if (resumes) { flush_vt_resumes(resumes); resumes = NULL; }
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
                dispatch_fd_ready_locked(p, (npl_io_fd_t)events[i].ident,
                                         rmask, is_err, &resumes);
            }
            pthread_mutex_unlock(&p->lock);
        }
#else
        int needed = p->waiter_count + 1;
        if (needed > pfds_cap) {
            int ncap = needed < 32 ? 32 : needed * 2;
            struct pollfd *grown = (struct pollfd *)realloc(
                pfds, (size_t)ncap * sizeof(struct pollfd));
            if (grown) { pfds = grown; pfds_cap = ncap; }
        }
        int nfds = 0;
        if (pfds && pfds_cap >= 1) {
            pfds[nfds].fd = p->wake_pipe[0];
            pfds[nfds].events = POLLIN;
            pfds[nfds].revents = 0;
            nfds++;
            NplIoWaiter *w = p->waiters_head;
            while (w) {
                NplIoWaiter *next = w->next;
                if (nfds < pfds_cap) {
                    short ev = 0;
                    if (w->events & NPL_IO_READ) ev |= POLLIN;
                    if (w->events & NPL_IO_WRITE) ev |= POLLOUT;
                    pfds[nfds].fd = (int)w->fd;
                    pfds[nfds].events = ev;
                    pfds[nfds].revents = 0;
                    nfds++;
                } else {
                    complete_waiter_locked(p, w, NPL_IO_RES_ERROR, &resumes);
                }
                w = next;
            }
        } else {
            while (p->waiters_head) {
                complete_waiter_locked(p, p->waiters_head, NPL_IO_RES_ERROR, &resumes);
            }
        }
        pthread_mutex_unlock(&p->lock);
        if (resumes) { flush_vt_resumes(resumes); resumes = NULL; }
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
                dispatch_fd_ready_locked(p, (npl_io_fd_t)pfds[i].fd, rmask, is_err,
                                         &resumes);
            }
            pthread_mutex_unlock(&p->lock);
        }
#endif
        if (resumes) flush_vt_resumes(resumes);
    }

#if defined(_WIN32) || (!defined(__linux__) && !defined(__APPLE__))
    free(pfds);
#endif
    npl_gc_include();
    npl_thread_detach();
    return NULL;
}

static void poller_start_once(void)
{
    NplIoPoller *p = &g_poller;
#ifdef _WIN32
    if (init_win_wakeup(p) != 0) { poller_cleanup_resources(p); return; }
#elif defined(__linux__)
    p->epfd = epoll_create1(EPOLL_CLOEXEC);
    p->wake_fd = eventfd(0, EFD_NONBLOCK | EFD_CLOEXEC);
    if (p->epfd < 0 || p->wake_fd < 0) { poller_cleanup_resources(p); return; }
    struct epoll_event ev;
    memset(&ev, 0, sizeof(ev));
    ev.events = EPOLLIN;
    ev.data.fd = p->wake_fd;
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
    } else {
        poller_cleanup_resources(p);
    }
}

void npl_io_poller_init(void)
{
    pthread_once(&g_poller_once, poller_start_once);
}

void npl_io_poller_shutdown(void)
{
    NplIoPoller *p = &g_poller;
    pthread_mutex_lock(&p->lock);
    if (!p->started) {
        pthread_mutex_unlock(&p->lock);
        return;
    }
    p->shutdown = 1;
    __atomic_store_n(&p->ready, 0, __ATOMIC_RELEASE);
    NplIoWaiter *resumes = NULL;
    while (p->waiters_head) {
        complete_waiter_locked(p, p->waiters_head, NPL_IO_RES_CLOSED, &resumes);
    }
    pthread_mutex_unlock(&p->lock);
    poller_wakeup(p);
    npl_gc_exclude();
    (void)pthread_join(p->thread, NULL);
    npl_gc_include();
    p->started = 0;
    if (resumes) flush_vt_resumes(resumes);
    /* Release epfd / wake_fd / kqfd / the Win32 wakeup pair, and let a later
     * npl_io_poller_init start a fresh poller instead of handing back the
     * dead one pthread_once already ran. */
    poller_cleanup_resources(p);
    g_poller_once = (pthread_once_t)PTHREAD_ONCE_INIT;
}

int npl_io_poller_wait_native(npl_io_fd_t fd, int events, int timeout_ms)
{
    NplIoPoller *p = &g_poller;
    npl_io_poller_init();
    if (!__atomic_load_n(&p->ready, __ATOMIC_ACQUIRE))
        return NPL_IO_RES_ERROR;
    NplVal self_val = npl_thread_current_object();
    NplThread *self = (NplThread *)npl_header(self_val);
    if (__atomic_load_n(&self->cancel_requested, __ATOMIC_ACQUIRE))
        npl_safepoint_poll();
    if (__atomic_load_n(&self->interrupt_pending, __ATOMIC_ACQUIRE))
        return NPL_IO_RES_INTERRUPTED;

    NplIoWaiter w;
    memset(&w, 0, sizeof(w));
    w.fd = fd;
    w.events = events;
    w.has_deadline = timeout_ms >= 0;
    w.deadline_ms = timeout_ms >= 0 ? monotonic_now_ms() + timeout_ms : 0;
    w.is_vthread = 0;
    w.native_thread = self;
    pthread_cond_init(&w.cond, NULL);

    npl_gc_block_begin();
    pthread_mutex_lock(&p->lock);
    if (p->shutdown) {
        w.completed = 1;
        w.result = NPL_IO_RES_CLOSED;
    } else if (__atomic_load_n(&self->cancel_requested, __ATOMIC_ACQUIRE) ||
               __atomic_load_n(&self->interrupt_pending, __ATOMIC_ACQUIRE)) {
        w.completed = 1;
        w.result = NPL_IO_RES_INTERRUPTED;
    } else {
        waiter_link_locked(p, &w);
        if (sync_fd_interest_locked(p, fd) != 0) {
            waiter_unlink_locked(p, &w);
            w.completed = 1;
            w.result = NPL_IO_RES_ERROR;
        } else {
            poller_wakeup(p);
        }
        while (!__atomic_load_n(&w.completed, __ATOMIC_ACQUIRE)) {
            pthread_cond_wait(&w.cond, &p->lock);
        }
    }
    int res = w.result;
    pthread_mutex_unlock(&p->lock);
    npl_gc_block_end();

    pthread_cond_destroy(&w.cond);
    if (__atomic_load_n(&self->cancel_requested, __ATOMIC_ACQUIRE))
        npl_safepoint_poll();
    return res;
}

void npl_io_poller_register_vthread(npl_io_fd_t fd, int events, int timeout_ms,
                                    struct NplVirtualThread *vt)
{
    NplIoPoller *p = &g_poller;
    npl_io_poller_init();
    if (!__atomic_load_n(&p->ready, __ATOMIC_ACQUIRE)) {
        npl_vthread_io_resume(vt, NPL_IO_RES_ERROR);
        return;
    }
    NplIoWaiter *w = (NplIoWaiter *)calloc(1, sizeof(NplIoWaiter));
    if (!w) {
        npl_vthread_io_resume(vt, NPL_IO_RES_ERROR);
        return;
    }
    w->fd = fd;
    w->events = events;
    w->has_deadline = timeout_ms >= 0;
    w->deadline_ms = timeout_ms >= 0 ? monotonic_now_ms() + timeout_ms : 0;
    w->is_vthread = 1;
    w->vt = vt;

    pthread_mutex_lock(&p->lock);
    if (p->shutdown) {
        pthread_mutex_unlock(&p->lock);
        free(w);
        npl_vthread_io_resume(vt, NPL_IO_RES_CLOSED);
        return;
    }
    waiter_link_locked(p, w);
    if (sync_fd_interest_locked(p, fd) != 0) {
        waiter_unlink_locked(p, w);
        pthread_mutex_unlock(&p->lock);
        free(w);
        npl_vthread_io_resume(vt, NPL_IO_RES_ERROR);
        return;
    }
    pthread_mutex_unlock(&p->lock);
    poller_wakeup(p);
}

void npl_io_poller_cancel_fd(npl_io_fd_t fd)
{
    NplIoPoller *p = &g_poller;
    NplIoWaiter *resumes = NULL;
    pthread_mutex_lock(&p->lock);
    NplIoWaiter *w = p->waiters_head;
    while (w) {
        NplIoWaiter *next = w->next;
        if (w->fd == fd) {
            complete_waiter_locked(p, w, NPL_IO_RES_CLOSED, &resumes);
        }
        w = next;
    }
    pthread_mutex_unlock(&p->lock);
    if (resumes) flush_vt_resumes(resumes);
    poller_wakeup(p);
}

void npl_io_poller_wake_thread(void *thread_ptr)
{
    if (!thread_ptr) return;
    NplIoPoller *p = &g_poller;
    NplIoWaiter *resumes = NULL;
    pthread_mutex_lock(&p->lock);
    NplIoWaiter *w = p->waiters_head;
    while (w) {
        NplIoWaiter *next = w->next;
        if (!w->is_vthread && w->native_thread == thread_ptr) {
            complete_waiter_locked(p, w, NPL_IO_RES_INTERRUPTED, &resumes);
        }
        w = next;
    }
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
    NplIoWaiter *w = p->waiters_head;
    while (w) {
        NplIoWaiter *next = w->next;
        if (w->is_vthread && w->vt == vt) {
            complete_waiter_locked(p, w, NPL_IO_RES_INTERRUPTED, &resumes);
        }
        w = next;
    }
    pthread_mutex_unlock(&p->lock);
    if (resumes) flush_vt_resumes(resumes);
}

/* A fixnum is 62 bits, so an unchecked cast to int turns 2^32 into 0: that
 * reads as "expire immediately" for a timeout and as "register nothing" for
 * an events mask, and a waiter with no deadline then blocks forever. */
static int require_io_int(NplVal value, const char *who, const char *what)
{
    if (!npl_is_fixnum(value))
        npl_primitive_error(who, what, value);
    int64_t raw = npl_fixnum_value(value);
    if (raw < INT_MIN || raw > INT_MAX)
        npl_primitive_error(who, "integer out of range", value);
    return (int)raw;
}

static int require_io_events(NplVal value, const char *who)
{
    int events = require_io_int(value, who, "expected fixnum events");
    if (events == 0 || (events & ~(NPL_IO_READ | NPL_IO_WRITE)) != 0)
        npl_primitive_error(who, "expected IO-READ and/or IO-WRITE", value);
    return events;
}

static int require_io_timeout(NplVal value, const char *who)
{
    if (npl_is_false(value)) return -1;
    return require_io_int(value, who, "expected fixnum or #f timeout");
}

NplVal npl_io_arm_wait(NplVal fd_val, NplVal events_val, NplVal timeout_ms_val)
{
    if (!npl_is_fixnum(fd_val))
        npl_primitive_error("io-arm-wait", "expected fixnum fd", fd_val);
    int events = require_io_events(events_val, "io-arm-wait");
    int timeout_ms = require_io_timeout(timeout_ms_val, "io-arm-wait");
    NplVirtualThread *vt = (NplVirtualThread *)CTX->logical_thread;
    if (vt) {
        vt->io_wait_fd = (intptr_t)npl_fixnum_value(fd_val);
        vt->io_wait_events = events;
        vt->io_wait_timeout_ms = timeout_ms;
        vt->io_wait_armed = 1;
        vt->io_wait_cancelled = 0;
    }
    return npl_unspecified();
}

NplVal npl_io_wait_native_prim(NplVal fd_val, NplVal events_val,
                               NplVal timeout_ms_val)
{
    if (!npl_is_fixnum(fd_val))
        npl_primitive_error("io-wait-native", "expected fixnum fd", fd_val);
    int events = require_io_events(events_val, "io-wait-native");
    int timeout_ms = require_io_timeout(timeout_ms_val, "io-wait-native");
    int res = npl_io_poller_wait_native(
        (npl_io_fd_t)npl_fixnum_value(fd_val), events, timeout_ms);
    return npl_fixnum(res);
}
