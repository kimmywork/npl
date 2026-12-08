/*
 * io-poller.c — Cross-platform nonblocking I/O readiness poller.
 *
 * Dedicated background poller thread (npl_gc_exclude(), zero NPL allocations):
 *   - Linux:   epoll_create1 / epoll_wait + eventfd wakeup
 *   - macOS:   kqueue / kevent + EVFILT_USER wakeup
 *   - Windows: WSAPoll + loopback TCP wakeup socket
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
    NplVirtualThread *vt;
    int result;
} VtResumeItem;

static pthread_mutex_t g_poller_lock = PTHREAD_MUTEX_INITIALIZER;
static NplIoWaiter *g_waiters_head;
static NplIoWaiter *g_waiters_tail;
static int g_waiter_count;
static int g_poller_shutdown;
static int g_poller_started;
static pthread_t g_poller_thread;
static pthread_once_t g_poller_once = PTHREAD_ONCE_INIT;

#ifdef _WIN32
static SOCKET g_wake_rd = INVALID_SOCKET;
static SOCKET g_wake_wr = INVALID_SOCKET;
#elif defined(__linux__)
static int g_epfd = -1;
static int g_wake_fd = -1;
#elif defined(__APPLE__)
static int g_kqfd = -1;
#else
static int g_wake_pipe[2] = {-1, -1};
#endif

static int64_t monotonic_now_ms(void)
{
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (int64_t)ts.tv_sec * 1000 + (int64_t)(ts.tv_nsec / 1000000L);
}

static void waiter_link_locked(NplIoWaiter *w)
{
    w->prev = g_waiters_tail;
    w->next = NULL;
    if (g_waiters_tail) g_waiters_tail->next = w;
    else g_waiters_head = w;
    g_waiters_tail = w;
    g_waiter_count++;
}

static void waiter_unlink_locked(NplIoWaiter *w)
{
    if (w->prev) w->prev->next = w->next;
    else if (g_waiters_head == w) g_waiters_head = w->next;
    if (w->next) w->next->prev = w->prev;
    else if (g_waiters_tail == w) g_waiters_tail = w->prev;
    w->prev = NULL;
    w->next = NULL;
    g_waiter_count--;
}

static int claim_waiter_once(NplIoWaiter *w)
{
    int expected = 0;
    return __atomic_compare_exchange_n(
        &w->completed, &expected, 1, 0, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE);
}

static void poller_wakeup(void)
{
#ifdef _WIN32
    if (g_wake_wr != INVALID_SOCKET) {
        char b = 1;
        (void)send(g_wake_wr, &b, 1, 0);
    }
#elif defined(__linux__)
    if (g_wake_fd >= 0) {
        uint64_t one = 1;
        ssize_t r = write(g_wake_fd, &one, sizeof(one));
        (void)r;
    }
#elif defined(__APPLE__)
    if (g_kqfd >= 0) {
        struct kevent ev;
        EV_SET(&ev, 1, EVFILT_USER, 0, NOTE_TRIGGER, 0, NULL);
        (void)kevent(g_kqfd, &ev, 1, NULL, 0, NULL);
    }
#else
    if (g_wake_pipe[1] >= 0) {
        char b = 1;
        ssize_t r = write(g_wake_pipe[1], &b, 1);
        (void)r;
    }
#endif
}

static void poller_drain_wakeup(void)
{
#ifdef _WIN32
    char buf[64];
    while (recv(g_wake_rd, buf, (int)sizeof(buf), 0) > 0) {}
#elif defined(__linux__)
    uint64_t val = 0;
    while (read(g_wake_fd, &val, sizeof(val)) > 0) {}
#elif defined(__APPLE__)
    /* EV_CLEAR on EVFILT_USER auto-resets. */
#else
    char buf[64];
    while (read(g_wake_pipe[0], buf, sizeof(buf)) > 0) {}
#endif
}

#if defined(__linux__) || defined(__APPLE__)
static int aggregate_events_locked(npl_io_fd_t fd)
{
    int mask = 0;
    for (NplIoWaiter *w = g_waiters_head; w; w = w->next) {
        if (w->fd == fd) mask |= w->events;
    }
    return mask;
}
#endif

