/*
 * poll_set.c — Cross-platform poll-set and cross-thread waker for (npl net).
 *
 * Linux:  epoll_create1 + eventfd (level-triggered)
 * macOS:  kqueue + nonblocking pipe (level-triggered)
 *
 * Each poll-set exposes its kernel multiplexer descriptor (epfd / kqfd),
 * which is itself pollable by runtime/io-poller.c. Virtual threads park on
 * that descriptor without blocking carriers; native threads block with
 * npl_gc_block_begin/end via npl_io_poller_wait_native.
 */
#define _POSIX_C_SOURCE 200809L

#include "net_internal.h"
#include "io-poller.h"
#include "virtual-thread-sched.h"

#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#ifndef _WIN32
#include <unistd.h>
#ifdef __linux__
#include <sys/epoll.h>
#include <sys/eventfd.h>
#elif defined(__APPLE__)
#include <sys/event.h>
#endif
#endif

#define PS_EV_READ  1
#define PS_EV_WRITE 2

#define HANDLE_IDX(h)      ((int)((uint64_t)(h) & 0xFFFFFu))
#define HANDLE_GEN(h)      ((uint64_t)(h) >> 20)
#define MAKE_HANDLE(g, i)  ((int64_t)(((g) << 20) | ((uint64_t)(i) & 0xFFFFFu)))

/* ---------- Monotonic clock helper ---------- */

NplVal npl_net_monotonic_ms(NplVal ignored)
{
    (void)ignored;
#ifdef _WIN32
    return npl_fixnum((int64_t)GetTickCount64());
#else
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    int64_t ms = (int64_t)ts.tv_sec * 1000 + (int64_t)(ts.tv_nsec / 1000000L);
    return npl_fixnum(ms);
#endif
}

/* ---------- Lock-free, async-signal-safe Waker ---------- */

#define WAKER_MAX_SLOTS 4096

typedef struct {
    uint64_t gen;
    int signaled;
    int closed;
    int active_users;
    int fds_closed;
#ifdef __linux__
    int efd;
#elif !defined(_WIN32)
    int pipefd[2];
#endif
} NplWaker;

static pthread_mutex_t g_waker_alloc_lock = PTHREAD_MUTEX_INITIALIZER;
static NplWaker *g_wakers[WAKER_MAX_SLOTS];
static uint64_t g_waker_next_gen = 1;

static void set_fd_nonblock_cloexec(int fd)
{
#ifndef _WIN32
    int fl = fcntl(fd, F_GETFL, 0);
    if (fl >= 0) (void)fcntl(fd, F_SETFL, fl | O_NONBLOCK);
    int dfl = fcntl(fd, F_GETFD, 0);
    if (dfl >= 0) (void)fcntl(fd, F_SETFD, dfl | FD_CLOEXEC);
#else
    (void)fd;
#endif
}

static int waker_read_fd(const NplWaker *w)
{
#ifdef __linux__
    return w->efd;
#elif !defined(_WIN32)
    return w->pipefd[0];
#else
    (void)w;
    return -1;
#endif
}

static void waker_signal_fd(NplWaker *w)
{
#ifdef __linux__
    uint64_t one = 1;
    ssize_t r;
    do {
        r = write(w->efd, &one, sizeof(one));
    } while (r < 0 && errno == EINTR);
    (void)r;
#elif !defined(_WIN32)
    char b = 1;
    ssize_t r;
    do {
        r = write(w->pipefd[1], &b, 1);
    } while (r < 0 && errno == EINTR);
    (void)r;
#else
    (void)w;
#endif
}

static void waker_drain_fd(NplWaker *w)
{
#ifdef __linux__
    uint64_t val = 0;
    while (read(w->efd, &val, sizeof(val)) > 0) {}
#elif !defined(_WIN32)
    char buf[64];
    while (read(w->pipefd[0], buf, sizeof(buf)) > 0) {}
#else
    (void)w;
#endif
}

static void waker_close_fds_once(NplWaker *w)
{
    if (__atomic_exchange_n(&w->fds_closed, 1, __ATOMIC_ACQ_REL) == 0) {
#ifdef __linux__
        if (w->efd >= 0) { close(w->efd); w->efd = -1; }
#elif !defined(_WIN32)
        if (w->pipefd[0] >= 0) { close(w->pipefd[0]); w->pipefd[0] = -1; }
        if (w->pipefd[1] >= 0) { close(w->pipefd[1]); w->pipefd[1] = -1; }
#else
        (void)w;
#endif
    }
}

