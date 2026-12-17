/* (npl readline) native terminal substrate (termios / Win32 console). */

#define _DARWIN_C_SOURCE
#define _POSIX_C_SOURCE 200809L

#include "npl.h"
#include "thread.h"

#ifdef _WIN32
#include <io.h>
#include <stdint.h>
#include <windows.h>
#ifndef ENABLE_VIRTUAL_TERMINAL_INPUT
#define ENABLE_VIRTUAL_TERMINAL_INPUT 0x0200
#endif
#ifndef ENABLE_VIRTUAL_TERMINAL_PROCESSING
#define ENABLE_VIRTUAL_TERMINAL_PROCESSING 0x0004
#endif
static SRWLOCK g_rl_lock = SRWLOCK_INIT;
static DWORD g_orig_in_mode = 0;
static DWORD g_orig_out_mode = 0;
static int g_out_mode_saved = 0;
static int g_raw_active = 0;
static uint32_t g_utf8_pending = 0;
static int g_utf8_count = 0;
#else
#include <errno.h>
#include <pthread.h>
#include <sys/ioctl.h>
#include <termios.h>
#include <unistd.h>
static pthread_mutex_t g_rl_mutex = PTHREAD_MUTEX_INITIALIZER;
static struct termios g_orig_termios;
static int g_raw_active = 0;
#endif

NplVal npl_rl_isatty(NplVal fd_val)
{
    if (!npl_is_fixnum(fd_val)) return npl_false();
    int fd = (int)npl_fixnum_value(fd_val);
#ifdef _WIN32
    return _isatty(fd) ? npl_true() : npl_false();
#else
    return isatty(fd) ? npl_true() : npl_false();
#endif
}

NplVal npl_rl_raw_enter(NplVal fd_val)
{
    if (!npl_is_fixnum(fd_val)) return npl_false();
    int fd = (int)npl_fixnum_value(fd_val);
#ifdef _WIN32
    AcquireSRWLockExclusive(&g_rl_lock);
    HANDLE h = (HANDLE)_get_osfhandle(fd);
    if (h == INVALID_HANDLE_VALUE) {
        ReleaseSRWLockExclusive(&g_rl_lock);
        return npl_false();
    }
    if (!g_raw_active && !GetConsoleMode(h, &g_orig_in_mode)) {
        ReleaseSRWLockExclusive(&g_rl_lock);
        return npl_false();
    }
    DWORD base_mode = g_orig_in_mode & ~(ENABLE_ECHO_INPUT | ENABLE_LINE_INPUT | ENABLE_PROCESSED_INPUT);
    DWORD vt_mode = base_mode | ENABLE_VIRTUAL_TERMINAL_INPUT;
    if (!SetConsoleMode(h, vt_mode) && !SetConsoleMode(h, base_mode)) {
        ReleaseSRWLockExclusive(&g_rl_lock);
        return npl_false();
    }
    HANDLE h_out = GetStdHandle(STD_OUTPUT_HANDLE);
    if (h_out != INVALID_HANDLE_VALUE && h_out != NULL) {
        DWORD out_mode = 0;
        if (!g_out_mode_saved && GetConsoleMode(h_out, &out_mode)) {
            g_orig_out_mode = out_mode;
            g_out_mode_saved = 1;
        }
        if (g_out_mode_saved) {
            SetConsoleMode(h_out, g_orig_out_mode | ENABLE_VIRTUAL_TERMINAL_PROCESSING);
        }
    }
    g_utf8_pending = 0;
    g_utf8_count = 0;
    g_raw_active = 1;
    ReleaseSRWLockExclusive(&g_rl_lock);
    return npl_true();
#else
    if (!isatty(fd)) return npl_false();
    pthread_mutex_lock(&g_rl_mutex);
    if (!g_raw_active && tcgetattr(fd, &g_orig_termios) == -1) {
        pthread_mutex_unlock(&g_rl_mutex);
        return npl_false();
    }
    struct termios raw = g_orig_termios;
    raw.c_iflag &= (tcflag_t)~(BRKINT | ICRNL | INPCK | ISTRIP | IXON);
    raw.c_cflag |= (tcflag_t)(CS8);
    raw.c_lflag &= (tcflag_t)~(ECHO | ICANON | IEXTEN | ISIG);
    raw.c_cc[VMIN] = 1;
    raw.c_cc[VTIME] = 0;
    if (tcsetattr(fd, TCSADRAIN, &raw) < 0) {
        pthread_mutex_unlock(&g_rl_mutex);
        return npl_false();
    }
    g_raw_active = 1;
    pthread_mutex_unlock(&g_rl_mutex);
    return npl_true();
#endif
}

NplVal npl_rl_raw_leave(NplVal fd_val)
{
    if (!npl_is_fixnum(fd_val)) return npl_unspecified();
    int fd = (int)npl_fixnum_value(fd_val);
#ifdef _WIN32
    AcquireSRWLockExclusive(&g_rl_lock);
    if (g_raw_active) {
        HANDLE h = (HANDLE)_get_osfhandle(fd);
        if (h != INVALID_HANDLE_VALUE) SetConsoleMode(h, g_orig_in_mode);
        if (g_out_mode_saved) {
            HANDLE h_out = GetStdHandle(STD_OUTPUT_HANDLE);
            if (h_out != INVALID_HANDLE_VALUE && h_out != NULL) {
                SetConsoleMode(h_out, g_orig_out_mode);
            }
            g_out_mode_saved = 0;
        }
        g_utf8_pending = 0;
        g_utf8_count = 0;
        g_raw_active = 0;
    }
    ReleaseSRWLockExclusive(&g_rl_lock);
#else
    pthread_mutex_lock(&g_rl_mutex);
    if (g_raw_active) {
        tcsetattr(fd, TCSADRAIN, &g_orig_termios);
        g_raw_active = 0;
    }
    pthread_mutex_unlock(&g_rl_mutex);
#endif
    return npl_unspecified();
}

