/*
 * net.c — Thin cross-platform nonblocking TCP/UDP socket bindings for (npl net).
 *
 * Uses handle leases (A3): every active syscall acquires a lease on the
 * socket slot; closing marks the slot closing, cancels all pending poller
 * waiters via npl_io_poller_cancel_fd(), and defers OS closesocket()/close()
 * until active_ops drops to zero.
 */
#define _POSIX_C_SOURCE 200809L

#ifdef _WIN32
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
typedef SOCKET os_sock_t;
#define OS_INVALID_SOCK INVALID_SOCKET
#define OS_CLOSESOCK closesocket
#define OS_SHUT_RD SD_RECEIVE
#define OS_SHUT_WR SD_SEND
#define OS_SHUT_RDWR SD_BOTH
#else
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <netdb.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <sys/socket.h>
#include <sys/types.h>
#include <unistd.h>
typedef int os_sock_t;
#define OS_INVALID_SOCK (-1)
#define OS_CLOSESOCK close
#define OS_SHUT_RD SHUT_RD
#define OS_SHUT_WR SHUT_WR
#define OS_SHUT_RDWR SHUT_RDWR
#endif

#include "io-poller.h"
#include "net_internal.h"
#include "npl.h"
#include "thread-sched.h"
#include "virtual-thread-sched.h"
#include <limits.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

struct NplNetSlot {
    os_sock_t fd;
    uint64_t gen;
    /* Its own table index, so a lease can be released from the slot pointer
     * alone: a virtual thread's armed wait outlives the call that armed it,
     * and the handle it was armed from is not available there. */
    int idx;
    int active_ops;
    int closing;
    int family;
    int is_udp;
};

static pthread_mutex_t g_net_lock = PTHREAD_MUTEX_INITIALIZER;
static NplNetSlot **g_slots;
static int g_slots_cap;
static uint64_t g_next_gen = 1;
static pthread_once_t g_net_init_once = PTHREAD_ONCE_INIT;

#define NET_HANDLE_IDX(h) ((int)((uint64_t)(h) & 0xFFFFFu))
#define NET_HANDLE_GEN(h) ((uint64_t)(h) >> 20)
#define NET_MAKE_HANDLE(gen, idx) ((int64_t)(((gen) << 20) | ((uint64_t)(idx) & 0xFFFFFu)))

static void net_platform_init(void)
{
#ifdef _WIN32
    WSADATA wsa;
    (void)WSAStartup(MAKEWORD(2, 2), &wsa);
#endif
}

static void ensure_net_init(void)
{
    pthread_once(&g_net_init_once, net_platform_init);
}

static int net_last_err(void)
{
#ifdef _WIN32
    return WSAGetLastError();
#else
    return errno;
#endif
}

static int is_would_block(int err)
{
#ifdef _WIN32
    return err == WSAEWOULDBLOCK;
#else
    return err == EAGAIN || err == EWOULDBLOCK;
#endif
}

static int is_in_progress(int err)
{
#ifdef _WIN32
    return err == WSAEWOULDBLOCK || err == WSAEINPROGRESS;
#else
    return err == EINPROGRESS || err == EALREADY;
#endif
}

static int is_eintr(int err)
{
#ifdef _WIN32
    return err == WSAEINTR;
#else
    return err == EINTR;
#endif
}

static void set_nonblock_cloexec(os_sock_t s)
{
#ifdef _WIN32
    u_long nb = 1;
    (void)ioctlsocket(s, FIONBIO, &nb);
#else
    int flags = fcntl(s, F_GETFL, 0);
    if (flags >= 0) (void)fcntl(s, F_SETFL, flags | O_NONBLOCK);
    int fdflags = fcntl(s, F_GETFD, 0);
    if (fdflags >= 0) (void)fcntl(s, F_SETFD, fdflags | FD_CLOEXEC);
#endif
}

/* Darwin has no MSG_NOSIGNAL; writing to a peer that closed its end raises
 * SIGPIPE and kills the process unless the socket opts out. Linux needs
 * nothing here because the send paths already pass MSG_NOSIGNAL. */
/* Releases an OS socket when an unwind skips the caller's own close. */
static void close_fd_cleanup(void *arg)
{
    OS_CLOSESOCK((os_sock_t)(intptr_t)arg);
}

/* npl_cleanup_push takes void (*)(void *); freeaddrinfo takes the typed
 * pointer, so route it through a wrapper. */
static void freeaddrinfo_cleanup(void *arg)
{
    freeaddrinfo((struct addrinfo *)arg);
}