static NplWaker *waker_acquire(int64_t handle)
{
    int idx = HANDLE_IDX(handle);
    uint64_t gen = HANDLE_GEN(handle);
    if (handle <= 0 || idx <= 0 || idx >= WAKER_MAX_SLOTS) return NULL;
    NplWaker *w = __atomic_load_n(&g_wakers[idx], __ATOMIC_ACQUIRE);
    if (!w) return NULL;
    __atomic_add_fetch(&w->active_users, 1, __ATOMIC_ACQ_REL);
    if (__atomic_load_n(&w->closed, __ATOMIC_ACQUIRE) ||
        __atomic_load_n(&w->gen, __ATOMIC_ACQUIRE) != gen) {
        if (__atomic_sub_fetch(&w->active_users, 1, __ATOMIC_ACQ_REL) == 0 &&
            __atomic_load_n(&w->closed, __ATOMIC_ACQUIRE)) {
            waker_close_fds_once(w);
        }
        return NULL;
    }
    return w;
}

static void waker_release(NplWaker *w)
{
    if (!w) return;
    if (__atomic_sub_fetch(&w->active_users, 1, __ATOMIC_ACQ_REL) == 0 &&
        __atomic_load_n(&w->closed, __ATOMIC_ACQUIRE)) {
        waker_close_fds_once(w);
    }
}

NplVal npl_net_waker_create(NplVal ignored)
{
    (void)ignored;
#ifdef _WIN32
    npl_primitive_error("make-waker", "waker not supported on this platform", npl_false());
#else
#ifdef __linux__
    int efd = eventfd(0, EFD_NONBLOCK | EFD_CLOEXEC);
    if (efd < 0)
        npl_primitive_error("make-waker", "eventfd failed", npl_fixnum(errno));
#else
    int pipefd[2];
    if (pipe(pipefd) < 0)
        npl_primitive_error("make-waker", "pipe failed", npl_fixnum(errno));
    set_fd_nonblock_cloexec(pipefd[0]);
    set_fd_nonblock_cloexec(pipefd[1]);
#endif
    pthread_mutex_lock(&g_waker_alloc_lock);
    int idx = -1;
    for (int i = 1; i < WAKER_MAX_SLOTS; i++) {
        NplWaker *slot = g_wakers[i];
        if (!slot) {
            idx = i;
            break;
        }
        if (__atomic_load_n(&slot->closed, __ATOMIC_ACQUIRE) &&
            __atomic_load_n(&slot->active_users, __ATOMIC_ACQUIRE) == 0 &&
            __atomic_load_n(&slot->fds_closed, __ATOMIC_ACQUIRE)) {
            idx = i;
            break;
        }
    }
    if (idx < 0) {
        pthread_mutex_unlock(&g_waker_alloc_lock);
#ifdef __linux__
        close(efd);
#else
        close(pipefd[0]);
        close(pipefd[1]);
#endif
        npl_primitive_error("make-waker", "waker table capacity exceeded", npl_false());
    }
    NplWaker *w = g_wakers[idx];
    if (!w) {
        w = (NplWaker *)calloc(1, sizeof(NplWaker));
        if (!w) {
            pthread_mutex_unlock(&g_waker_alloc_lock);
#ifdef __linux__
            close(efd);
#else
            close(pipefd[0]);
            close(pipefd[1]);
#endif
            npl_runtime_oom_internal();
        }
        __atomic_store_n(&w->closed, 1, __ATOMIC_RELAXED);
        __atomic_store_n(&g_wakers[idx], w, __ATOMIC_RELEASE);
    }
    uint64_t gen = g_waker_next_gen++;
#ifdef __linux__
    w->efd = efd;
#else
    w->pipefd[0] = pipefd[0];
    w->pipefd[1] = pipefd[1];
#endif
    __atomic_store_n(&w->signaled, 0, __ATOMIC_RELAXED);
    __atomic_store_n(&w->fds_closed, 0, __ATOMIC_RELAXED);
    __atomic_store_n(&w->gen, gen, __ATOMIC_RELAXED);
    __atomic_store_n(&w->closed, 0, __ATOMIC_RELEASE);
    pthread_mutex_unlock(&g_waker_alloc_lock);
    return npl_fixnum(MAKE_HANDLE(gen, idx));
#endif
}

/* Lock-free, async-signal-safe, zero heap allocation. */
NplVal npl_net_waker_set(NplVal handle_val)
{
    int64_t h = npl_net_require_handle(handle_val, "waker-set!");
    NplWaker *w = waker_acquire(h);
    if (!w) return npl_unspecified();
    __atomic_store_n(&w->signaled, 1, __ATOMIC_RELEASE);
    waker_signal_fd(w);
    waker_release(w);
    return npl_unspecified();
}