static void sync_fd_interest_locked(npl_io_fd_t fd)
{
#ifdef __linux__
    if (g_epfd < 0) return;
    int mask = aggregate_events_locked(fd);
    if (mask == 0) {
        (void)epoll_ctl(g_epfd, EPOLL_CTL_DEL, (int)fd, NULL);
        return;
    }
    struct epoll_event ev;
    memset(&ev, 0, sizeof(ev));
    ev.data.fd = (int)fd;
    if (mask & NPL_IO_READ) ev.events |= EPOLLIN;
    if (mask & NPL_IO_WRITE) ev.events |= EPOLLOUT;
    if (epoll_ctl(g_epfd, EPOLL_CTL_MOD, (int)fd, &ev) != 0 && errno == ENOENT) {
        (void)epoll_ctl(g_epfd, EPOLL_CTL_ADD, (int)fd, &ev);
    }
#elif defined(__APPLE__)
    if (g_kqfd < 0) return;
    int mask = aggregate_events_locked(fd);
    struct kevent evs[2];
    int n = 0;
    if (mask & NPL_IO_READ)
        EV_SET(&evs[n++], (uintptr_t)fd, EVFILT_READ, EV_ADD | EV_ENABLE, 0, 0, NULL);
    else
        EV_SET(&evs[n++], (uintptr_t)fd, EVFILT_READ, EV_DELETE, 0, 0, NULL);
    if (mask & NPL_IO_WRITE)
        EV_SET(&evs[n++], (uintptr_t)fd, EVFILT_WRITE, EV_ADD | EV_ENABLE, 0, 0, NULL);
    else
        EV_SET(&evs[n++], (uintptr_t)fd, EVFILT_WRITE, EV_DELETE, 0, 0, NULL);
    (void)kevent(g_kqfd, evs, n, NULL, 0, NULL);
#else
    (void)fd;
#endif
}

static void push_vt_resume(VtResumeItem **arr, int *count, int *cap,
                           NplVirtualThread *vt, int result)
{
    if (*count == *cap) {
        int ncap = *cap ? *cap * 2 : 16;
        VtResumeItem *grown = (VtResumeItem *)realloc(
            *arr, (size_t)ncap * sizeof(VtResumeItem));
        if (!grown) return;
        *arr = grown;
        *cap = ncap;
    }
    (*arr)[*count].vt = vt;
    (*arr)[*count].result = result;
    (*count)++;
}

static void complete_waiter_locked(NplIoWaiter *w, int result,
                                   VtResumeItem **resumes, int *rcount, int *rcap)
{
    if (!claim_waiter_once(w)) return;
    npl_io_fd_t fd = w->fd;
    waiter_unlink_locked(w);
    sync_fd_interest_locked(fd);
    w->result = result;
    if (w->is_vthread) {
        push_vt_resume(resumes, rcount, rcap, w->vt, result);
        free(w);
    } else {
        pthread_cond_signal(&w->cond);
    }
}

static void flush_vt_resumes(VtResumeItem *resumes, int count)
{
    for (int i = 0; i < count; i++) {
        npl_vthread_io_resume(resumes[i].vt, resumes[i].result);
    }
    free(resumes);
}

static int compute_next_timeout_locked(int64_t now_ms)
{
    int min_ms = -1;
    for (NplIoWaiter *w = g_waiters_head; w; w = w->next) {
        if (!w->has_deadline) continue;
        int64_t diff = w->deadline_ms - now_ms;
        if (diff <= 0) return 0;
        int d = diff > 60000 ? 60000 : (int)diff;
        if (min_ms < 0 || d < min_ms) min_ms = d;
    }
    return min_ms;
}

static void expire_timeouts_locked(int64_t now_ms,
                                   VtResumeItem **resumes, int *rcount, int *rcap)
{
    NplIoWaiter *w = g_waiters_head;
    while (w) {
        NplIoWaiter *next = w->next;
        if (w->has_deadline && w->deadline_ms <= now_ms) {
            complete_waiter_locked(w, NPL_IO_RES_TIMEOUT, resumes, rcount, rcap);
        }
        w = next;
    }
}