static void set_nosigpipe(os_sock_t s)
{
#ifdef SO_NOSIGPIPE
    int one = 1;
    (void)setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE,
                     (const char *)&one, sizeof(one));
#else
    (void)s;
#endif
}

static int64_t slot_alloc(os_sock_t fd, int family, int is_udp)
{
    NplNetSlot *slot = (NplNetSlot *)calloc(1, sizeof(NplNetSlot));
    if (!slot) npl_runtime_oom_internal();
    slot->fd = fd;
    slot->family = family;
    slot->is_udp = is_udp;
    pthread_mutex_lock(&g_net_lock);
    uint64_t gen = g_next_gen++;
    slot->gen = gen;
    for (int i = 1; i < g_slots_cap; i++) {
        if (!g_slots[i]) {
            slot->idx = i;
            g_slots[i] = slot;
            pthread_mutex_unlock(&g_net_lock);
            return NET_MAKE_HANDLE(gen, i);
        }
    }
    int old_cap = g_slots_cap;
    int new_cap = old_cap ? old_cap * 2 : 64;
    if (new_cap > 0xFFFFF) {
        pthread_mutex_unlock(&g_net_lock);
        free(slot);
        npl_primitive_error("socket", "socket table capacity exceeded", npl_false());
    }
    NplNetSlot **grown = (NplNetSlot **)realloc(
        g_slots, (size_t)new_cap * sizeof(NplNetSlot *));
    if (!grown) {
        pthread_mutex_unlock(&g_net_lock);
        free(slot);
        npl_runtime_oom_internal();
    }
    for (int i = old_cap; i < new_cap; i++) grown[i] = NULL;
    g_slots = grown;
    g_slots_cap = new_cap;
    int idx = old_cap > 0 ? old_cap : 1;
    slot->idx = idx;
    g_slots[idx] = slot;
    pthread_mutex_unlock(&g_net_lock);
    return NET_MAKE_HANDLE(gen, idx);
}

/* Take a lease on `handle`'s slot without raising. Returns 0 when the socket
 * is closed, closing, or the handle is stale: a waiter has to learn "closed"
 * as a value, never as an exception, because the socket can be closed between
 * the moment a caller decides to wait and the moment it does. */
static int slot_try_acquire(int64_t handle, NplNetSlot **out)
{
    int idx = NET_HANDLE_IDX(handle);
    uint64_t gen = NET_HANDLE_GEN(handle);
    pthread_mutex_lock(&g_net_lock);
    if (handle <= 0 || idx <= 0 || idx >= g_slots_cap || !g_slots[idx] ||
        g_slots[idx]->gen != gen || g_slots[idx]->closing) {
        pthread_mutex_unlock(&g_net_lock);
        return 0;
    }
    NplNetSlot *s = g_slots[idx];
    s->active_ops++;
    pthread_mutex_unlock(&g_net_lock);
    *out = s;
    return 1;
}

static NplNetSlot *slot_acquire(int64_t handle, const char *who)
{
    NplNetSlot *s = NULL;
    if (!slot_try_acquire(handle, &s))
        npl_primitive_error(who, "socket is closed or invalid", npl_fixnum(handle));
    return s;
}

/* 1 when the slot is being closed. Called with a lease held, so `s` is
 * alive. */
static int slot_closing(NplNetSlot *s)
{
    pthread_mutex_lock(&g_net_lock);
    int closing = s->closing;
    pthread_mutex_unlock(&g_net_lock);
    return closing;
}

/* Drop one lease. The OS close happens here, and only once the last lease is
 * gone, so a descriptor can never be closed and handed to an unrelated socket
 * while something is still waiting on it. */
static void slot_release(NplNetSlot *s)
{
    os_sock_t to_close = OS_INVALID_SOCK;
    pthread_mutex_lock(&g_net_lock);
    s->active_ops--;
    if (s->closing && s->active_ops == 0) {
        to_close = s->fd;
        if (s->idx > 0 && s->idx < g_slots_cap && g_slots[s->idx] == s)
            g_slots[s->idx] = NULL;
        free(s);
    }
    pthread_mutex_unlock(&g_net_lock);
    if (to_close != OS_INVALID_SOCK) OS_CLOSESOCK(to_close);
}

/* npl_cleanup_push takes void (*)(void *), and a lease can outlive the frame
 * that took it, so the release is reachable through the slot pointer alone. */
static void slot_release_cleanup(void *arg)
{
    slot_release((NplNetSlot *)arg);
}

