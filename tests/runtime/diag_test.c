/*
 * diag_test.c — the in-process diagnostics: counters, SIGUSR1, profiler and
 * crash handler.
 *
 * Runs itself as a child for the two modes that must exit (the profiler
 * reports from atexit, the crash handler re-raises a fatal signal), so each
 * is observed exactly as a user would observe it.
 */
#define _POSIX_C_SOURCE 200809L

#include "diag.h"
#include "npl.h"

#ifdef _WIN32
#include <stdio.h>
int main(void)
{
    printf("SKIP: diagnostics need POSIX signals and processes\n");
    return 0;
}
#else

#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

static int failures;

static void fail(const char *what)
{
    fprintf(stderr, "FAIL: %s\n", what);
    failures++;
}

static void sleep_ms(int ms)
{
    struct timespec ts = { ms / 1000, (long)(ms % 1000) * 1000000L };
    nanosleep(&ts, NULL);
}

static long file_size(const char *path)
{
    FILE *f = fopen(path, "rb");
    if (!f) return -1;
    fseek(f, 0, SEEK_END);
    long size = ftell(f);
    fclose(f);
    return size;
}

static int file_contains(const char *path, const char *needle)
{
    FILE *f = fopen(path, "rb");
    if (!f) return 0;
    char buffer[8192];
    size_t got = fread(buffer, 1, sizeof(buffer) - 1, f);
    fclose(f);
    buffer[got] = '\0';
    return strstr(buffer, needle) != NULL;
}

/* ---- child modes ---- */

static int profile_child(const char *out_path)
{
    volatile double sink = 0;
    for (int i = 0; i < 20000000; i++) sink += (double)i * 0.5;
    (void)sink;
    (void)out_path;
    return 0;
}

static int crash_child(void)
{
    volatile int *null_pointer = (int *)(void *)0;
    *null_pointer = 1;
    return 0;
}

/* ---- parent ---- */

static const char *g_self;

/* The profiler and the crash handler must be exercised by a process that has
 * not initialised the runtime yet: both are armed at init, and a fork of an
 * already-initialised process would inherit a finished once-guard and arm
 * nothing. Re-exec instead. */
static void exec_child(const char *mode, const char *extra,
                       const char *stderr_path)
{
    int error_fd = open(stderr_path, O_WRONLY | O_CREAT | O_TRUNC, 0600);
    if (error_fd >= 0) dup2(error_fd, STDERR_FILENO);
    char *arguments[4];
    arguments[0] = (char *)g_self;
    arguments[1] = (char *)mode;
    arguments[2] = (char *)extra;
    arguments[3] = NULL;
    execv(g_self, arguments);
    _exit(127);
}

