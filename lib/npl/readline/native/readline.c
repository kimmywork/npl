/* (npl readline) native terminal substrate (termios / Win32 console). */

#define _DARWIN_C_SOURCE
#define _POSIX_C_SOURCE 200809L

#include "npl.h"
#include "thread.h"

#ifdef _WIN32
#include <io.h>
#include <windows.h>
static SRWLOCK g_rl_lock = SRWLOCK_INIT;
static DWORD g_orig_in_mode = 0;
static int g_raw_active = 0;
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
    DWORD mode = g_orig_in_mode & ~(ENABLE_ECHO_INPUT | ENABLE_LINE_INPUT | ENABLE_PROCESSED_INPUT);
    if (!SetConsoleMode(h, mode)) {
        ReleaseSRWLockExclusive(&g_rl_lock);
        return npl_false();
    }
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
    if (tcsetattr(fd, TCSAFLUSH, &raw) < 0) {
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
        g_raw_active = 0;
    }
    ReleaseSRWLockExclusive(&g_rl_lock);
#else
    pthread_mutex_lock(&g_rl_mutex);
    if (g_raw_active) {
        tcsetattr(fd, TCSAFLUSH, &g_orig_termios);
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
    unsigned char ch = 0;
    int n = 0;
    npl_gc_block_begin();
#ifdef _WIN32
    n = _read(fd, &ch, 1);
#else
    do {
        n = (int)read(fd, &ch, 1);
    } while (n < 0 && errno == EINTR);
#endif
    npl_gc_block_end();
    if (n <= 0) return npl_false();
    return npl_fixnum((int64_t)ch);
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