static char *require_cstr(NplVal v, const char *who)
{
    const NplString *str = npl_require_bytes_internal(v, who);
    uint32_t n = npl_string_char_count_internal(str);
    for (uint32_t i = 0; i < n; i++) {
        if (npl_string_char_at_internal(str, i) == 0)
            npl_primitive_error(who, "embedded NUL byte not allowed", v);
    }
    return npl_c_string_internal(str);
}

static NplVal make_str(const char *s, size_t len)
{
    return npl_string_from_utf8((const uint8_t *)s, len, BOX_STRING);
}

static NplVal make_sym(const char *s)
{
    return npl_symbol(s, (uint32_t)strlen(s));
}

static int64_t require_handle(NplVal v, const char *who)
{
    if (!npl_is_fixnum(v))
        npl_primitive_error(who, "expected a socket handle", v);
    return npl_fixnum_value(v);
}

static int require_int(NplVal v, const char *who)
{
    if (!npl_is_fixnum(v))
        npl_primitive_error(who, "expected a fixnum", v);
    int64_t val = npl_fixnum_value(v);
    if (val < INT_MIN || val > INT_MAX)
        npl_primitive_error(who, "integer out of range", v);
    return (int)val;
}

static int require_port(NplVal v, const char *who)
{
    int port = require_int(v, who);
    if (port < 0 || port > 65535)
        npl_primitive_error(who, "port out of range (0..65535)", v);
    return port;
}

static NplBytevector *require_bv(NplVal v, const char *who)
{
    if (!npl_is_ptr(v) || npl_header(v)->tag != BOX_BYTEVECTOR)
        npl_primitive_error(who, "expected a bytevector", v);
    return (NplBytevector *)npl_header(v);
}

static NplVal sym_would_block(void)
{
    return make_sym("would-block");
}

static struct addrinfo *resolve_addr(const char *host, int port, int socktype,
                                     int passive, const char *who)
{
    char port_buf[16];
    snprintf(port_buf, sizeof(port_buf), "%d", port);
    struct addrinfo hints;
    memset(&hints, 0, sizeof(hints));
    hints.ai_family = AF_UNSPEC;
    hints.ai_socktype = socktype;
    if (passive) hints.ai_flags = AI_PASSIVE;
    struct addrinfo *res = NULL;
    /* getaddrinfo can block on DNS for seconds. Publish a parked snapshot
     * first so a concurrent collection neither waits for this thread nor
     * scans a frame it cannot see; no NplVal is live across the call. */
    npl_gc_block_begin();
    int rc = getaddrinfo(host, port_buf, &hints, &res);
    npl_gc_block_end();
    if (rc != 0 || !res) {
        npl_primitive_error(who, "address resolution failed",
                            host ? make_str(host, strlen(host))
                                 : npl_fixnum(port));
    }
    return res;
}

NplVal npl_net_tcp_listen(NplVal host_val, NplVal port_val, NplVal backlog_val)
{
    ensure_net_init();
    char *host = npl_is_false(host_val) ? NULL
                                        : require_cstr(host_val, "tcp-listen");
    if (host) npl_cleanup_push(free, host);
    int port = require_port(port_val, "tcp-listen");
    int backlog = require_int(backlog_val, "tcp-listen");
    if (backlog <= 0) backlog = 128;

    struct addrinfo *res = resolve_addr(host, port, SOCK_STREAM, 1, "tcp-listen");
    if (host) { npl_cleanup_pop(); free(host); }
    os_sock_t fd = OS_INVALID_SOCK;
    int family = AF_INET;
    for (struct addrinfo *ai = res; ai; ai = ai->ai_next) {
        fd = socket(ai->ai_family, ai->ai_socktype, ai->ai_protocol);
        if (fd == OS_INVALID_SOCK) continue;
        int one = 1;
        (void)setsockopt(fd, SOL_SOCKET, SO_REUSEADDR,
                         (const char *)&one, sizeof(one));
        if (bind(fd, ai->ai_addr, (int)ai->ai_addrlen) == 0 &&
            listen(fd, backlog) == 0) {
            family = ai->ai_family;
            break;
        }
        OS_CLOSESOCK(fd);
        fd = OS_INVALID_SOCK;
    }
    freeaddrinfo(res);
    if (fd == OS_INVALID_SOCK)
        npl_primitive_error("tcp-listen", "bind/listen failed", port_val);
    set_nonblock_cloexec(fd);
    set_nosigpipe(fd);
    /* slot_alloc raises when the socket table is exhausted or on OOM; the
     * socket must not leak when it does. */
    npl_cleanup_push(close_fd_cleanup, (void *)(intptr_t)fd);
    int64_t handle = slot_alloc(fd, family, 0);
    npl_cleanup_pop();
    return npl_fixnum(handle);
}