static void dispatch_fd_ready_locked(npl_io_fd_t fd, int ready_mask, int is_err,
                                     VtResumeItem **resumes, int *rcount, int *rcap)
{
    NplIoWaiter *w = g_waiters_head;
    while (w) {
        NplIoWaiter *next = w->next;
        if (w->fd == fd && (is_err || (w->events & ready_mask))) {
            int res = is_err ? NPL_IO_RES_READY : NPL_IO_RES_READY;
            complete_waiter_locked(w, res, resumes, rcount, rcap);
        }
        w = next;
    }
}

#ifdef _WIN32
static int init_win_wakeup(void)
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
    g_wake_wr = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    if (g_wake_wr == INVALID_SOCKET) {
        closesocket(listener);
        return -1;
    }
    if (connect(g_wake_wr, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
        closesocket(g_wake_wr);
        closesocket(listener);
        g_wake_wr = INVALID_SOCKET;
        return -1;
    }
    g_wake_rd = accept(listener, NULL, NULL);
    closesocket(listener);
    if (g_wake_rd == INVALID_SOCKET) {
        closesocket(g_wake_wr);
        g_wake_wr = INVALID_SOCKET;
        return -1;
    }
    u_long nb = 1;
    ioctlsocket(g_wake_rd, FIONBIO, &nb);
    ioctlsocket(g_wake_wr, FIONBIO, &nb);
    int nodelay = 1;
    (void)setsockopt(g_wake_wr, IPPROTO_TCP, TCP_NODELAY,
                     (const char *)&nodelay, sizeof(nodelay));
    (void)setsockopt(g_wake_rd, IPPROTO_TCP, TCP_NODELAY,
                     (const char *)&nodelay, sizeof(nodelay));
    return 0;
}
#endif

static void *poller_main(void *arg)
{
    (void)arg;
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
        VtResumeItem *resumes = NULL;
        int rcount = 0, rcap = 0;

        pthread_mutex_lock(&g_poller_lock);
        if (g_poller_shutdown) {
            pthread_mutex_unlock(&g_poller_lock);
            break;
        }
        int64_t now = monotonic_now_ms();
        expire_timeouts_locked(now, &resumes, &rcount, &rcap);
        int timeout_ms = compute_next_timeout_locked(now);

#ifdef _WIN32
        int needed = g_waiter_count + 1;
        if (needed > pfds_cap) {
            int ncap = needed < 32 ? 32 : needed * 2;
            WSAPOLLFD *grown = (WSAPOLLFD *)realloc(
                pfds, (size_t)ncap * sizeof(WSAPOLLFD));
            if (grown) {
                pfds = grown;
                pfds_cap = ncap;
            }
        }
        int nfds = 0;
        if (pfds) {
            pfds[nfds].fd = g_wake_rd;
            pfds[nfds].events = POLLRDNORM;
            pfds[nfds].revents = 0;
            nfds++;
            for (NplIoWaiter *w = g_waiters_head; w && nfds < pfds_cap; w = w->next) {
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
                    pfds[nfds].fd = (SOCKET)w->fd;
                    pfds[nfds].events = ev;
                    pfds[nfds].revents = 0;
                    nfds++;
                }
            }
        }
        pthread_mutex_unlock(&g_poller_lock);
        if (rcount > 0) {
            flush_vt_resumes(resumes, rcount);
            resumes = NULL;
            rcount = rcap = 0;
        }
        int nready = pfds ? WSAPoll(pfds, (ULONG)nfds, timeout_ms) : 0;
        if (nready > 0) {
            if (pfds[0].revents & POLLRDNORM) poller_drain_wakeup();
            pthread_mutex_lock(&g_poller_lock);
            for (int i = 1; i < nfds; i++) {
                SHORT rev = pfds[i].revents;
                if (!rev) continue;
                int rmask = 0;
                if (rev & (POLLRDNORM | POLLHUP)) rmask |= NPL_IO_READ;
                if (rev & POLLWRNORM) rmask |= NPL_IO_WRITE;
                int is_err = (rev & (POLLERR | POLLNVAL | POLLHUP)) != 0;
                dispatch_fd_ready_locked((npl_io_fd_t)pfds[i].fd, rmask, is_err,
                                         &resumes, &rcount, &rcap);
            }
            pthread_mutex_unlock(&g_poller_lock);
        }
