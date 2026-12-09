/*
 * io_poller_test.c — Acceptance tests for runtime/io-poller.c:
 *   1. Native thread readiness wait on nonblocking loopback TCP socket.
 *   2. Native thread timeout expiration.
 *   3. Close cancellation (npl_io_poller_cancel_fd) waking a blocked waiter.
 */
#if defined(__APPLE__)
/* Darwin hides INADDR_LOOPBACK and friends under a strict _POSIX_C_SOURCE. */
#define _DARWIN_C_SOURCE
#else
#define _POSIX_C_SOURCE 200809L
#endif

#ifdef _WIN32
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
typedef SOCKET sock_t;
#define CLOSESOCK closesocket
#else
#include <arpa/inet.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <unistd.h>
typedef int sock_t;
#define INVALID_SOCKET (-1)
#define CLOSESOCK close
#endif

#include "io-poller.h"
#include "npl.h"
#include "thread.h"
#include "thread-sched.h"
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define CHECK(cond, msg)                                                      \
    do {                                                                      \
        if (!(cond)) {                                                        \
            fprintf(stderr, "io_poller_test FAIL: %s\n", (msg));              \
            exit(1);                                                          \
        }                                                                     \
    } while (0)

static void set_nonblock(sock_t s)
{
#ifdef _WIN32
    u_long nb = 1;
    ioctlsocket(s, FIONBIO, &nb);
#else
    int flags = fcntl(s, F_GETFL, 0);
    if (flags >= 0) fcntl(s, F_SETFL, flags | O_NONBLOCK);
#endif
}

static void make_tcp_pair(sock_t out[2])
{
    sock_t srv = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    CHECK(srv != INVALID_SOCKET, "socket(srv)");
    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    addr.sin_port = 0;
    CHECK(bind(srv, (struct sockaddr *)&addr, sizeof(addr)) == 0, "bind");
    CHECK(listen(srv, 1) == 0, "listen");
#ifdef _WIN32
    int alen = (int)sizeof(addr);
#else
    socklen_t alen = sizeof(addr);
#endif
    CHECK(getsockname(srv, (struct sockaddr *)&addr, &alen) == 0, "getsockname");
    sock_t cli = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    CHECK(cli != INVALID_SOCKET, "socket(cli)");
    CHECK(connect(cli, (struct sockaddr *)&addr, sizeof(addr)) == 0, "connect");
    sock_t acc = accept(srv, NULL, NULL);
    CHECK(acc != INVALID_SOCKET, "accept");
    CLOSESOCK(srv);
    set_nonblock(cli);
    set_nonblock(acc);
    out[0] = cli;
    out[1] = acc;
}

typedef struct {
    sock_t fd;
    int delay_ms;
    int cancel_only;
} DelayedAction;

static void sleep_ms(int ms)
{
#ifdef _WIN32
    Sleep((DWORD)ms);
#else
    struct timespec ts;
    ts.tv_sec = ms / 1000;
    ts.tv_nsec = (long)(ms % 1000) * 1000000L;
    nanosleep(&ts, NULL);
#endif
}

/* Two waiters on one descriptor, and three waiters registered out of
 * deadline order: the per-descriptor list and the deadline heap are the only
 * things that make these come out right. */
static sock_t g_pair[2];
static int g_wait_result[2];
static int g_wait_done;
static int g_expire_order[3];
static int g_expire_count;
static int g_expire_result[3];

static void *waiter_worker(void *arg)
{
    int index = (int)(intptr_t)arg;
    (void)npl_thread_attach();
    g_wait_result[index] =
        npl_io_poller_wait_native((npl_io_fd_t)g_pair[1], NPL_IO_READ, 2000);
    __sync_fetch_and_add(&g_wait_done, 1);
    npl_thread_detach();
    return NULL;
}

static void *expiring_worker(void *arg)
{
    int index = (int)(intptr_t)arg;
    /* 300ms, 60ms, 150ms: registered in this order, must expire in the
     * other. */
    static const int timeouts[3] = { 300, 60, 150 };
    (void)npl_thread_attach();
    int result = npl_io_poller_wait_native((npl_io_fd_t)g_pair[0],
                                           NPL_IO_READ, timeouts[index]);
    g_expire_result[index] = result;
    int slot = __sync_fetch_and_add(&g_expire_count, 1);
    if (slot < 3) g_expire_order[slot] = index;
    npl_thread_detach();
    return NULL;
}

static void *delayed_worker(void *arg)
{
    DelayedAction *act = (DelayedAction *)arg;
    sleep_ms(act->delay_ms);
    if (act->cancel_only) {
        npl_io_poller_cancel_fd((npl_io_fd_t)act->fd);
    } else {
        const char msg[] = "ping";
        (void)send(act->fd, msg, 4, 0);
    }
    return NULL;
}