NplVal npl_net_tcp_connect_start(NplVal host_val, NplVal port_val)
{
    ensure_net_init();
    char *host = require_cstr(host_val, "tcp-connect");
    npl_cleanup_push(free, host);
    int port = require_port(port_val, "tcp-connect");
    struct addrinfo *res = resolve_addr(host, port, SOCK_STREAM, 0, "tcp-connect");
    npl_cleanup_pop();
    free(host);
    os_sock_t fd = OS_INVALID_SOCK;
    int family = AF_INET;
    int in_progress = 0;
    for (struct addrinfo *ai = res; ai; ai = ai->ai_next) {
        fd = socket(ai->ai_family, ai->ai_socktype, ai->ai_protocol);
        if (fd == OS_INVALID_SOCK) continue;
        set_nonblock_cloexec(fd);
        set_nosigpipe(fd);
        int one = 1;
        (void)setsockopt(fd, IPPROTO_TCP, TCP_NODELAY,
                         (const char *)&one, sizeof(one));
        int rc;
        do {
            rc = connect(fd, ai->ai_addr, (int)ai->ai_addrlen);
        } while (rc != 0 && is_eintr(net_last_err()));
        if (rc == 0) {
            family = ai->ai_family;
            in_progress = 0;
            break;
        }
        if (is_in_progress(net_last_err())) {
            family = ai->ai_family;
            in_progress = 1;
            break;
        }
        OS_CLOSESOCK(fd);
        fd = OS_INVALID_SOCK;
    }
    freeaddrinfo(res);
    if (fd == OS_INVALID_SOCK)
        npl_primitive_error("tcp-connect", "connect failed", host_val);
    npl_cleanup_push(close_fd_cleanup, (void *)(intptr_t)fd);
    int64_t id = slot_alloc(fd, family, 0);
    npl_cleanup_pop();
    NplVal st = in_progress ? make_sym("in-progress") : make_sym("connected");
    return npl_cons(npl_fixnum(id), st);
}

NplVal npl_net_tcp_connect_finish(NplVal id_val)
{
    int64_t id = require_handle(id_val, "tcp-connect");
    NplNetSlot *s = slot_acquire(id, "tcp-connect");
    int err = 0;
#ifdef _WIN32
    int len = (int)sizeof(err);
#else
    socklen_t len = sizeof(err);
#endif
    int rc = getsockopt(s->fd, SOL_SOCKET, SO_ERROR, (char *)&err, &len);
    slot_release(s);
    if (rc != 0 || err != 0)
        npl_primitive_error("tcp-connect", "async connect failed",
                            npl_fixnum(err ? err : net_last_err()));
    return npl_true();
}

NplVal npl_net_tcp_accept(NplVal id_val)
{
    int64_t id = require_handle(id_val, "tcp-accept");
    NplNetSlot *s = slot_acquire(id, "tcp-accept");
    os_sock_t client;
    int err = 0;
    do {
        client = accept(s->fd, NULL, NULL);
        if (client == OS_INVALID_SOCK) err = net_last_err();
    } while (client == OS_INVALID_SOCK && is_eintr(err));
    int family = s->family;
    slot_release(s);
    if (client == OS_INVALID_SOCK) {
        if (is_would_block(err)) return sym_would_block();
        npl_primitive_error("tcp-accept", "accept failed", npl_fixnum(err));
    }
    set_nonblock_cloexec(client);
    set_nosigpipe(client);
    int one = 1;
    (void)setsockopt(client, IPPROTO_TCP, TCP_NODELAY,
                     (const char *)&one, sizeof(one));
    npl_cleanup_push(close_fd_cleanup, (void *)(intptr_t)client);
    int64_t handle = slot_alloc(client, family, 0);
    npl_cleanup_pop();
    return npl_fixnum(handle);
}

NplVal npl_net_local_port(NplVal id_val)
{
    int64_t id = require_handle(id_val, "tcp-local-port");
    NplNetSlot *s = slot_acquire(id, "tcp-local-port");
    struct sockaddr_storage ss;
    memset(&ss, 0, sizeof(ss));
#ifdef _WIN32
    int len = (int)sizeof(ss);
#else
    socklen_t len = sizeof(ss);
#endif
    int rc = getsockname(s->fd, (struct sockaddr *)&ss, &len);
    slot_release(s);
    if (rc != 0)
        npl_primitive_error("tcp-local-port", "getsockname failed", id_val);
    int port = 0;
    if (ss.ss_family == AF_INET)
        port = ntohs(((struct sockaddr_in *)&ss)->sin_port);
    else if (ss.ss_family == AF_INET6)
        port = ntohs(((struct sockaddr_in6 *)&ss)->sin6_port);
    return npl_fixnum(port);
}