#elif defined(__linux__)
        pthread_mutex_unlock(&g_poller_lock);
        if (rcount > 0) {
            flush_vt_resumes(resumes, rcount);
            resumes = NULL;
            rcount = rcap = 0;
        }
        int nready = epoll_wait(g_epfd, events, 64, timeout_ms);
        if (nready > 0) {
            pthread_mutex_lock(&g_poller_lock);
            for (int i = 0; i < nready; i++) {
                if (events[i].data.fd == g_wake_fd) {
                    poller_drain_wakeup();
                    continue;
                }
                int rmask = 0;
                if (events[i].events & (EPOLLIN | EPOLLHUP | EPOLLRDHUP))
                    rmask |= NPL_IO_READ;
                if (events[i].events & EPOLLOUT)
                    rmask |= NPL_IO_WRITE;
                int is_err = (events[i].events & (EPOLLERR | EPOLLHUP)) != 0;
                dispatch_fd_ready_locked((npl_io_fd_t)events[i].data.fd,
                                         rmask, is_err,
                                         &resumes, &rcount, &rcap);
            }
            pthread_mutex_unlock(&g_poller_lock);
        }
#elif defined(__APPLE__)
        pthread_mutex_unlock(&g_poller_lock);
        if (rcount > 0) {
            flush_vt_resumes(resumes, rcount);
            resumes = NULL;
            rcount = rcap = 0;
        }
        struct timespec ts;
        struct timespec *tsp = NULL;
        if (timeout_ms >= 0) {
            ts.tv_sec = timeout_ms / 1000;
            ts.tv_nsec = (long)(timeout_ms % 1000) * 1000000L;
            tsp = &ts;
        }
        int nready = kevent(g_kqfd, NULL, 0, events, 64, tsp);
        if (nready > 0) {
            pthread_mutex_lock(&g_poller_lock);
            for (int i = 0; i < nready; i++) {
                if (events[i].filter == EVFILT_USER) continue;
                int rmask = 0;
                if (events[i].filter == EVFILT_READ) rmask |= NPL_IO_READ;
                if (events[i].filter == EVFILT_WRITE) rmask |= NPL_IO_WRITE;
                int is_err = (events[i].flags & (EV_EOF | EV_ERROR)) != 0;
                dispatch_fd_ready_locked((npl_io_fd_t)events[i].ident,
                                         rmask, is_err,
                                         &resumes, &rcount, &rcap);
            }
            pthread_mutex_unlock(&g_poller_lock);
        }
#else
        /* Portable POSIX poll fallback. */
        int needed = g_waiter_count + 1;
        if (needed > pfds_cap) {
            int ncap = needed < 32 ? 32 : needed * 2;
            struct pollfd *grown = (struct pollfd *)realloc(
                pfds, (size_t)ncap * sizeof(struct pollfd));
            if (grown) { pfds = grown; pfds_cap = ncap; }
        }
        int nfds = 0;
        if (pfds) {
            pfds[nfds].fd = g_wake_pipe[0];
            pfds[nfds].events = POLLIN;
            pfds[nfds].revents = 0;
            nfds++;
            for (NplIoWaiter *w = g_waiters_head; w && nfds < pfds_cap; w = w->next) {
                short ev = 0;
                if (w->events & NPL_IO_READ) ev |= POLLIN;
                if (w->events & NPL_IO_WRITE) ev |= POLLOUT;
                pfds[nfds].fd = (int)w->fd;
                pfds[nfds].events = ev;
                pfds[nfds].revents = 0;
                nfds++;
            }
        }
        pthread_mutex_unlock(&g_poller_lock);
        if (rcount > 0) {
            flush_vt_resumes(resumes, rcount);
            resumes = NULL;
            rcount = rcap = 0;
        }
        int nready = pfds ? poll(pfds, (nfds_t)nfds, timeout_ms) : 0;
        if (nready > 0) {
            if (pfds[0].revents & POLLIN) poller_drain_wakeup();
            pthread_mutex_lock(&g_poller_lock);
            for (int i = 1; i < nfds; i++) {
                if (!pfds[i].revents) continue;
                int rmask = 0;
                if (pfds[i].revents & (POLLIN | POLLHUP)) rmask |= NPL_IO_READ;
                if (pfds[i].revents & POLLOUT) rmask |= NPL_IO_WRITE;
                int is_err = (pfds[i].revents & (POLLERR | POLLNVAL | POLLHUP)) != 0;
                dispatch_fd_ready_locked((npl_io_fd_t)pfds[i].fd, rmask, is_err,
                                         &resumes, &rcount, &rcap);
            }
            pthread_mutex_unlock(&g_poller_lock);
        }
