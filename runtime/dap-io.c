/* Interruptible POSIX DAP transport. Signalling the stop pipe wakes the server
 * even while accepting a client or reading a partial frame. */
#ifndef _WIN32
#ifdef __APPLE__
#define _DARWIN_C_SOURCE
#endif
#define _POSIX_C_SOURCE 200809L
#include "dap-json.h"
#include <errno.h>
#include <limits.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/socket.h>
#include <unistd.h>

static int wait_fd(int fd, int stop_fd, short events)
{
    struct pollfd fds[] = {{fd, events, 0}, {stop_fd, POLLIN, 0}};
    int rc;
    do { rc = poll(fds, 2, -1); } while (rc < 0 && errno == EINTR);
    return rc > 0 && !fds[1].revents && (fds[0].revents & events);
}

int dap_io_readable(int fd, int stop_fd)
{
    return wait_fd(fd, stop_fd, POLLIN);
}

static int read_exact(int fd, int stop_fd, char *buf, size_t n)
{
    size_t got = 0;
    while (got < n) {
        if (!dap_io_readable(fd, stop_fd)) return -1;
        ssize_t r = read(fd, buf + got, n - got);
        if (r < 0) {
            if (errno == EINTR) continue;
            return -1;
        }
        if (r == 0) return -1;
        got += (size_t)r;
    }
    return 0;
}

int dap_io_read_frame(int fd, int stop_fd, char **out_body, size_t *out_len)
{
    char hdr[4096];
    size_t hlen = 0;
    size_t content_len = 0;
    int found_cl = 0;

    for (;;) {
        if (hlen + 1 == sizeof(hdr)) return -1;
        char c;
        if (read_exact(fd, stop_fd, &c, 1) || c == '\0') return -1;
        hdr[hlen++] = c;
        hdr[hlen] = '\0';
        if (hlen >= 4 && memcmp(hdr + hlen - 4, "\r\n\r\n", 4) == 0)
            break;
        if (hlen >= 2 && memcmp(hdr + hlen - 2, "\n\n", 2) == 0)
            break;
    }
    const char *p = hdr;
    while (*p) {
        if ((p == hdr || p[-1] == '\n') &&
            strncasecmp(p, "Content-Length:", 15) == 0) {
            p += 15;
            while (*p == ' ' || *p == '\t') p++;
            if (found_cl || *p < '0' || *p > '9') return -1;
            char *end;
            errno = 0;
            unsigned long value = strtoul(p, &end, 10);
            if (errno || value > (16u << 20)) return -1;
            while (*end == ' ' || *end == '\t') end++;
            if (*end == '\r') end++;
            if (*end != '\n') return -1;
            content_len = (size_t)value;
            found_cl = 1;
        }
        p++;
    }
    if (!found_cl) return -1;
    char *body = (char *)malloc(content_len + 1);
    if (!body) return -1;
    if (read_exact(fd, stop_fd, body, content_len) != 0) {
        free(body);
        return -1;
    }
    body[content_len] = '\0';
    *out_body = body;
    *out_len = content_len;
    return 0;
}

static int write_exact(int fd, int stop_fd, int socket_fd, const char *buf, size_t n)
{
    while (n) {
        if (!wait_fd(fd, stop_fd, POLLOUT)) return -1;
        ssize_t w;
        if (socket_fd) {
            int flags = MSG_DONTWAIT;
#ifdef MSG_NOSIGNAL
            flags |= MSG_NOSIGNAL;
#endif
            w = send(fd, buf, n, flags);
        } else {
            w = write(fd, buf, n > PIPE_BUF ? PIPE_BUF : n);
        }
        if (w < 0 && (errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK)) continue;
        if (w <= 0) return -1;
        buf += w;
        n -= (size_t)w;
    }
    return 0;
}

int dap_io_write_frame(int fd, int stop_fd, int socket_fd, const char *body, size_t len)
{
    char hdr[64];
    int n = snprintf(hdr, sizeof(hdr), "Content-Length: %zu\r\n\r\n", len);
    if (n <= 0 || write_exact(fd, stop_fd, socket_fd, hdr, (size_t)n)) return -1;
    return write_exact(fd, stop_fd, socket_fd, body, len);
}
#endif
