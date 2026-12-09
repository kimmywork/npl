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

    CLOSESOCK(pair[0]);
    CLOSESOCK(pair[1]);
    npl_io_poller_shutdown();
    printf("io_poller_test: PASS\n");
    return 0;
}
