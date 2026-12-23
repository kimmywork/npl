/*
 * diag.c — in-process diagnostics: counters, SIGUSR1 snapshots, a sampling
 * profiler and a crash backtrace.
 *
 * See diag.h for the environment switches. Three constraints shape the code:
 *
 *   - the signal handlers only set flags and write() to a descriptor that is
 *     already open, so they never allocate or take a lock;
 *   - the snapshot runs on a dedicated thread that the handler wakes with one
 *     byte through a pipe, so it can format and read subsystem state while the
 *     rest of the program is stuck;
 *   - everything is installed only when asked for, and the counters cost one
 *     relaxed load when they are off.
 *
 * The profiler is best-effort by design: backtrace() is not guaranteed
 * async-signal-safe, so the stack depth is fixed, the buffers are static and
 * pre-touched at init, and a sample that cannot be taken is dropped rather
 * than allowed to allocate inside the handler.
 */
#define _DARWIN_C_SOURCE
#define _GNU_SOURCE

#include "bibop.h"
#include "diag.h"
#include "dap.h"

#include "heap.h"
#include "npl.h"
#include "thread.h"

#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#ifdef _WIN32
#include <windows.h>
#else
#include <execinfo.h>
#include <pthread.h>
#include <signal.h>
#include <sys/time.h>
#include <unistd.h>
#endif

NplDiagCounters npl_diag_counters;
int npl_diag_stats = 0;

/* ---- formatting helpers (no allocation) ---- */

static size_t append_text(char *buffer, size_t used, size_t capacity,
                          const char *text)
{
    size_t length = strlen(text);
    if (used + length >= capacity) length = capacity - 1 - used;
    memcpy(buffer + used, text, length);
    return used + length;
}

static size_t append_u64(char *buffer, size_t used, size_t capacity,
                         uint64_t value)
{
    char digits[24];
    size_t count = 0;
    if (value == 0) digits[count++] = '0';
    while (value > 0 && count < sizeof(digits)) {
        digits[count++] = (char)('0' + (value % 10));
        value /= 10;
    }
    while (count > 0) {
        if (used + 1 >= capacity) break;
        buffer[used++] = digits[--count];
    }
    return used;
}

#ifdef _WIN32
/* Windows has no SIGUSR1 and no write(2) on fd 2; the snapshot still works
 * when a test calls npl_diag_dump directly, it just cannot be triggered by a
 * signal. */
static void write_all(int fd, const char *text, size_t length)
{
    (void)fd;
    HANDLE error = GetStdHandle(STD_ERROR_HANDLE);
    while (length > 0) {
        DWORD written = 0;
        if (!WriteFile(error, text, (DWORD)length, &written, NULL) ||
            written == 0)
            return;
        text += written;
        length -= written;
    }
}
#else
static void write_all(int fd, const char *text, size_t length)
{
    while (length > 0) {
        ssize_t written = write(fd, text, length);
        if (written <= 0) {
            if (errno == EINTR) continue;
            return;
        }
        text += written;
        length -= (size_t)written;
    }
}
#endif

static void write_line(int fd, const char *text)
{
    write_all(fd, text, strlen(text));
}

static void write_metric(int fd, const char *key, uint64_t value)
{
    char buffer[192];
    size_t used = append_text(buffer, 0, sizeof(buffer), "diag ");
    used = append_text(buffer, used, sizeof(buffer), key);
    used = append_text(buffer, used, sizeof(buffer), "=");
    used = append_u64(buffer, used, sizeof(buffer), value);
    buffer[used++] = '\n';
    write_all(fd, buffer, used);
}

/* ---- snapshot ---- */