NplVal npl_net_waker_clear(NplVal handle_val)
{
    int64_t h = npl_net_require_handle(handle_val, "waker-clear!");
    NplWaker *w = waker_acquire(h);
    if (!w) return npl_unspecified();
    __atomic_store_n(&w->signaled, 0, __ATOMIC_SEQ_CST);
    waker_drain_fd(w);
    /* If a concurrent waker-set! raced with the drain, re-signal the fd so
     * no wakeup is ever lost. */
    if (__atomic_load_n(&w->signaled, __ATOMIC_ACQUIRE))
        waker_signal_fd(w);
    waker_release(w);
    return npl_unspecified();
}

NplVal npl_net_waker_signaled(NplVal handle_val)
{
    int64_t h = npl_net_require_handle(handle_val, "waker-signaled?");
    NplWaker *w = waker_acquire(h);
    if (!w) return npl_false();
    int sig = __atomic_load_n(&w->signaled, __ATOMIC_ACQUIRE);
    waker_release(w);
    return sig ? npl_true() : npl_false();
}

NplVal npl_net_waker_close(NplVal handle_val)
{
    int64_t h = npl_net_require_handle(handle_val, "waker-close!");
    int idx = HANDLE_IDX(h);
    uint64_t gen = HANDLE_GEN(h);
    if (h <= 0 || idx <= 0 || idx >= WAKER_MAX_SLOTS) return npl_unspecified();
    pthread_mutex_lock(&g_waker_alloc_lock);
    NplWaker *w = g_wakers[idx];
    if (w && w->gen == gen && !__atomic_load_n(&w->closed, __ATOMIC_ACQUIRE)) {
        __atomic_store_n(&w->closed, 1, __ATOMIC_SEQ_CST);
        if (__atomic_load_n(&w->active_users, __ATOMIC_SEQ_CST) == 0) {
            waker_close_fds_once(w);
        }
    }
    pthread_mutex_unlock(&g_waker_alloc_lock);
    return npl_unspecified();
}

/* ---------- Poll-Set ---------- */

typedef struct {
    int64_t sock_handle;
    os_sock_t fd;
    int events;
    NplNetSlot *lease; /* held only across poll-set-wait! */
} PsSockEntry;

typedef struct {
    int64_t waker_handle;
    int fd;
} PsWakerEntry;

typedef struct {
    uint64_t gen;
    int closed;
#ifdef __linux__
    int epfd;
    int wake_fd;
#elif defined(__APPLE__)
    int kqfd;
    int wake_pipe[2];
#endif
    PsSockEntry *socks;
    int sock_len;
    int sock_cap;
    PsWakerEntry *wakers;
    int waker_len;
    int waker_cap;
} NplPollSet;

static pthread_mutex_t g_ps_lock = PTHREAD_MUTEX_INITIALIZER;
static NplPollSet **g_ps_table = NULL;
static int g_ps_cap = 0;
static uint64_t g_ps_next_gen = 1;

static void ps_poke_internal(NplPollSet *ps)
{
#ifdef __linux__
    if (ps->wake_fd >= 0) {
        uint64_t one = 1;
        ssize_t r = write(ps->wake_fd, &one, sizeof(one));
        (void)r;
    }
#elif defined(__APPLE__)
    if (ps->wake_pipe[1] >= 0) {
        char b = 1;
        ssize_t r = write(ps->wake_pipe[1], &b, 1);
        (void)r;
    }
#else
    (void)ps;
#endif
}

static void ps_drain_internal(NplPollSet *ps)
{
#ifdef __linux__
    if (ps->wake_fd >= 0) {
        uint64_t v = 0;
        while (read(ps->wake_fd, &v, sizeof(v)) > 0) {}
    }
#elif defined(__APPLE__)
    if (ps->wake_pipe[0] >= 0) {
        char buf[64];
        while (read(ps->wake_pipe[0], buf, sizeof(buf)) > 0) {}
    }
#else
    (void)ps;
#endif
}

void npl_net_pollset_notify_close(int64_t sock_handle)
{
    pthread_mutex_lock(&g_ps_lock);
    for (int i = 1; i < g_ps_cap; i++) {
        NplPollSet *ps = g_ps_table[i];
        if (!ps || ps->closed) continue;
        for (int j = 0; j < ps->sock_len; j++) {
            if (ps->socks[j].sock_handle == sock_handle) {
                ps_poke_internal(ps);
                break;
            }
        }
    }
    pthread_mutex_unlock(&g_ps_lock);
}

static NplPollSet *ps_lookup_locked(int64_t handle)
{
    int idx = HANDLE_IDX(handle);
    uint64_t gen = HANDLE_GEN(handle);
    if (handle <= 0 || idx <= 0 || idx >= g_ps_cap) return NULL;
    NplPollSet *ps = g_ps_table[idx];
    if (!ps || ps->gen != gen || ps->closed) return NULL;
    return ps;
}

