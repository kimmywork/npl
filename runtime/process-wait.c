#define _GNU_SOURCE
#define _DARWIN_C_SOURCE
#include "process-wait.h"
#include <errno.h>
#include <limits.h>
#include <signal.h>
#include <sys/resource.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>
#ifdef __APPLE__
#include <sys/event.h>
#elif defined(__linux__)
#include <poll.h>
#include <sys/syscall.h>
#endif

static int64_t now_ms(void)
{
    struct timespec t;
    if (clock_gettime(CLOCK_MONOTONIC, &t) != 0) return -1;
    return (int64_t)t.tv_sec * 1000 + t.tv_nsec / 1000000;
}

/* Register before blocking. The child remains waitable even if it exits
 * during registration. Recompute the remaining time after interruptions. */
static int wait_ready(pid_t child, int64_t start, int64_t timeout)
{
#ifdef __APPLE__
    struct kevent event;
    int fd = kqueue();
    if (fd < 0) return -1;
    EV_SET(&event, child, EVFILT_PROC, EV_ADD | EV_ONESHOT, NOTE_EXIT, 0, NULL);
    if (kevent(fd, &event, 1, NULL, 0, NULL) < 0) {
        int exited = errno == ESRCH;
        close(fd);
        return exited ? 1 : -1;
    }
#elif defined(SYS_pidfd_open)
    int fd = (int)syscall(SYS_pidfd_open, child, 0);
    if (fd < 0) return -1;
    struct pollfd event = { fd, POLLIN, 0 };
#else
    (void)child; (void)start; (void)timeout;
    return -1;
#endif
#if defined(__APPLE__) || defined(SYS_pidfd_open)
    int ready;
    do {
        int64_t now = now_ms();
        if (now < 0) { ready = -1; break; }
        int64_t left = timeout - (now - start);
        if (left < 0) left = 0;
#ifdef __APPLE__
        struct timespec limit = { left / 1000, (left % 1000) * 1000000 };
        ready = kevent(fd, NULL, 0, &event, 1, &limit);
#else
        ready = poll(&event, 1, (int)left);
#endif
    } while (ready < 0 && errno == EINTR);
    close(fd);
    return ready;
#endif
}

int npl_wait_measured(pid_t child, int64_t timeout_ms, int64_t *cpu_us)
{
    int64_t start = now_ms();
    int ready = start < 0 ? -1 : wait_ready(child, start, timeout_ms);
    if (ready <= 0) (void)kill(-child, SIGKILL);
    int status;
    struct rusage usage;
    pid_t result;
    do { result = wait4(child, &status, 0, &usage); } while (result < 0 && errno == EINTR);
    if (result < 0 || ready < 0) return -1;
    *cpu_us = ((int64_t)usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) * 1000000
              + usage.ru_utime.tv_usec + usage.ru_stime.tv_usec;
    if (!ready) return 124;
    if (WIFEXITED(status)) return WEXITSTATUS(status);
    return WIFSIGNALED(status) ? 128 + WTERMSIG(status) : -1;
}