NplVal npl_net_fd(NplVal id_val)
{
    int64_t handle = require_handle(id_val, "socket-fd");
    int idx = NET_HANDLE_IDX(handle);
    uint64_t gen = NET_HANDLE_GEN(handle);
    pthread_mutex_lock(&g_net_lock);
    intptr_t fd = -1;
    if (handle > 0 && idx > 0 && idx < g_slots_cap && g_slots[idx] &&
        g_slots[idx]->gen == gen && !g_slots[idx]->closing)
        fd = (intptr_t)g_slots[idx]->fd;
    pthread_mutex_unlock(&g_net_lock);
    return npl_fixnum((int64_t)fd);
}

NplVal npl_net_recv(NplVal id_val, NplVal bv_val, NplVal start_val, NplVal len_val)
{
    int64_t id = require_handle(id_val, "socket-read");
    NplBytevector *bv = require_bv(bv_val, "socket-read");
    int64_t start = require_int(start_val, "socket-read");
    int64_t len = require_int(len_val, "socket-read");
    if (start < 0 || len < 0 || start > (int64_t)bv->length ||
        len > (int64_t)bv->length - start)
        npl_primitive_error("socket-read", "buffer range out of bounds", len_val);
    if (len == 0) return npl_fixnum(0);

    NplNetSlot *s = slot_acquire(id, "socket-read");
    int64_t n;
    int err = 0;
    do {
#ifdef _WIN32
        n = (int64_t)recv(s->fd, (char *)(bv->data + start), (int)len, 0);
#else
        n = (int64_t)recv(s->fd, bv->data + start, (size_t)len, 0);
#endif
        if (n < 0) err = net_last_err();
    } while (n < 0 && is_eintr(err));
    slot_release(s);

    if (n < 0) {
        if (is_would_block(err)) return sym_would_block();
        npl_primitive_error("socket-read", "recv failed", npl_fixnum(err));
    }
    return npl_fixnum(n);
}

NplVal npl_net_send(NplVal id_val, NplVal bv_val, NplVal start_val, NplVal len_val)
{
    int64_t id = require_handle(id_val, "socket-write");
    NplBytevector *bv = require_bv(bv_val, "socket-write");
    int64_t start = require_int(start_val, "socket-write");
    int64_t len = require_int(len_val, "socket-write");
    if (start < 0 || len < 0 || start > (int64_t)bv->length ||
        len > (int64_t)bv->length - start)
        npl_primitive_error("socket-write", "buffer range out of bounds", len_val);
    if (len == 0) return npl_fixnum(0);

    NplNetSlot *s = slot_acquire(id, "socket-write");
    int64_t n;
    int err = 0;
#ifdef MSG_NOSIGNAL
    int flags = MSG_NOSIGNAL;
#else
    int flags = 0;
#endif
    do {
#ifdef _WIN32
        n = (int64_t)send(s->fd, (const char *)(bv->data + start), (int)len, flags);
#else
        n = (int64_t)send(s->fd, bv->data + start, (size_t)len, flags);
#endif
        if (n < 0) err = net_last_err();
    } while (n < 0 && is_eintr(err));
    slot_release(s);

    if (n < 0) {
        if (is_would_block(err)) return sym_would_block();
        npl_primitive_error("socket-write", "send failed", npl_fixnum(err));
    }
    return npl_fixnum(n);
}

NplVal npl_net_shutdown(NplVal id_val, NplVal how_val)
{
    int64_t id = require_handle(id_val, "socket-shutdown");
    int how_code = require_int(how_val, "socket-shutdown");
    int how = OS_SHUT_RDWR;
    if (how_code == 0) how = OS_SHUT_RD;
    else if (how_code == 1) how = OS_SHUT_WR;
    NplNetSlot *s = slot_acquire(id, "socket-shutdown");
    (void)shutdown(s->fd, how);
    slot_release(s);
    return npl_unspecified();
}

/* Arm the current virtual thread's I/O wait on a socket handle. Returns 0
 * when armed and NPL_IO_RES_CLOSED when the socket is already closed, so a
 * caller never arms a wait against a descriptor that has been closed.
 *
 * The lease is taken here and handed to the virtual thread, which releases it
 * when the wait completes, is cancelled, or is abandoned. Without it, a close
 * landing between this call and the moment the thread parks could run
 * OS_CLOSESOCK and hand the descriptor to an unrelated socket before the
 * poller registers it. */