static NplPollSet *ps_require(int64_t handle, const char *who)
{
    pthread_mutex_lock(&g_ps_lock);
    NplPollSet *ps = ps_lookup_locked(handle);
    pthread_mutex_unlock(&g_ps_lock);
    if (!ps) npl_primitive_error(who, "poll-set is closed or invalid", npl_fixnum(handle));
    return ps;
}

static int ps_backend_ctl(NplPollSet *ps, int fd, int events, int is_add, int is_del)
{
#ifdef __linux__
    if (is_del) {
        (void)epoll_ctl(ps->epfd, EPOLL_CTL_DEL, fd, NULL);
        return 0;
    }
    struct epoll_event ev;
    memset(&ev, 0, sizeof(ev));
    ev.events = 0;
    if (events & PS_EV_READ) ev.events |= EPOLLIN | EPOLLRDHUP;
    if (events & PS_EV_WRITE) ev.events |= EPOLLOUT;
    ev.data.fd = fd;
    int op = is_add ? EPOLL_CTL_ADD : EPOLL_CTL_MOD;
    if (epoll_ctl(ps->epfd, op, fd, &ev) < 0) {
        if (is_add && errno == EEXIST)
            return epoll_ctl(ps->epfd, EPOLL_CTL_MOD, fd, &ev);
        if (!is_add && errno == ENOENT)
            return epoll_ctl(ps->epfd, EPOLL_CTL_ADD, fd, &ev);
        return -1;
    }
    return 0;
#elif defined(__APPLE__)
    struct kevent ev;
    if (is_del) {
        /* Delete each filter independently so ENOENT on one does not abort the other. */
        EV_SET(&ev, fd, EVFILT_READ, EV_DELETE, 0, 0, NULL);
        (void)kevent(ps->kqfd, &ev, 1, NULL, 0, NULL);
        EV_SET(&ev, fd, EVFILT_WRITE, EV_DELETE, 0, 0, NULL);
        (void)kevent(ps->kqfd, &ev, 1, NULL, 0, NULL);
        return 0;
    }
    int added_read = 0;
    if (events & PS_EV_READ) {
        EV_SET(&ev, fd, EVFILT_READ, EV_ADD | EV_ENABLE, 0, 0, NULL);
        if (kevent(ps->kqfd, &ev, 1, NULL, 0, NULL) < 0) return -1;
        added_read = 1;
    } else if (!is_add) {
        EV_SET(&ev, fd, EVFILT_READ, EV_DELETE, 0, 0, NULL);
        if (kevent(ps->kqfd, &ev, 1, NULL, 0, NULL) < 0 && errno != ENOENT) return -1;
    }
    if (events & PS_EV_WRITE) {
        EV_SET(&ev, fd, EVFILT_WRITE, EV_ADD | EV_ENABLE, 0, 0, NULL);
        if (kevent(ps->kqfd, &ev, 1, NULL, 0, NULL) < 0) {
            if (is_add && added_read) {
                EV_SET(&ev, fd, EVFILT_READ, EV_DELETE, 0, 0, NULL);
                (void)kevent(ps->kqfd, &ev, 1, NULL, 0, NULL);
            }
            return -1;
        }
    } else if (!is_add) {
        EV_SET(&ev, fd, EVFILT_WRITE, EV_DELETE, 0, 0, NULL);
        if (kevent(ps->kqfd, &ev, 1, NULL, 0, NULL) < 0 && errno != ENOENT) return -1;
    }
    return 0;
#else
    (void)ps; (void)fd; (void)events; (void)is_add; (void)is_del;
    return -1;
#endif
}