void npl_diag_dump(int fd, const char *reason)
{
    write_line(fd, "diag-dump begin\n");
    if (reason) {
        char line[128];
        size_t used = append_text(line, 0, sizeof(line), "diag reason=");
        used = append_text(line, used, sizeof(line), reason);
        line[used++] = '\n';
        write_all(fd, line, used);
    }

    const NplDiagCounters *c = &npl_diag_counters;
    write_metric(fd, "alloc.tlab_refills", c->tlab_refills);
    write_metric(fd, "alloc.free_bin_steps", c->free_bin_steps);
    write_metric(fd, "alloc.free_bin_steps_max", c->free_bin_steps_max);
    write_metric(fd, "alloc.chunk_maps", c->chunk_maps);
    write_metric(fd, "alloc.large_allocations", c->large_allocations);
    write_metric(fd, "alloc.chunks", (uint64_t)npl_heap_chunk_count());
    write_metric(fd, "alloc.chunk_bytes", (uint64_t)npl_heap_chunk_bytes());
    write_metric(fd, "alloc.live_bytes", (uint64_t)npl_gc_allocated());
    write_metric(fd, "alloc.live_objects", (uint64_t)npl_gc_live_objects());

    NplBibopDiagStats bibop;
    npl_bibop_diag_stats(&bibop);
    write_metric(fd, "bibop.mapped_bytes", (uint64_t)bibop.mapped_bytes);
    write_metric(fd, "bibop.committed_bytes", (uint64_t)bibop.committed_bytes);
    write_metric(fd, "bibop.young_pages", (uint64_t)bibop.young_pages);
    write_metric(fd, "bibop.old_pages", (uint64_t)bibop.old_pages);
    write_metric(fd, "bibop.free_pages", (uint64_t)bibop.free_pages);
    write_metric(fd, "bibop.pinned_pages", (uint64_t)bibop.pinned_pages);
    write_metric(fd, "bibop.remembered_pages",
                 (uint64_t)bibop.remembered_pages);

    write_metric(fd, "gc.full_collections", (uint64_t)npl_gc_collections());
    write_metric(fd, "gc.minor_collections",
                 (uint64_t)npl_gc_minor_collections());
    write_metric(fd, "gc.full_threshold", (uint64_t)npl_gc_threshold());
    write_metric(fd, "gc.promoted_bytes_since_full",
                 (uint64_t)npl_gc_promoted_since_full());
    write_metric(fd, "gc.reclaimed_bytes", (uint64_t)npl_gc_reclaimed_bytes());
    write_metric(fd, "gc.stw_micros_total", c->stw_micros_total);
    write_metric(fd, "gc.stw_micros_max", c->stw_micros_max);
    write_metric(fd, "gc.stw_park_micros_total", c->stw_park_micros_total);
    write_metric(fd, "gc.stw_park_micros_max", c->stw_park_micros_max);
    write_metric(fd, "gc.block_parks", npl_gc_block_parks());
    write_metric(fd, "sched.cancel_requests", c->cancel_requests);
    write_metric(fd, "sched.cancel_latency_micros_max",
                 c->cancel_latency_micros_max);
    write_metric(fd, "gc.stack_scan_bytes_total", c->stack_scan_bytes_total);
    write_metric(fd, "gc.stack_scan_bytes_max", c->stack_scan_bytes_max);
    write_metric(fd, "gc.stack_exact_bytes_skipped", c->stack_exact_bytes_skipped);
    write_metric(fd, "gc.stack_exempt_frames", c->stack_exempt_frames);
    write_metric(fd, "gc.stack_exempt_bytes_skipped", c->stack_exempt_bytes_skipped);
    write_metric(fd, "gc.bibop_compacted_pages", c->bibop_compacted_pages);
    write_metric(fd, "gc.bibop_compacted_pairs", c->bibop_compacted_pairs);
    write_metric(fd, "gc.parallel_mark_runs", c->parallel_mark_runs);
    write_metric(fd, "gc.mark_micros_total", c->mark_micros_total);
    write_metric(fd, "gc.remembered_peak", c->remembered_peak);

    write_metric(fd, "sched.vthreads_created", c->vthreads_created);
    write_metric(fd, "sched.vthreads_parked",
                 (uint64_t)npl_vthread_diag_parked());
    write_metric(fd, "sched.threads_attached",
                 (uint64_t)npl_thread_diag_attached());
    write_metric(fd, "sched.threads_blocked",
                 (uint64_t)npl_coordinator_diag_blocked());
    write_metric(fd, "io.poller_waiters",
                 (uint64_t)npl_io_poller_diag_waiters());
    write_metric(fd, "io.poller_waits", c->poller_waits);
    write_metric(fd, "io.poller_wakeups", c->poller_wakeups);
    write_line(fd, "diag-dump end\n");
}

#ifndef _WIN32
/* ---- snapshot trigger thread ---- */

static int g_dump_pipe[2] = { -1, -1 };
static pthread_t g_dump_thread;

static void *dump_thread_main(void *argument)
{
    (void)argument;
    char byte = 0;
    for (;;) {
        ssize_t got = read(g_dump_pipe[0], &byte, 1);
        if (got < 0 && errno == EINTR) continue;
        if (got <= 0) break;
        npl_diag_dump(STDERR_FILENO, "signal");
    }
    return NULL;
}