int main(void)
{
#ifdef _WIN32
    WSADATA wsa;
    CHECK(WSAStartup(MAKEWORD(2, 2), &wsa) == 0, "WSAStartup");
#endif
    npl_runtime_init();
    npl_io_poller_init();

    /* 1. Readiness wait */
    sock_t pair[2];
    make_tcp_pair(pair);
    DelayedAction act1 = { pair[0], 25, 0 };
    pthread_t t1;
    CHECK(pthread_create(&t1, NULL, delayed_worker, &act1) == 0, "pthread_create 1");
    int r1 = npl_io_poller_wait_native((npl_io_fd_t)pair[1], NPL_IO_READ, 2000);
    CHECK(r1 == NPL_IO_RES_READY, "readiness wait returned READY");
    char buf[8];
    int n = (int)recv(pair[1], buf, 4, 0);
    CHECK(n == 4 && memcmp(buf, "ping", 4) == 0, "received ping");
    pthread_join(t1, NULL);

    /* 2. Timeout wait */
    int r2 = npl_io_poller_wait_native((npl_io_fd_t)pair[1], NPL_IO_READ, 30);
    CHECK(r2 == NPL_IO_RES_TIMEOUT, "timeout wait returned TIMEOUT");

    /* 3. Cancel on close */
    DelayedAction act3 = { pair[1], 25, 1 };
    pthread_t t3;
    CHECK(pthread_create(&t3, NULL, delayed_worker, &act3) == 0, "pthread_create 3");
    int r3 = npl_io_poller_wait_native((npl_io_fd_t)pair[1], NPL_IO_READ, 2000);
    CHECK(r3 == NPL_IO_RES_CLOSED, "cancel wait returned CLOSED");
    pthread_join(t3, NULL);

    /* 4. Two waiters on one descriptor. A single readiness event has to
     * complete both, and the aggregate interest has to stay registered while
     * either is pending. */
    make_tcp_pair(g_pair);
    g_wait_done = 0;
    pthread_t waiters[2];
    for (int i = 0; i < 2; i++)
        CHECK(pthread_create(&waiters[i], NULL, waiter_worker,
                             (void *)(intptr_t)i) == 0, "waiter pthread_create");
    sleep_ms(100);
    {
        const char msg[] = "ping";
        (void)send(g_pair[0], msg, 4, 0);
    }
    for (int i = 0; i < 2; i++) pthread_join(waiters[i], NULL);
    CHECK(g_wait_done == 2, "both waiters on one descriptor completed");
    CHECK(g_wait_result[0] == NPL_IO_RES_READY, "waiter 0 saw READY");
    CHECK(g_wait_result[1] == NPL_IO_RES_READY, "waiter 1 saw READY");

    /* 5. Deadlines decide the expiry order, not registration order. */
    g_expire_count = 0;
    pthread_t expiring[3];
    for (int i = 0; i < 3; i++)
        CHECK(pthread_create(&expiring[i], NULL, expiring_worker,
                             (void *)(intptr_t)i) == 0, "expiring pthread_create");
    for (int i = 0; i < 3; i++) pthread_join(expiring[i], NULL);
    CHECK(g_expire_count == 3, "all three deadline waiters completed");
    for (int i = 0; i < 3; i++)
        CHECK(g_expire_result[i] == NPL_IO_RES_TIMEOUT, "deadline wait timed out");
    CHECK(g_expire_order[0] == 1 && g_expire_order[1] == 2 &&
          g_expire_order[2] == 0, "waiters expired in deadline order");

    CLOSESOCK(pair[0]);
    CLOSESOCK(pair[1]);
    CLOSESOCK(g_pair[0]);
    CLOSESOCK(g_pair[1]);
    npl_io_poller_shutdown();

    /* 6. A restarted poller has to work. shutdown resets the once-guard so a
     * later init starts a fresh thread, and that thread must not inherit the
     * shutdown flag the old one stopped on -- otherwise it exits on its first
     * loop and every wait afterwards returns immediately. */
    npl_io_poller_init();
    make_tcp_pair(pair);
    DelayedAction act6 = { pair[0], 25, 0 };
    pthread_t t6;
    CHECK(pthread_create(&t6, NULL, delayed_worker, &act6) == 0,
          "pthread_create 6");
    int r6 = npl_io_poller_wait_native((npl_io_fd_t)pair[1], NPL_IO_READ, 2000);
    CHECK(r6 == NPL_IO_RES_READY, "restarted poller returned READY");
    pthread_join(t6, NULL);
    CLOSESOCK(pair[0]);
    CLOSESOCK(pair[1]);
    npl_io_poller_shutdown();
    printf("io_poller_test: PASS\n");
    return 0;
}
