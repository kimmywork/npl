/*
 * diag.h — in-process diagnostics for environments without a debugger.
 *
 * The runtime can be attached to here only from inside the process: the
 * containers and CI runners this project targets deny ptrace, so lldb, gdb
 * and `sample` cannot see a hung or crashing process. These three facilities
 * cover that gap, and all of them are off unless an environment variable asks
 * for them:
 *
 *   NPL_STATS=1                 keep the counters below and print them at exit;
 *                               SIGUSR1 (and SIGINFO on macOS) dumps them on
 *                               demand, which is what a hung process needs.
 *   NPL_CRASH_BACKTRACE=1       install handlers for SIGSEGV/SIGABRT/SIGBUS
 *                               that print a native backtrace and the last GC
 *                               state, then re-raise so the exit status stays
 *                               the same.
 *   NPL_PROFILE=<milliseconds>  sample the stack with SIGPROF, and print the
 *                               hottest functions at exit. NPL_PROFILE_OUT
 *                               also writes FlameGraph folded stacks.
 *
 * Cost when disabled: one relaxed load of npl_diag_stats per counter update.
 * Nothing is allocated, no handler is installed, and no timer runs.
 */
#ifndef NPL_DIAG_H
#define NPL_DIAG_H

#include <stdint.h>

/* 1 when NPL_STATS asked for counters. Read without a lock. */
extern int npl_diag_stats;

/* All counters are monotonically increasing except the "current" ones, which
 * the dump fills from the subsystem at dump time. */
typedef struct {
    /* allocator */
    uint64_t tlab_refills;
    uint64_t free_bin_steps;
    uint64_t free_bin_steps_max;
    uint64_t chunk_maps;
    uint64_t large_allocations;
    /* collector */
    uint64_t stw_micros_total;
    uint64_t stw_micros_max;
    uint64_t stw_park_micros_total;
    uint64_t stw_park_micros_max;
    uint64_t cancel_requests;
    uint64_t cancel_latency_micros_max;
    uint64_t stack_scan_bytes_total;
    uint64_t stack_scan_bytes_max;
    uint64_t stack_exact_bytes_skipped;
    uint64_t stack_exempt_frames;
    uint64_t stack_exempt_bytes_skipped;
    uint64_t bibop_compacted_pages;
    uint64_t bibop_compacted_pairs;
    uint64_t parallel_mark_runs;
    uint64_t mark_micros_total;
    uint64_t remembered_peak;
    /* scheduler and I/O */
    uint64_t vthreads_created;
    uint64_t poller_wakeups;
    uint64_t poller_waits;
} NplDiagCounters;

extern NplDiagCounters npl_diag_counters;

#define NPL_DIAG_ADD(field, value)                                            \
    do {                                                                      \
        if (npl_diag_stats)                                                   \
            __atomic_fetch_add(&npl_diag_counters.field, (uint64_t)(value),   \
                               __ATOMIC_RELAXED);                             \
    } while (0)

#define NPL_DIAG_MAX(field, value)                                            \
    do {                                                                      \
        if (npl_diag_stats) {                                                 \
            uint64_t _diag_v = (uint64_t)(value);                             \
            uint64_t _diag_o = __atomic_load_n(&npl_diag_counters.field,      \
                                               __ATOMIC_RELAXED);             \
            while (_diag_v > _diag_o &&                                       \
                   !__atomic_compare_exchange_n(                              \
                       &npl_diag_counters.field, &_diag_o, _diag_v, 0,        \
                       __ATOMIC_RELAXED, __ATOMIC_RELAXED)) {                 \
            }                                                                 \
        }                                                                     \
    } while (0)

/* Read the environment, install the handlers it asks for, and start the dump
 * thread. Called once from runtime init. */
void npl_diag_init(void);
/* Write one complete snapshot to `fd`. Safe to call from the dump thread or
 * from a test; not async-signal-safe, and documented as such. */
void npl_diag_dump(int fd, const char *reason);

#endif /* NPL_DIAG_H */