NplVal npl_net_ps_create(NplVal ignored)
{
    (void)ignored;
#if !defined(__linux__) && !defined(__APPLE__)
    npl_primitive_error("make-poll-set", "poll-set not supported on this platform", npl_false());
#else
    NplPollSet *ps = (NplPollSet *)calloc(1, sizeof(NplPollSet));
    if (!ps) npl_runtime_oom_internal();
#ifdef __linux__
    ps->epfd = epoll_create1(EPOLL_CLOEXEC);
    if (ps->epfd < 0) {
        free(ps);
        npl_primitive_error("make-poll-set", "epoll_create1 failed", npl_fixnum(errno));
    }
    ps->wake_fd = eventfd(0, EFD_NONBLOCK | EFD_CLOEXEC);
    if (ps->wake_fd < 0) {
        close(ps->epfd);
        free(ps);
        npl_primitive_error("make-poll-set", "eventfd failed", npl_fixnum(errno));
    }
    struct epoll_event wev;
    memset(&wev, 0, sizeof(wev));
    wev.events = EPOLLIN;
    wev.data.fd = ps->wake_fd;
    if (epoll_ctl(ps->epfd, EPOLL_CTL_ADD, ps->wake_fd, &wev) < 0) {
        int err = errno;
        close(ps->wake_fd);
        close(ps->epfd);
        free(ps);
        npl_primitive_error("make-poll-set", "epoll_ctl wake registration failed", npl_fixnum(err));
    }
#elif defined(__APPLE__)
    ps->kqfd = kqueue();
    if (ps->kqfd < 0) {
        free(ps);
        npl_primitive_error("make-poll-set", "kqueue failed", npl_fixnum(errno));
    }
    set_fd_nonblock_cloexec(ps->kqfd);
    if (pipe(ps->wake_pipe) < 0) {
        close(ps->kqfd);
        free(ps);
        npl_primitive_error("make-poll-set", "pipe failed", npl_fixnum(errno));
    }
    set_fd_nonblock_cloexec(ps->wake_pipe[0]);
    set_fd_nonblock_cloexec(ps->wake_pipe[1]);
    struct kevent wev;
    EV_SET(&wev, ps->wake_pipe[0], EVFILT_READ, EV_ADD | EV_ENABLE, 0, 0, NULL);
    if (kevent(ps->kqfd, &wev, 1, NULL, 0, NULL) < 0) {
        int err = errno;
        close(ps->wake_pipe[0]);
        close(ps->wake_pipe[1]);
        close(ps->kqfd);
        free(ps);
        npl_primitive_error("make-poll-set", "kevent wake registration failed", npl_fixnum(err));
    }
#endif
    pthread_mutex_lock(&g_ps_lock);
    uint64_t gen = g_ps_next_gen++;
    ps->gen = gen;
    int idx = -1;
    for (int i = 1; i < g_ps_cap; i++) {
        if (!g_ps_table[i]) { idx = i; break; }
    }
    if (idx < 0) {
        int old_cap = g_ps_cap;
        int new_cap = old_cap ? old_cap * 2 : 32;
        NplPollSet **grown = (NplPollSet **)realloc(
            g_ps_table, (size_t)new_cap * sizeof(NplPollSet *));
        if (!grown) {
            pthread_mutex_unlock(&g_ps_lock);
#ifdef __linux__
            close(ps->wake_fd); close(ps->epfd);
#elif defined(__APPLE__)
            close(ps->wake_pipe[0]); close(ps->wake_pipe[1]); close(ps->kqfd);
#endif
            free(ps);
            npl_runtime_oom_internal();
        }
        for (int i = old_cap; i < new_cap; i++) grown[i] = NULL;
        g_ps_table = grown;
        g_ps_cap = new_cap;
        idx = old_cap > 0 ? old_cap : 1;
    }
    g_ps_table[idx] = ps;
    pthread_mutex_unlock(&g_ps_lock);
    return npl_fixnum(MAKE_HANDLE(gen, idx));
#endif
}

NplVal npl_net_ps_add(NplVal ps_val, NplVal sock_val, NplVal events_val)
{
    int64_t ps_h = npl_net_require_handle(ps_val, "poll-set-add!");
    int64_t sock_h = npl_net_require_handle(sock_val, "poll-set-add!");
    if (!npl_is_fixnum(events_val))
        npl_primitive_error("poll-set-add!", "expected integer events mask", events_val);
    int events = (int)npl_fixnum_value(events_val);
    if ((events & ~(PS_EV_READ | PS_EV_WRITE)) != 0 || events == 0)
        npl_primitive_error("poll-set-add!", "invalid events mask", events_val);

    NplNetSlot *slot = NULL;
    if (!npl_net_slot_try_acquire(sock_h, &slot))
        npl_primitive_error("poll-set-add!", "socket is closed or invalid", sock_val);
    os_sock_t fd = npl_net_slot_fd(slot);

    pthread_mutex_lock(&g_ps_lock);
    NplPollSet *ps = ps_lookup_locked(ps_h);
    if (!ps) {
        pthread_mutex_unlock(&g_ps_lock);
        npl_net_slot_release(slot);
        npl_primitive_error("poll-set-add!", "poll-set is closed or invalid", ps_val);
    }
    int found = -1;
    for (int i = 0; i < ps->sock_len; i++) {
        if (ps->socks[i].sock_handle == sock_h) { found = i; break; }
    }
    int rc = 0;
    if (found >= 0) {
        rc = ps_backend_ctl(ps, (int)fd, events, 0, 0);
        if (rc == 0) {
            ps->socks[found].events = events;
            ps->socks[found].fd = fd;
        }
    } else {
        if (ps->sock_len == ps->sock_cap) {
            int ncap = ps->sock_cap ? ps->sock_cap * 2 : 16;
            PsSockEntry *grown = (PsSockEntry *)realloc(
                ps->socks, (size_t)ncap * sizeof(PsSockEntry));
            if (!grown) {
                pthread_mutex_unlock(&g_ps_lock);
                npl_net_slot_release(slot);
                npl_runtime_oom_internal();
            }
            ps->socks = grown;
            ps->sock_cap = ncap;
        }
        rc = ps_backend_ctl(ps, (int)fd, events, 1, 0);
        if (rc == 0) {
            ps->socks[ps->sock_len].sock_handle = sock_h;
            ps->socks[ps->sock_len].fd = fd;
            ps->socks[ps->sock_len].events = events;
            ps->socks[ps->sock_len].lease = NULL;
            ps->sock_len++;
        }
    }
    pthread_mutex_unlock(&g_ps_lock);
    npl_net_slot_release(slot);
    if (rc < 0)
        npl_primitive_error("poll-set-add!", "failed to register socket", npl_fixnum(errno));
    return npl_unspecified();
}