NplVal npl_net_io_arm_wait(NplVal id_val, NplVal events_val,
                           NplVal timeout_ms_val)
{
    int64_t id = require_handle(id_val, "socket-wait");
    NplNetSlot *s = NULL;
    if (!slot_try_acquire(id, &s)) return npl_fixnum(NPL_IO_RES_CLOSED);
    /* Covers the argument validation below: an invalid events mask or timeout
     * raises, and the lease must not survive it. */
    npl_cleanup_push(slot_release_cleanup, s);
    (void)npl_io_arm_wait(npl_fixnum((int64_t)s->fd), events_val,
                          timeout_ms_val);
    /* Pairing with npl_net_close: close writes `closing` and then scans armed
     * virtual threads; this writes `io_wait_armed` (inside npl_io_arm_wait)
     * and now reads `closing`. At least one side sees the other, so a close
     * that lands between the lease and the park cannot leave the wait to
     * register on a socket that will never become readable -- which is what
     * an unconnected UDP socket does after shutdown() fails with ENOTCONN. */
    if (slot_closing(s)) {
        NplVirtualThread *vt = (NplVirtualThread *)npl_ctx()->logical_thread;
        if (vt) {
            npl_vthread_sched_lock();
            npl_vthread_registry_unarm_io_locked(vt);
            vt->io_wait_armed = 0;
            vt->io_wait_cancelled = 0;
            npl_vthread_sched_unlock();
        }
        npl_cleanup_pop();
        slot_release(s);
        return npl_fixnum(NPL_IO_RES_CLOSED);
    }
    if (!npl_vthread_io_arm_lease(slot_release_cleanup, s)) {
        /* No virtual thread to own the wait, so nothing was armed and there
         * is nobody to release the lease later. */
        npl_cleanup_pop();
        slot_release(s);
        return npl_fixnum(NPL_IO_RES_ERROR);
    }
    /* The virtual thread owns the lease from here. */
    npl_cleanup_pop();
    return npl_fixnum(0);
}

/* Block the calling native thread on a socket handle. The slot lease is held
 * across the wait, so a concurrent close defers the OS close until the wait
 * returns: the descriptor cannot be closed and handed to an unrelated socket
 * while this thread is still waiting on it. */
NplVal npl_net_io_wait(NplVal id_val, NplVal events_val, NplVal timeout_ms_val)
{
    int64_t id = require_handle(id_val, "socket-wait");
    /* Validated before the lease is taken, and with the poller's own range
     * checks: a 62-bit fixnum cast to int turns 2^32 into 0, which reads as
     * "register nothing" for an events mask and parks this thread forever. */
    int events = npl_io_require_events(events_val, "socket-wait");
    int timeout_ms = npl_io_require_timeout(timeout_ms_val, "socket-wait");
    NplNetSlot *s = NULL;
    if (!slot_try_acquire(id, &s)) return npl_fixnum(NPL_IO_RES_CLOSED);
    /* npl_io_poller_wait_native polls a safepoint at both ends, and a
     * thread-terminate! can longjmp out of that poll. Without the cleanup the
     * lease would never be released, so a closed socket would keep its
     * descriptor open forever. */
    if (slot_closing(s)) {
        slot_release(s);
        return npl_fixnum(NPL_IO_RES_CLOSED);
    }
    npl_cleanup_push(slot_release_cleanup, s);
    int res = npl_io_poller_wait_native((npl_io_fd_t)s->fd, events, timeout_ms);
    npl_cleanup_pop();
    slot_release(s);
    return npl_fixnum(res);
}

/* Slots that have not been closed and drained. A lease that is never released
 * keeps its slot alive, so this is how a leaked lease becomes visible: the
 * count must return to zero once every socket is closed. */
NplVal npl_net_open_socket_count(NplVal ignored)
{
    (void)ignored;   /* the primitive form requires a parameter */
    size_t count = 0;
    pthread_mutex_lock(&g_net_lock);
    for (int i = 1; i < g_slots_cap; i++)
        if (g_slots[i]) count++;
    pthread_mutex_unlock(&g_net_lock);
    return npl_fixnum((int64_t)count);
}