static void dump_handler(int signal_number)
{
    (void)signal_number;
    if (g_dump_pipe[1] >= 0) {
        char byte = 1;
        ssize_t ignored = write(g_dump_pipe[1], &byte, 1);
        (void)ignored;
    }
}

/* ---- crash handler ---- */

static void crash_handler(int signal_number)
{
    static const char header[] = "diag-crash begin\n";
    (void)write(STDERR_FILENO, header, sizeof(header) - 1);
    npl_diag_dump(STDERR_FILENO, "crash");
    void *frames[48];
    int count = backtrace(frames, 48);
    if (count > 0) backtrace_symbols_fd(frames, count, STDERR_FILENO);
    static const char footer[] = "diag-crash end\n";
    (void)write(STDERR_FILENO, footer, sizeof(footer) - 1);
    /* Keep the original exit status. */
    signal(signal_number, SIG_DFL);
    raise(signal_number);
}

/* ---- sampling profiler ---- */

#define NPL_PROFILE_DEPTH 24
#define NPL_PROFILE_SLOTS 4096

static void *g_profile_frames[NPL_PROFILE_SLOTS][NPL_PROFILE_DEPTH];
static unsigned g_profile_written = 0;   /* atomic slot allocator */

static void profile_handler(int signal_number)
{
    (void)signal_number;
    unsigned slot = __atomic_fetch_add(&g_profile_written, 1, __ATOMIC_RELAXED);
    if (slot >= NPL_PROFILE_SLOTS) return;
    /* backtrace() itself may allocate on a first call; the init below takes
     * that first call outside the handler. The frames are copied into a
     * static slot, so the handler never allocates. */
    int depth = backtrace(g_profile_frames[slot], NPL_PROFILE_DEPTH);
    while (depth < NPL_PROFILE_DEPTH)
        g_profile_frames[slot][depth++] = NULL;
}

/* A name table for self-time. Fixed size and fixed storage so the exit path
 * cannot fail. The text is copied: backtrace_symbols() returns strings that
 * the caller frees, and keeping those pointers past the free is a
 * use-after-free that ASan reports the first time the profiler is used. */
#define NPL_PROFILE_NAMES 512
#define NPL_PROFILE_NAME_BYTES 128
static char g_profile_names[NPL_PROFILE_NAMES][NPL_PROFILE_NAME_BYTES];
static uint64_t g_profile_self[NPL_PROFILE_NAMES];
static unsigned g_profile_name_count = 0;

static unsigned profile_name_slot(const char *name)
{
    for (unsigned i = 0; i < g_profile_name_count; i++)
        if (strcmp(g_profile_names[i], name) == 0) return i;
    if (g_profile_name_count == NPL_PROFILE_NAMES) return NPL_PROFILE_NAMES - 1;
    snprintf(g_profile_names[g_profile_name_count],
             NPL_PROFILE_NAME_BYTES, "%s", name);
    return g_profile_name_count++;
}

static void profile_report(void)
{
    /* Samples arriving while the report runs would race the slot counter and
     * the name table. Stop the timer first. */
    struct itimerval stopped;
    memset(&stopped, 0, sizeof(stopped));
    (void)setitimer(ITIMER_PROF, &stopped, NULL);
    unsigned samples = g_profile_written;
    if (samples > NPL_PROFILE_SLOTS) samples = NPL_PROFILE_SLOTS;
    if (samples == 0) return;

    const char *out_path = getenv("NPL_SAMPLING_PROFILE_OUT");
    const char *counts = getenv("NPL_ENABLE_PROFILING");
    if (!out_path && !(counts && !strcmp(counts, "1")))
        out_path = getenv("NPL_PROFILE_OUT");
    FILE *folded = (out_path && *out_path) ? fopen(out_path, "w") : NULL;

    for (unsigned i = 0; i < samples; i++) {
        void **frames = g_profile_frames[i];
        int count = 0;
        while (count < NPL_PROFILE_DEPTH && frames[count]) count++;
        if (count == 0) continue;
        char **symbols = backtrace_symbols(frames, count);
        if (!symbols) continue;
        /* Folded stack: outermost frame first and the sample count last.
         * backtrace() gives frames[0] as the innermost, so walk backwards. */
        if (folded) {
            for (int f = count - 1; f >= 0; f--) {
                fputs(symbols[f], folded);
                fputc(f == 0 ? ' ' : ';', folded);
            }
            fputs("1\n", folded);
        }
        /* Self time is the innermost non-signal frame. */
        if (count > 2) {
            unsigned slot = profile_name_slot(symbols[2]);
            g_profile_self[slot]++;
        }
        free(symbols);
    }
    if (folded) fclose(folded);

    fprintf(stderr, "diag-profile samples=%u\n", samples);
    for (int rank = 0; rank < 20; rank++) {
        unsigned best = 0;
        for (unsigned i = 1; i < g_profile_name_count; i++)
            if (g_profile_self[i] > g_profile_self[best]) best = i;
        if (g_profile_name_count == 0 || g_profile_self[best] == 0) break;
        fprintf(stderr, "diag-profile self %5.1f%% %llu %s\n",
                100.0 * (double)g_profile_self[best] / (double)samples,
                (unsigned long long)g_profile_self[best],
                g_profile_names[best]);
        g_profile_self[best] = 0;
    }
}
#endif /* !_WIN32 */