#endif
        if (rcount > 0) flush_vt_resumes(resumes, rcount);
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
#ifdef _WIN32
    if (init_win_wakeup() != 0) return;
#elif defined(__linux__)
    g_epfd = epoll_create1(EPOLL_CLOEXEC);
    g_wake_fd = eventfd(0, EFD_NONBLOCK | EFD_CLOEXEC);
    if (g_epfd < 0 || g_wake_fd < 0) return;
    struct epoll_event ev;
    memset(&ev, 0, sizeof(ev));
    ev.events = EPOLLIN;
    ev.data.fd = g_wake_fd;
    (void)epoll_ctl(g_epfd, EPOLL_CTL_ADD, g_wake_fd, &ev);
#elif defined(__APPLE__)
    g_kqfd = kqueue();
    if (g_kqfd < 0) return;
    struct kevent ev;
    EV_SET(&ev, 1, EVFILT_USER, EV_ADD | EV_CLEAR, 0, 0, NULL);
    (void)kevent(g_kqfd, &ev, 1, NULL, 0, NULL);
#else
    if (pipe(g_wake_pipe) != 0) return;
    fcntl(g_wake_pipe[0], F_SETFL, O_NONBLOCK);
    fcntl(g_wake_pipe[1], F_SETFL, O_NONBLOCK);
#endif
    if (pthread_create(&g_poller_thread, NULL, poller_main, NULL) == 0) {
        g_poller_started = 1;
    }
}

void npl_io_poller_init(void)
{
    pthread_once(&g_poller_once, poller_start_once);
}

void npl_io_poller_shutdown(void)
{
    pthread_mutex_lock(&g_poller_lock);
    if (!g_poller_started) {
        pthread_mutex_unlock(&g_poller_lock);
        return;
    }
    g_poller_shutdown = 1;
    VtResumeItem *resumes = NULL;
    int rcount = 0, rcap = 0;
    while (g_waiters_head) {
        complete_waiter_locked(g_waiters_head, NPL_IO_RES_CLOSED,
                               &resumes, &rcount, &rcap);
    }
    pthread_mutex_unlock(&g_poller_lock);
    poller_wakeup();
    npl_gc_exclude();
    (void)pthread_join(g_poller_thread, NULL);
    npl_gc_include();
    g_poller_started = 0;
    if (rcount > 0) flush_vt_resumes(resumes, rcount);
}

int npl_io_poller_wait_native(npl_io_fd_t fd, int events, int timeout_ms)
{
    npl_io_poller_init();
    NplVal self_val = npl_thread_current_object();
    NplThread *self = (NplThread *)npl_header(self_val);
    if (self->cancel_requested) npl_safepoint_poll();
    if (self->interrupt_pending) return NPL_IO_RES_INTERRUPTED;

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
    pthread_mutex_lock(&g_poller_lock);
    if (self->cancel_requested || self->interrupt_pending) {
        w.completed = 1;
        w.result = NPL_IO_RES_INTERRUPTED;
    } else {
        waiter_link_locked(&w);
        sync_fd_interest_locked(fd);
        poller_wakeup();
        while (!__atomic_load_n(&w.completed, __ATOMIC_ACQUIRE)) {
            pthread_cond_wait(&w.cond, &g_poller_lock);
        }
    }
    int res = w.result;
    pthread_mutex_unlock(&g_poller_lock);
    npl_gc_block_end();

    pthread_cond_destroy(&w.cond);
    if (self->cancel_requested) npl_safepoint_poll();
    return res;
}