NplVal npl_rl_read_byte(NplVal fd_val)
{
    if (!npl_is_fixnum(fd_val)) return npl_false();
    int fd = (int)npl_fixnum_value(fd_val);
#ifdef _WIN32
    AcquireSRWLockExclusive(&g_rl_lock);
    if (g_utf8_count > 0) {
        unsigned char b = (unsigned char)(g_utf8_pending & 0xFFu);
        g_utf8_pending >>= 8;
        g_utf8_count--;
        ReleaseSRWLockExclusive(&g_rl_lock);
        return npl_fixnum((int64_t)b);
    }
    ReleaseSRWLockExclusive(&g_rl_lock);

    HANDLE h = (HANDLE)_get_osfhandle(fd);
    if (h == INVALID_HANDLE_VALUE) return npl_false();

    DWORD cmode = 0;
    if (GetConsoleMode(h, &cmode)) {
        WCHAR wch = 0;
        WCHAR wch2 = 0;
        DWORD nread = 0;
        BOOL ok = FALSE;
        npl_gc_block_begin();
        ok = ReadConsoleW(h, &wch, 1, &nread, NULL);
        if (ok && nread == 1 && wch >= 0xD800u && wch <= 0xDBFFu) {
            DWORD nread2 = 0;
            if (ReadConsoleW(h, &wch2, 1, &nread2, NULL) && nread2 == 1) {
                /* paired surrogate read */
            } else {
                wch2 = 0;
            }
        }
        npl_gc_block_end();
        if (!ok || nread == 0) return npl_false();

        uint32_t cp = (uint32_t)wch;
        if (wch >= 0xD800u && wch <= 0xDBFFu && wch2 >= 0xDC00u && wch2 <= 0xDFFFu) {
            cp = 0x10000u + (((uint32_t)(wch - 0xD800u) << 10) | (uint32_t)(wch2 - 0xDC00u));
        }

        if (cp < 0x80u) {
            return npl_fixnum((int64_t)cp);
        }
        unsigned char first = 0;
        uint32_t rest = 0;
        int rest_len = 0;
        if (cp < 0x800u) {
            first = (unsigned char)(0xC0u | (cp >> 6));
            rest = (uint32_t)(0x80u | (cp & 0x3Fu));
            rest_len = 1;
        } else if (cp < 0x10000u) {
            first = (unsigned char)(0xE0u | (cp >> 12));
            rest = (uint32_t)(0x80u | ((cp >> 6) & 0x3Fu))
                 | ((uint32_t)(0x80u | (cp & 0x3Fu)) << 8);
            rest_len = 2;
        } else {
            first = (unsigned char)(0xF0u | (cp >> 18));
            rest = (uint32_t)(0x80u | ((cp >> 12) & 0x3Fu))
                 | ((uint32_t)(0x80u | ((cp >> 6) & 0x3Fu)) << 8)
                 | ((uint32_t)(0x80u | (cp & 0x3Fu)) << 16);
            rest_len = 3;
        }
        AcquireSRWLockExclusive(&g_rl_lock);
        g_utf8_pending = rest;
        g_utf8_count = rest_len;
        ReleaseSRWLockExclusive(&g_rl_lock);
        return npl_fixnum((int64_t)first);
    }

    unsigned char ch = 0;
    DWORD nread = 0;
    BOOL ok = FALSE;
    npl_gc_block_begin();
    ok = ReadFile(h, &ch, 1, &nread, NULL);
    npl_gc_block_end();
    if (!ok || nread == 0) return npl_false();
    return npl_fixnum((int64_t)ch);
#else
    unsigned char ch = 0;
    int n = 0;
    npl_gc_block_begin();
    do {
        n = (int)read(fd, &ch, 1);
    } while (n < 0 && errno == EINTR);
    npl_gc_block_end();
    if (n <= 0) return npl_false();
    return npl_fixnum((int64_t)ch);
#endif
}

NplVal npl_rl_terminal_cols(NplVal fd_val)
{
    int cols = 80;
    if (npl_is_fixnum(fd_val)) {
        int fd = (int)npl_fixnum_value(fd_val);
#ifdef _WIN32
        CONSOLE_SCREEN_BUFFER_INFO csbi;
        HANDLE h = (HANDLE)_get_osfhandle(fd);
        if (h != INVALID_HANDLE_VALUE && GetConsoleScreenBufferInfo(h, &csbi)) {
            int w = csbi.srWindow.Right - csbi.srWindow.Left + 1;
            if (w > 0) cols = w;
        }
#else
        struct winsize ws;
        if (ioctl(fd, TIOCGWINSZ, &ws) == 0 && ws.ws_col > 0)
            cols = (int)ws.ws_col;
#endif
    }
    return npl_fixnum((int64_t)cols);
}