NplVal npl_net_close(NplVal id_val)
{
    int64_t handle = require_handle(id_val, "socket-close");
    int idx = NET_HANDLE_IDX(handle);
    uint64_t gen = NET_HANDLE_GEN(handle);
    os_sock_t fd_to_cancel = OS_INVALID_SOCK;
    NplNetSlot *slot_held = NULL;
    pthread_mutex_lock(&g_net_lock);
    if (handle > 0 && idx > 0 && idx < g_slots_cap && g_slots[idx] &&
        g_slots[idx]->gen == gen) {
        NplNetSlot *s = g_slots[idx];
        if (!s->closing) {
            s->closing = 1;
            /* Hold a temporary close lease so the OS fd cannot be closed
             * and reused until poller cancellation completes. */
            s->active_ops++;
            slot_held = s;
            fd_to_cancel = s->fd;
        }
    }
    pthread_mutex_unlock(&g_net_lock);
    if (fd_to_cancel != OS_INVALID_SOCK) {
        /* Shut the socket down first so a blocked peer sees EOF rather than
         * a reset, then drain both the registered waiters and the virtual
         * threads that armed a wait but have not parked yet. The OS close
         * stays deferred until the held lease is released below, so no
         * waiter can observe a descriptor the kernel has reused. */
        if (slot_held && !slot_held->is_udp)
            (void)shutdown(fd_to_cancel, OS_SHUT_RDWR);
        npl_io_poller_cancel_fd((npl_io_fd_t)fd_to_cancel);
        npl_vthread_cancel_armed_io((npl_io_fd_t)fd_to_cancel);
        npl_net_pollset_notify_close(handle);
    }
    if (slot_held)
        slot_release(slot_held);
    return npl_unspecified();
}

NplVal npl_net_udp_open(NplVal ipv6_val)
{
    ensure_net_init();
    int family = npl_is_false(ipv6_val) ? AF_INET : AF_INET6;
    os_sock_t fd = socket(family, SOCK_DGRAM, IPPROTO_UDP);
    if (fd == OS_INVALID_SOCK)
        npl_primitive_error("udp-open", "socket failed", ipv6_val);
    set_nonblock_cloexec(fd);
    set_nosigpipe(fd);
    return npl_fixnum(slot_alloc(fd, family, 1));
}

NplVal npl_net_udp_bind(NplVal id_val, NplVal host_val, NplVal port_val)
{
    int64_t id = require_handle(id_val, "udp-bind!");
    char *host = npl_is_false(host_val) ? NULL
                                        : require_cstr(host_val, "udp-bind!");
    if (host) npl_cleanup_push(free, host);
    int port = require_port(port_val, "udp-bind!");
    struct addrinfo *res = resolve_addr(host, port, SOCK_DGRAM, 1, "udp-bind!");
    if (host) { npl_cleanup_pop(); free(host); }
    /* slot_acquire raises on a closed handle; the resolved list must not
     * leak when it does. */
    npl_cleanup_push(freeaddrinfo_cleanup, res);
    NplNetSlot *s = slot_acquire(id, "udp-bind!");
    int ok = 0;
    for (struct addrinfo *ai = res; ai; ai = ai->ai_next) {
        if (ai->ai_family != s->family) continue;
        if (bind(s->fd, ai->ai_addr, (int)ai->ai_addrlen) == 0) {
            ok = 1;
            break;
        }
    }
    slot_release(s);
    npl_cleanup_pop();
    freeaddrinfo(res);
    if (!ok)
        npl_primitive_error("udp-bind!", "bind failed", port_val);
    return npl_unspecified();
}

NplVal npl_net_udp_send_to(NplVal id_val, NplVal bv_val, NplVal start_val,
                           NplVal len_val, NplVal host_val, NplVal port_val)
{
    int64_t id = require_handle(id_val, "udp-send-to");
    NplBytevector *bv = require_bv(bv_val, "udp-send-to");
    int64_t start = require_int(start_val, "udp-send-to");
    int64_t len = require_int(len_val, "udp-send-to");
    char *host = require_cstr(host_val, "udp-send-to");
    npl_cleanup_push(free, host);
    int port = require_port(port_val, "udp-send-to");
    if (start < 0 || len < 0 || start > (int64_t)bv->length ||
        len > (int64_t)bv->length - start) {
        npl_cleanup_pop();
        free(host);
        npl_primitive_error("udp-send-to", "buffer range out of bounds", len_val);
    }

    struct addrinfo *res = resolve_addr(host, port, SOCK_DGRAM, 0, "udp-send-to");
    npl_cleanup_pop();
    free(host);
    npl_cleanup_push(freeaddrinfo_cleanup, res);
    NplNetSlot *s = slot_acquire(id, "udp-send-to");
    int64_t n = -1;
    int err = 0;
#ifdef MSG_NOSIGNAL
    int send_flags = MSG_NOSIGNAL;
#else
    int send_flags = 0;
#endif
    for (struct addrinfo *ai = res; ai; ai = ai->ai_next) {
        if (ai->ai_family != s->family) continue;
        do {
#ifdef _WIN32
            n = (int64_t)sendto(s->fd, (const char *)(bv->data + start),
                                (int)len, send_flags, ai->ai_addr,
                                (int)ai->ai_addrlen);
#else
            n = (int64_t)sendto(s->fd, bv->data + start, (size_t)len,
                                send_flags, ai->ai_addr, ai->ai_addrlen);
#endif
            if (n < 0) err = net_last_err();
        } while (n < 0 && is_eintr(err));
        break;
    }
    slot_release(s);
    npl_cleanup_pop();
    freeaddrinfo(res);

    if (n < 0) {
        if (is_would_block(err)) return sym_would_block();
        npl_primitive_error("udp-send-to", "sendto failed", npl_fixnum(err));
    }
    return npl_fixnum(n);
}