NplVal npl_net_ps_remove(NplVal ps_val, NplVal sock_val)
{
    int64_t ps_h = npl_net_require_handle(ps_val, "poll-set-remove!");
    int64_t sock_h = npl_net_require_handle(sock_val, "poll-set-remove!");
    NplNetSlot *slot = NULL;
    int alive = npl_net_slot_try_acquire(sock_h, &slot);
    pthread_mutex_lock(&g_ps_lock);
    NplPollSet *ps = ps_lookup_locked(ps_h);
    if (!ps) {
        pthread_mutex_unlock(&g_ps_lock);
        if (alive && slot) npl_net_slot_release(slot);
        return npl_unspecified();
    }
    for (int i = 0; i < ps->sock_len; i++) {
        if (ps->socks[i].sock_handle == sock_h) {
            /* Only issue kernel DEL while holding a live handle lease;
             * a closed handle's fd may have been reused for another socket. */
            if (alive && slot) {
                os_sock_t fd = npl_net_slot_fd(slot);
                ps_backend_ctl(ps, (int)fd, 0, 0, 1);
            }
            ps->socks[i] = ps->socks[ps->sock_len - 1];
            ps->sock_len--;
            break;
        }
    }
    pthread_mutex_unlock(&g_ps_lock);
    if (alive && slot) npl_net_slot_release(slot);
    return npl_unspecified();
}

NplVal npl_net_ps_add_waker(NplVal ps_val, NplVal waker_val)
{
    int64_t ps_h = npl_net_require_handle(ps_val, "poll-set-add-waker!");
    int64_t w_h = npl_net_require_handle(waker_val, "poll-set-add-waker!");
    NplWaker *w = waker_acquire(w_h);
    if (!w) npl_primitive_error("poll-set-add-waker!", "waker is closed or invalid", waker_val);
    int wfd = waker_read_fd(w);

    pthread_mutex_lock(&g_ps_lock);
    NplPollSet *ps = ps_lookup_locked(ps_h);
    if (!ps) {
        pthread_mutex_unlock(&g_ps_lock);
        waker_release(w);
        npl_primitive_error("poll-set-add-waker!", "poll-set is closed or invalid", ps_val);
    }
    for (int i = 0; i < ps->waker_len; i++) {
        if (ps->wakers[i].waker_handle == w_h) {
            pthread_mutex_unlock(&g_ps_lock);
            waker_release(w);
            return npl_unspecified();
        }
    }
    if (ps->waker_len == ps->waker_cap) {
        int ncap = ps->waker_cap ? ps->waker_cap * 2 : 8;
        PsWakerEntry *grown = (PsWakerEntry *)realloc(
            ps->wakers, (size_t)ncap * sizeof(PsWakerEntry));
        if (!grown) {
            pthread_mutex_unlock(&g_ps_lock);
            waker_release(w);
            npl_runtime_oom_internal();
        }
        ps->wakers = grown;
        ps->waker_cap = ncap;
    }
    int rc = ps_backend_ctl(ps, wfd, PS_EV_READ, 1, 0);
    if (rc == 0) {
        ps->wakers[ps->waker_len].waker_handle = w_h;
        ps->wakers[ps->waker_len].fd = wfd;
        ps->waker_len++;
    }
    pthread_mutex_unlock(&g_ps_lock);
    waker_release(w);
    if (rc < 0)
        npl_primitive_error("poll-set-add-waker!", "failed to register waker", npl_fixnum(errno));
    return npl_unspecified();
}