int main(int argc, char **argv)
{
    g_self = argv[0];
    const char *mode = argc > 1 ? argv[1] : "all";
    if (strcmp(mode, "profile-child") == 0) {
        npl_runtime_init();
        return profile_child(argc > 2 ? argv[2] : NULL);
    }
    if (strcmp(mode, "crash-child") == 0) {
        npl_runtime_init();
        return crash_child();
    }

    /* The switches are read at runtime init, so set them first. */
    setenv("NPL_STATS", "1", 1);
    npl_runtime_init();

    /* 1. Counters actually move. */
    NplVal keep = npl_nil();
    npl_gc_root(&keep);
    for (int i = 0; i < 20000; i++) keep = npl_cons(npl_fixnum(i), keep);
    for (int i = 0; i < 2000; i++) (void)npl_float((double)i);
    for (int i = 0; i < 2; i++) {
        NplVal big = npl_make_string(npl_fixnum(1100000), npl_char('x'));
        (void)big;
    }
    npl_gc_collect();
    if (npl_diag_counters.tlab_refills == 0) fail("tlab_refills stayed zero");
    if (npl_diag_counters.chunk_maps == 0) fail("chunk_maps stayed zero");
    if (npl_diag_counters.large_allocations == 0)
        fail("large_allocations stayed zero");
    if (npl_diag_counters.stw_micros_total == 0)
        fail("stw time was not measured");
    if (npl_diag_counters.vthreads_created != 0)
        fail("vthreads_created moved without a virtual thread");

    /* 2. The snapshot is complete and names the subsystems. */
    char dump_path[256];
    snprintf(dump_path, sizeof(dump_path), "/tmp/npl-diag-dump-%d.txt",
             (int)getpid());
    int dump_fd = open(dump_path, O_WRONLY | O_CREAT | O_TRUNC, 0600);
    if (dump_fd < 0) {
        fail("cannot create the dump file");
    } else {
        npl_diag_dump(dump_fd, "test");
        close(dump_fd);
        if (!file_contains(dump_path, "diag-dump begin")) fail("dump header");
        if (!file_contains(dump_path, "alloc.chunk_bytes=")) fail("alloc block");
        if (!file_contains(dump_path, "gc.stw_micros_total=")) fail("gc block");
        if (!file_contains(dump_path, "sched.threads_attached="))
            fail("sched block");
        if (!file_contains(dump_path, "io.poller_waiters=")) fail("io block");
        unlink(dump_path);
    }

    /* 3. SIGUSR1 produces a snapshot on stderr without deadlocking. */
    char signal_path[256];
    snprintf(signal_path, sizeof(signal_path), "/tmp/npl-diag-sig-%d.txt",
             (int)getpid());
    int saved = dup(STDERR_FILENO);
    int signal_fd = open(signal_path, O_WRONLY | O_CREAT | O_TRUNC, 0600);
    if (signal_fd >= 0) {
        dup2(signal_fd, STDERR_FILENO);
        raise(SIGUSR1);
        int waited = 0;
        while (waited < 2000 && !file_contains(signal_path, "diag-dump end")) {
            sleep_ms(10);
            waited += 10;
        }
        dup2(saved, STDERR_FILENO);
        close(saved);
        close(signal_fd);
        if (!file_contains(signal_path, "diag-dump begin"))
            fail("SIGUSR1 did not produce a snapshot");
        unlink(signal_path);
    }

    /* 4. The profiler reports at exit and writes folded stacks. */
    char folded_path[256];
    snprintf(folded_path, sizeof(folded_path), "/tmp/npl-diag-fold-%d.txt",
             (int)getpid());
    char child_err[256];
    snprintf(child_err, sizeof(child_err), "/tmp/npl-diag-perr-%d.txt",
             (int)getpid());
    pid_t pid = fork();
    if (pid == 0) {
        setenv("NPL_PROFILE", "1", 1);
        setenv("NPL_STATS", "0", 1);
        setenv("NPL_PROFILE_OUT", folded_path, 1);
        exec_child("profile-child", NULL, child_err);
    }
    int status = 0;
    waitpid(pid, &status, 0);
    if (file_size(folded_path) <= 0) fail("profiler wrote no folded stacks");
    if (!file_contains(child_err, "diag-profile samples="))
        fail("profiler printed no summary");
    unlink(folded_path);
    unlink(child_err);

    /* 5. The crash handler prints a snapshot and keeps the signal status. */
    char crash_path[256];
    snprintf(crash_path, sizeof(crash_path), "/tmp/npl-diag-crash-%d.txt",
             (int)getpid());
    pid_t crash_pid = fork();
    if (crash_pid == 0) {
        setenv("NPL_CRASH_BACKTRACE", "1", 1);
        setenv("NPL_STATS", "0", 1);
        exec_child("crash-child", NULL, crash_path);
    }
    waitpid(crash_pid, &status, 0);
    if (!WIFSIGNALED(status)) fail("crash did not terminate by signal");
    if (!file_contains(crash_path, "diag-crash begin"))
        fail("crash handler printed no snapshot");
    if (!file_contains(crash_path, "diag-dump begin"))
        fail("crash handler printed no counters");
    unlink(crash_path);

    npl_gc_unroot(&keep);
    if (failures) {
        fprintf(stderr, "diag: %d failure(s)\n", failures);
        return 1;
    }
    printf("PASS: counters, snapshot, SIGUSR1, profiler, crash handler\n");
    return 0;
}

#endif /* !_WIN32 */