NplVal npl_net_udp_recv_from(NplVal id_val, NplVal bv_val,
                             NplVal start_val, NplVal len_val)
{
    int64_t id = require_handle(id_val, "udp-receive-from");
    NplBytevector *bv = require_bv(bv_val, "udp-receive-from");
    int64_t start = require_int(start_val, "udp-receive-from");
    int64_t len = require_int(len_val, "udp-receive-from");
    if (start < 0 || len < 0 || start > (int64_t)bv->length ||
        len > (int64_t)bv->length - start)
        npl_primitive_error("udp-receive-from", "buffer range out of bounds", len_val);

    NplNetSlot *s = slot_acquire(id, "udp-receive-from");
    struct sockaddr_storage ss;
    memset(&ss, 0, sizeof(ss));
#ifdef _WIN32
    int slen = (int)sizeof(ss);
#else
    socklen_t slen = sizeof(ss);
#endif
    int64_t n;
    int err = 0;
    do {
#ifdef _WIN32
        n = (int64_t)recvfrom(s->fd, (char *)(bv->data + start), (int)len, 0,
                              (struct sockaddr *)&ss, &slen);
#else
        n = (int64_t)recvfrom(s->fd, bv->data + start, (size_t)len, 0,
                              (struct sockaddr *)&ss, &slen);
#endif
        if (n < 0) err = net_last_err();
    } while (n < 0 && is_eintr(err));
    slot_release(s);

    if (n < 0) {
        if (is_would_block(err)) return sym_would_block();
        npl_primitive_error("udp-receive-from", "recvfrom failed", npl_fixnum(err));
    }
    /* Only inet_ntop for AF_INET/AF_INET6 fills this, so the portable
     * INET6_ADDRSTRLEN bound is exact. NI_MAXHOST is not visible on Darwin
     * under a strict _POSIX_C_SOURCE. */
    char host_buf[INET6_ADDRSTRLEN];
    host_buf[0] = '\0';
    int port = 0;
    if (ss.ss_family == AF_INET) {
        struct sockaddr_in *in = (struct sockaddr_in *)&ss;
        inet_ntop(AF_INET, &in->sin_addr, host_buf, sizeof(host_buf));
        port = ntohs(in->sin_port);
    } else if (ss.ss_family == AF_INET6) {
        struct sockaddr_in6 *in6 = (struct sockaddr_in6 *)&ss;
        inet_ntop(AF_INET6, &in6->sin6_addr, host_buf, sizeof(host_buf));
        port = ntohs(in6->sin6_port);
    }
    NplVal hstr = make_str(host_buf, strlen(host_buf));
    npl_gc_root(&hstr);
    NplVal elems[3] = { npl_fixnum(n), hstr, npl_fixnum(port) };
    NplVal vec = npl_make_vector(3, elems);
    npl_gc_unroot(&hstr);
    return vec;
}

/* Internal bridge for poll_set.c */
int npl_net_slot_try_acquire(int64_t handle, NplNetSlot **out)
{
    return slot_try_acquire(handle, out);
}

void npl_net_slot_release(NplNetSlot *s)
{
    slot_release(s);
}

int npl_net_slot_is_closing(NplNetSlot *s)
{
    return slot_closing(s);
}

os_sock_t npl_net_slot_fd(NplNetSlot *s)
{
    return s->fd;
}

int64_t npl_net_require_handle(NplVal v, const char *who)
{
    return require_handle(v, who);
}