NplVal npl_net_ps_remove_waker(NplVal ps_val, NplVal waker_val)
{
    int64_t ps_h = npl_net_require_handle(ps_val, "poll-set-remove-waker!");
    int64_t w_h = npl_net_require_handle(waker_val, "poll-set-remove-waker!");
    NplWaker *w = waker_acquire(w_h);
    pthread_mutex_lock(&g_ps_lock);
    NplPollSet *ps = ps_lookup_locked(ps_h);
    if (!ps) {
        pthread_mutex_unlock(&g_ps_lock);
        waker_release(w);
        return npl_unspecified();
    }
    for (int i = 0; i < ps->waker_len; i++) {
        if (ps->wakers[i].waker_handle == w_h) {
            if (w) {
                ps_backend_ctl(ps, waker_read_fd(w), 0, 0, 1);
            }
            ps->wakers[i] = ps->wakers[ps->waker_len - 1];
            ps->waker_len--;
            break;
        }
    }
    pthread_mutex_unlock(&g_ps_lock);
    waker_release(w);
    return npl_unspecified();
}

/* Acquire temporary leases on all registered sockets before parking. */
NplVal npl_net_ps_acquire_leases(NplVal ps_val)
{
    int64_t ps_h = npl_net_require_handle(ps_val, "poll-set-wait!");
    NplPollSet *ps = ps_require(ps_h, "poll-set-wait!");
    int any_closing = 0;
    for (int i = 0; i < ps->sock_len; i++) {
        if (!ps->socks[i].lease) {
            NplNetSlot *s = NULL;
            if (npl_net_slot_try_acquire(ps->socks[i].sock_handle, &s)) {
                ps->socks[i].lease = s;
                if (npl_net_slot_is_closing(s)) any_closing = 1;
            } else {
                any_closing = 1;
            }
        }
    }
    return any_closing ? npl_true() : npl_false();
}

NplVal npl_net_ps_release_leases(NplVal ps_val)
{
    int64_t ps_h = npl_net_require_handle(ps_val, "poll-set-wait!");
    pthread_mutex_lock(&g_ps_lock);
    NplPollSet *ps = ps_lookup_locked(ps_h);
    pthread_mutex_unlock(&g_ps_lock);
    if (!ps) return npl_unspecified();
    for (int i = 0; i < ps->sock_len; i++) {
        if (ps->socks[i].lease) {
            npl_net_slot_release(ps->socks[i].lease);
            ps->socks[i].lease = NULL;
        }
    }
    return npl_unspecified();
}

NplVal npl_net_ps_fd(NplVal ps_val)
{
    int64_t ps_h = npl_net_require_handle(ps_val, "poll-set-wait!");
    NplPollSet *ps = ps_require(ps_h, "poll-set-wait!");
#ifdef __linux__
    return npl_fixnum((int64_t)ps->epfd);
#elif defined(__APPLE__)
    return npl_fixnum((int64_t)ps->kqfd);
#else
    return npl_fixnum(-1);
#endif
}

/* Non-blocking collection of all currently ready sockets and wakers.
 * Returns a list of (kind handle mask) where kind=0 for socket, kind=1 for waker. */