void npl_io_poller_register_vthread(npl_io_fd_t fd, int events, int timeout_ms,
                                    struct NplVirtualThread *vt)
{
    npl_io_poller_init();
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

    pthread_mutex_lock(&g_poller_lock);
    if (g_poller_shutdown) {
        pthread_mutex_unlock(&g_poller_lock);
        free(w);
        npl_vthread_io_resume(vt, NPL_IO_RES_CLOSED);
        return;
    }
    waiter_link_locked(w);
    sync_fd_interest_locked(fd);
    pthread_mutex_unlock(&g_poller_lock);
    poller_wakeup();
}

void npl_io_poller_cancel_fd(npl_io_fd_t fd)
{
    VtResumeItem *resumes = NULL;
    int rcount = 0, rcap = 0;
    pthread_mutex_lock(&g_poller_lock);
    NplIoWaiter *w = g_waiters_head;
    while (w) {
        NplIoWaiter *next = w->next;
        if (w->fd == fd) {
            complete_waiter_locked(w, NPL_IO_RES_CLOSED,
                                   &resumes, &rcount, &rcap);
        }
        w = next;
    }
    pthread_mutex_unlock(&g_poller_lock);
    if (rcount > 0) flush_vt_resumes(resumes, rcount);
    poller_wakeup();
}

void npl_io_poller_wake_thread(void *thread_ptr)
{
    if (!thread_ptr) return;
    VtResumeItem *resumes = NULL;
    int rcount = 0, rcap = 0;
    pthread_mutex_lock(&g_poller_lock);
    NplIoWaiter *w = g_waiters_head;
    while (w) {
        NplIoWaiter *next = w->next;
        if (!w->is_vthread && w->native_thread == thread_ptr) {
            complete_waiter_locked(w, NPL_IO_RES_INTERRUPTED,
                                   &resumes, &rcount, &rcap);
        }
        w = next;
    }
    pthread_mutex_unlock(&g_poller_lock);
    if (rcount > 0) flush_vt_resumes(resumes, rcount);
}

NplVal npl_io_arm_wait(NplVal fd_val, NplVal events_val, NplVal timeout_ms_val)
{
    if (!npl_is_fixnum(fd_val))
        npl_primitive_error("io-arm-wait", "expected fixnum fd", fd_val);
    if (!npl_is_fixnum(events_val))
        npl_primitive_error("io-arm-wait", "expected fixnum events", events_val);
    int timeout_ms = -1;
    if (!npl_is_false(timeout_ms_val)) {
        if (!npl_is_fixnum(timeout_ms_val))
            npl_primitive_error("io-arm-wait", "expected fixnum or #f timeout",
                                timeout_ms_val);
        timeout_ms = (int)npl_fixnum_value(timeout_ms_val);
    }
    NplVirtualThread *vt = (NplVirtualThread *)CTX->logical_thread;
    if (vt) {
        vt->io_wait_fd = (intptr_t)npl_fixnum_value(fd_val);
        vt->io_wait_events = (int)npl_fixnum_value(events_val);
        vt->io_wait_timeout_ms = timeout_ms;
        vt->io_wait_armed = 1;
    }
    return npl_unspecified();
}

NplVal npl_io_wait_native_prim(NplVal fd_val, NplVal events_val,
                               NplVal timeout_ms_val)
{
    if (!npl_is_fixnum(fd_val))
        npl_primitive_error("io-wait-native", "expected fixnum fd", fd_val);
    if (!npl_is_fixnum(events_val))
        npl_primitive_error("io-wait-native", "expected fixnum events", events_val);
    int timeout_ms = -1;
    if (!npl_is_false(timeout_ms_val)) {
        if (!npl_is_fixnum(timeout_ms_val))
            npl_primitive_error("io-wait-native", "expected fixnum or #f timeout",
                                timeout_ms_val);
        timeout_ms = (int)npl_fixnum_value(timeout_ms_val);
    }
    int res = npl_io_poller_wait_native(
        (npl_io_fd_t)npl_fixnum_value(fd_val),
        (int)npl_fixnum_value(events_val),
        timeout_ms);
    return npl_fixnum(res);
}