/* ---- lifetime ---- */

#ifdef _WIN32
static void diag_profile_report(void) { }
#else
static void diag_profile_report(void) { profile_report(); }
#endif

static void diag_atexit(void)
{
    if (npl_diag_stats) npl_diag_dump(2, "exit");
    diag_profile_report();
}

static int env_flag(const char *name)
{
    const char *value = getenv(name);
    return value && *value && strcmp(value, "0") != 0;
}

void npl_diag_init(void)
{
    npl_dap_init();
    memset(&npl_diag_counters, 0, sizeof(npl_diag_counters));
    npl_diag_stats = env_flag("NPL_STATS");
    const char *profile_env = getenv("NPL_PROFILE");
    int profiling = profile_env && *profile_env;
    int crashing = env_flag("NPL_CRASH_BACKTRACE");
    if (!npl_diag_stats && !profiling && !crashing)
        return;   /* everything below is opt-in */
    atexit(diag_atexit);
#ifdef _WIN32
    /* Best-effort only: there is no SIGUSR1 and no setitimer. */
#else
    if (npl_diag_stats && pipe(g_dump_pipe) == 0) {
        fcntl(g_dump_pipe[1], F_SETFL, O_NONBLOCK);
        if (pthread_create(&g_dump_thread, NULL, dump_thread_main, NULL) == 0)
            (void)pthread_detach(g_dump_thread);
    }
    if (npl_diag_stats) {
        struct sigaction action;
        memset(&action, 0, sizeof(action));
        action.sa_handler = dump_handler;
    action.sa_flags = SA_RESTART;
        sigemptyset(&action.sa_mask);
        sigaction(SIGUSR1, &action, NULL);
#ifdef SIGINFO
        sigaction(SIGINFO, &action, NULL);
#endif
    }
    if (crashing) {
        struct sigaction crash;
        memset(&crash, 0, sizeof(crash));
        crash.sa_handler = crash_handler;
        crash.sa_flags = SA_RESTART;
        sigemptyset(&crash.sa_mask);
        sigaction(SIGSEGV, &crash, NULL);
        sigaction(SIGABRT, &crash, NULL);
        sigaction(SIGBUS, &crash, NULL);
    }
    if (profiling) {
        {
            char *end = NULL;
            errno = 0;
            long period = strtol(profile_env, &end, 10);
            if (errno != 0 || end == profile_env || *end != '\0' ||
                period <= 0 || period > 1000)
                period = 1;
            /* Take the first backtrace() (which may allocate) here. */
            void *warm[8];
            (void)backtrace(warm, 8);
            struct sigaction sample;
            memset(&sample, 0, sizeof(sample));
            sample.sa_handler = profile_handler;
            sample.sa_flags = SA_RESTART;
            sigemptyset(&sample.sa_mask);
            sigaction(SIGPROF, &sample, NULL);
            struct itimerval timer;
            memset(&timer, 0, sizeof(timer));
            /* tv_usec must stay below one second, so a 1000 ms period is
             * one second and zero microseconds, not 1000000. */
            timer.it_interval.tv_sec = (time_t)(period / 1000);
            timer.it_interval.tv_usec = (suseconds_t)((period % 1000) * 1000);
            timer.it_value = timer.it_interval;
            setitimer(ITIMER_PROF, &timer, NULL);
        }
    }
#endif
}
