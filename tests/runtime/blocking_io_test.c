/*
 * blocking_io_test.c — T1.3 blocking-call GC boundary.
 *
 * A reader thread blocks in fread() on a pipe with no writer while the main
 * thread forces full collections. The reader must publish its safe context
 * and park (npl_gc_block_begin), so the collector neither waits forever for
 * it nor loses a value reachable only from its C stack. A blocking waitpid
 * in run-process is covered by the same boundary.
 */
#ifdef __APPLE__
/* macOS hides mkdtemp when only _POSIX_C_SOURCE is defined. */
#define _DARWIN_C_SOURCE
#endif
#define _POSIX_C_SOURCE 200809L

#include "npl.h"
#include "thread.h"
#include "thread-sched.h"
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifdef _WIN32
#include "os-win32.h"
#include <io.h>
#else
#include <sys/stat.h>
#endif
#include <fcntl.h>
#include <unistd.h>

static int failures = 0;

typedef struct {
    int read_fd;
    NplVal port;
    volatile int entered;
    volatile int done;
} Shared;

static __attribute__((noinline)) NplVal make_register_root(void)
{
    return npl_cons(npl_fixnum(303), npl_fixnum(404));
}

static void *reader(void *argument)
{
    Shared *shared = (Shared *)argument;
    NplThreadContext *context = npl_thread_attach();
    uintptr_t marker = 0;
    (void)npl_gc_swap_stack_bottom((uintptr_t)(void *)&marker + 4096);
    (void)context;

    NplVal port = npl_port_from_fd(shared->read_fd, 1, 0, 1);
    npl_gc_root(&port);
    __atomic_store_n(&shared->port, port, __ATOMIC_RELEASE);
    /* Stack-only root: survives only if the collector scans the C stack. */
    volatile NplVal stack_keep = npl_cons(npl_fixnum(101), npl_fixnum(202));
    /* Register-only root: address never taken, kept in a callee-saved
 * register across npl_read_char() under -O2; survives only if
 * npl_gc_block_begin() captures callee-saved registers in a live frame. */
    NplVal reg_keep = make_register_root();
    __atomic_store_n(&shared->entered, 1, __ATOMIC_RELEASE);

    NplVal character = npl_read_char(port);   /* blocks until a byte arrives */
    (void)character;

    /* Exercise GC exclusion / inclusion around the post-blocking boundary. */
    npl_gc_exclude();
    npl_gc_include();

    if (npl_car(stack_keep) != npl_fixnum(101)) failures++;
    if (npl_cdr(stack_keep) != npl_fixnum(202)) failures++;
    if (npl_car(reg_keep) != npl_fixnum(303)) failures++;
    if (npl_cdr(reg_keep) != npl_fixnum(404)) failures++;
    npl_gc_unroot(&port);
    __atomic_store_n(&shared->done, 1, __ATOMIC_RELEASE);
    npl_thread_detach();
    return NULL;
}

/* A cooperative cancellation must be observed while another thread holds
 * g_shared_lock across a blocking read: the waiter polls between bounded
 * waits instead of sleeping in pthread_mutex_lock until the I/O finishes. */
static NplVal lock_waiter(NplVal environment, int64_t argc, NplVal *argv)
{
    (void)argc;
    /* Contend on the SAME port lock that the blocked reader holds. */
    npl_port_lock(environment);
    npl_port_unlock(environment);
    NplVal result = npl_fixnum(0);
    npl_tail_request_closure(argv[0], 1, &result);
    return npl_nil();
}

#ifndef _WIN32
static void *fifo_reader(void *path)
{
    npl_thread_attach();
    const char *name = path;
    NplVal port = npl_open_input_file(npl_string(name, strlen(name)));
    npl_gc_root(&port);
    if (npl_read_char(port) != npl_char('F')) failures++;
    (void)npl_close_port(port);
    npl_gc_unroot(&port);
    npl_thread_detach();
    return NULL;
}

static int test_fifo_open(void)
{
    char directory[] = "/tmp/npl-fifo-gc-XXXXXX";
    if (!mkdtemp(directory)) return 0;
    char path[sizeof(directory) + sizeof("/input")];
    snprintf(path, sizeof(path), "%s/input", directory);
    int ok = 0;
    if (mkfifo(path, 0600) != 0) goto cleanup;

    pthread_t thread;
    uint64_t before = npl_gc_block_parks();
    if (pthread_create(&thread, NULL, fifo_reader, path) != 0) goto cleanup;
    for (int attempts = 0; attempts < 3000 && npl_gc_block_parks() == before;
         ++attempts) {
        npl_safepoint_poll();
        usleep(1000);
    }
    int parked = npl_gc_block_parks() > before;
    /* No writer exists yet. The collector must finish while fopen waits. */
    if (parked) npl_gc_collect();
    npl_gc_exclude();
    int writer = open(path, O_WRONLY);
    if (writer >= 0) {
        /* Send the byte even when testing a runtime that failed to park. */
        ok = write(writer, "F", 1) == 1 && parked;
        close(writer);
    }
    pthread_join(thread, NULL);
    npl_gc_include();
cleanup:
    unlink(path);
    rmdir(directory);
    return ok;
}
#endif