NplVal npl_net_ps_poll(NplVal ps_val)
{
    int64_t ps_h = npl_net_require_handle(ps_val, "poll-set-wait!");
    NplPollSet *ps = ps_require(ps_h, "poll-set-wait!");

    ps_drain_internal(ps);

    int n_socks = ps->sock_len;
    int *sock_ready = n_socks > 0 ? (int *)calloc((size_t)n_socks, sizeof(int)) : NULL;
    if (n_socks > 0 && !sock_ready) npl_runtime_oom_internal();

    /* Check for sockets that are already closing/closed. */
    for (int i = 0; i < n_socks; i++) {
        NplNetSlot *s = ps->socks[i].lease;
        if (s) {
            if (npl_net_slot_is_closing(s))
                sock_ready[i] |= ps->socks[i].events;
        } else {
            NplNetSlot *tmp = NULL;
            if (npl_net_slot_try_acquire(ps->socks[i].sock_handle, &tmp)) {
                if (npl_net_slot_is_closing(tmp))
                    sock_ready[i] |= ps->socks[i].events;
                npl_net_slot_release(tmp);
            } else {
                sock_ready[i] |= ps->socks[i].events;
            }
        }
    }

#ifdef __linux__
    struct epoll_event evs[64];
    int n = epoll_wait(ps->epfd, evs, 64, 0);
    for (int k = 0; k < n; k++) {
        int fd = evs[k].data.fd;
        if (fd == ps->wake_fd) continue;
        uint32_t e = evs[k].events;
        int mask = 0;
        if (e & (EPOLLIN | EPOLLRDHUP | EPOLLHUP | EPOLLERR)) mask |= PS_EV_READ;
        if (e & (EPOLLOUT | EPOLLHUP | EPOLLERR)) mask |= PS_EV_WRITE;
        for (int i = 0; i < n_socks; i++) {
            if ((int)ps->socks[i].fd == fd) {
                int m = mask & ps->socks[i].events;
                if (m == 0 && (e & (EPOLLHUP | EPOLLERR))) m = ps->socks[i].events;
                sock_ready[i] |= m;
            }
        }
    }
#elif defined(__APPLE__)
    struct kevent evs[64];
    struct timespec zero = { 0, 0 };
    int n = kevent(ps->kqfd, NULL, 0, evs, 64, &zero);
    for (int k = 0; k < n; k++) {
        int fd = (int)evs[k].ident;
        if (fd == ps->wake_pipe[0]) continue;
        int mask = 0;
        if (evs[k].filter == EVFILT_READ) mask |= PS_EV_READ;
        if (evs[k].filter == EVFILT_WRITE) mask |= PS_EV_WRITE;
        for (int i = 0; i < n_socks; i++) {
            if ((int)ps->socks[i].fd == fd) {
                sock_ready[i] |= (mask & ps->socks[i].events);
            }
        }
    }
#endif

    NplVal result = npl_nil();
    npl_gc_root(&result);

    for (int i = 0; i < n_socks; i++) {
        if (sock_ready[i] != 0) {
            NplVal item = npl_cons(npl_fixnum(sock_ready[i]), npl_nil());
            npl_gc_root(&item);
            item = npl_cons(npl_fixnum(ps->socks[i].sock_handle), item);
            item = npl_cons(npl_fixnum(0), item);
            result = npl_cons(item, result);
            npl_gc_unroot(&item);
        }
    }
    free(sock_ready);

    for (int i = 0; i < ps->waker_len; i++) {
        NplWaker *w = waker_acquire(ps->wakers[i].waker_handle);
        if (w) {
            if (__atomic_load_n(&w->signaled, __ATOMIC_ACQUIRE)) {
                NplVal item = npl_cons(npl_fixnum(0), npl_nil());
                npl_gc_root(&item);
                item = npl_cons(npl_fixnum(ps->wakers[i].waker_handle), item);
                item = npl_cons(npl_fixnum(1), item);
                result = npl_cons(item, result);
                npl_gc_unroot(&item);
            } else {
                /* Drain any stale byte left by a concurrent waker-set!/clear! race
                 * so level-triggered epoll/kqueue does not spin without events. */
                waker_drain_fd(w);
                if (__atomic_load_n(&w->signaled, __ATOMIC_ACQUIRE))
                    waker_signal_fd(w);
            }
            waker_release(w);
        }
    }

    npl_gc_unroot(&result);
    return result;
}

NplVal npl_net_ps_close(NplVal ps_val)
{
    int64_t ps_h = npl_net_require_handle(ps_val, "poll-set-close!");
    int idx = HANDLE_IDX(ps_h);
    uint64_t gen = HANDLE_GEN(ps_h);
    NplPollSet *ps = NULL;
    pthread_mutex_lock(&g_ps_lock);
    if (ps_h > 0 && idx > 0 && idx < g_ps_cap && g_ps_table[idx] &&
        g_ps_table[idx]->gen == gen && !g_ps_table[idx]->closed) {
        ps = g_ps_table[idx];
        ps->closed = 1;
        g_ps_table[idx] = NULL;
    }
    pthread_mutex_unlock(&g_ps_lock);
    if (!ps) return npl_unspecified();

    for (int i = 0; i < ps->sock_len; i++) {
        if (ps->socks[i].lease) {
            npl_net_slot_release(ps->socks[i].lease);
            ps->socks[i].lease = NULL;
        }
    }
#ifdef __linux__
    if (ps->epfd >= 0) {
        npl_io_poller_cancel_fd((npl_io_fd_t)ps->epfd);
        npl_vthread_cancel_armed_io((npl_io_fd_t)ps->epfd);
        close(ps->epfd);
    }
    if (ps->wake_fd >= 0) close(ps->wake_fd);
#elif defined(__APPLE__)
    if (ps->kqfd >= 0) {
        npl_io_poller_cancel_fd((npl_io_fd_t)ps->kqfd);
        npl_vthread_cancel_armed_io((npl_io_fd_t)ps->kqfd);
        close(ps->kqfd);
    }
    if (ps->wake_pipe[0] >= 0) close(ps->wake_pipe[0]);
    if (ps->wake_pipe[1] >= 0) close(ps->wake_pipe[1]);
#endif
    free(ps->socks);
    free(ps->wakers);
    free(ps);
    return npl_unspecified();
}