int main(void)
{
#ifdef _WIN32
    npl_win32_alarm(60);
#else
    alarm(60);
#endif
    npl_runtime_init();
    int fds[2];
    int pipe_rc;
#ifdef _WIN32
    pipe_rc = _pipe(fds, 4096, _O_BINARY);
#else
    pipe_rc = pipe(fds);
#endif
    if (pipe_rc != 0) {
        fprintf(stderr, "FAIL: pipe\n");
        return 1;
    }
    Shared shared = { fds[0], npl_nil(), 0, 0 };
    pthread_t thread;
    /* Baseline before the reader exists, so any park it performs is counted
 * after this point. */
    uint64_t parks_before = npl_gc_block_parks();
    if (pthread_create(&thread, NULL, reader, &shared) != 0) {
        fprintf(stderr, "FAIL: pthread_create\n");
        return 1;
    }
    while (!__atomic_load_n(&shared.entered, __ATOMIC_ACQUIRE)) {
        npl_safepoint_poll();
        usleep(1000);
    }
    /* `entered` is published before npl_read_char, so it does not prove the
 * reader reached fread. Wait for the reader to actually park in the
 * GC-blocked state around fread instead of sleeping a fixed 50 ms. */
    int parked_waited = 0;
    while (npl_gc_block_parks() == parks_before) {
        if (++parked_waited > 60000) {
            fprintf(stderr, "FAIL: reader never parked in fread\n");
            return 1;
        }
        npl_safepoint_poll();
        usleep(1000);
    }
    for (int i = 0; i < 30; i++) npl_gc_collect();

    /* check: while reader is blocked in fread() on its pipe port,
 * symbol interning and an unrelated string port must progress without
 * contending on the blocked pipe's lock. */
    (void)npl_symbol("blocking-io-independent-symbol", 30);
    NplVal other = npl_open_output_string();
    npl_gc_root(&other);
    (void)npl_write_char(npl_char('X'), other);
    npl_gc_unroot(&other);

    /* Start a thread that contends for the SAME port lock while the reader is
 * still blocked in fread. Terminating it must complete before the pipe
 * is written to; the watchdog catches the unbounded mutex wait. */
    NplVal reader_port = __atomic_load_n(&shared.port, __ATOMIC_ACQUIRE);
    NplVal thunk = npl_make_closure(lock_waiter, reader_port, 1);
    npl_gc_root(&thunk);
    NplVal waiter_thread = npl_thread_make_prim(thunk, npl_false());
    npl_gc_root(&waiter_thread);
    /* No other thread is contending for the shared lock. Snapshot before
 * start so the waiter cannot race ahead of the measurement.
 * Waiting for that iteration, rather than elapsed time, proves the
 * cancellation poll runs in the GC-blocked retry loop itself. */
    uint64_t retries_before = npl_shared_lock_retries();
    (void)npl_thread_start(waiter_thread);
    int waited = 0;
    while (npl_shared_lock_retries() == retries_before) {
        if (++waited > 60000) {
            fprintf(stderr, "FAIL: waiter never reached the shared-lock retry loop\n");
            return 1;
        }
        npl_safepoint_poll();
        usleep(1000);
    }
    (void)npl_thread_terminate(waiter_thread);
    if (((NplThread *)npl_header(waiter_thread))->state !=
        NPL_THREAD_TERMINATED) {
        fprintf(stderr, "FAIL: cancellation while waiting for shared lock\n");
        failures++;
    }
    npl_gc_unroot(&waiter_thread);
    npl_gc_unroot(&thunk);

    if (write(fds[1], "A", 1) != 1) {
        fprintf(stderr, "FAIL: write\n");
        return 1;
    }
    npl_gc_exclude();
    pthread_join(thread, NULL);
    npl_gc_include();
    close(fds[1]);
    if (!__atomic_load_n(&shared.done, __ATOMIC_ACQUIRE)) failures++;
    npl_gc_collect();
#ifndef _WIN32
    if (!test_fifo_open()) {
        fprintf(stderr, "FAIL: FIFO open did not park for GC\n");
        failures++;
    }
#endif
    if (failures) {
        fprintf(stderr, "blocking io: %d failure(s)\n", failures);
        return 1;
    }
    puts("PASS: blocking fread parks for GC and keeps stack-only values alive");
    return 0;
}
