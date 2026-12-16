/*
 * virtual_thread_test.c — substrate acceptance.
 *
 * Three virtual threads run on ONE carrier. Each suspends twice through the
 * one-shot scheduler continuation, so the carrier multiplexes them; each
 * keeps its own dynamic parameter binding across suspension; full collections
 * are forced while the other virtual threads are suspended, proving that the
 * heap tokens and their dynamic state are GC roots. Reaching the private CPS
 * root records the end-result without terminating the carrier.
 */
#define _POSIX_C_SOURCE 200809L

#ifdef _WIN32
#include "os-win32.h"
#include <winsock2.h>
#include <ws2tcpip.h>
#else
#include <unistd.h>
#endif
#include "io-poller.h"
#include "npl.h"
#include "thread.h"
#include "thread-sched.h"
#include <pthread.h>
#include <sched.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define NTHREADS 3
#define NSTEPS 4

/* Incremented from concurrent threads via __sync_fetch_and_add. */
static int failures;
static NplVal g_vts[NTHREADS];
static NplVal g_param;
static int g_progress[NTHREADS];
static int g_order[NTHREADS * NSTEPS];
static int g_order_count;
static pthread_mutex_t g_order_lock = PTHREAD_MUTEX_INITIALIZER;
/* Shared between the collector thread and main: volatile would give neither
 * atomicity nor ordering, so both use __atomic_* builtins below. */
static int g_gc_done;
static int g_gc_collections;

/* A second mutator forces full collections continuously while the carrier
 * multiplexes virtual threads. Suspended tokens then have no live C frame
 * on any stack and must survive purely through the virtual-thread records. */
static void *gc_worker(void *argument)
{
    (void)argument;
    uintptr_t marker = 0;
    (void)npl_thread_attach_exact(
        (uintptr_t)(void *)&marker + sizeof(marker));
    while (!__atomic_load_n(&g_gc_done, __ATOMIC_ACQUIRE) &&
           __atomic_load_n(&g_gc_collections, __ATOMIC_RELAXED) < 1000) {
        npl_gc_collect();
        __sync_fetch_and_add(&g_gc_collections, 1);
        /* Leave a window for an idle carrier to clear its blocked state;
         * a tight collect loop would starve npl_gc_block_end. */
#ifdef _WIN32
        Sleep(1);
#else
        usleep(1000);
#endif
    }
    npl_thread_detach();
    return NULL;
}

static void fail(const char *what)
{
    fprintf(stderr, "FAIL: %s\n", what);
    __sync_fetch_and_add(&failures, 1);
}

static void record(int index)
{
    pthread_mutex_lock(&g_order_lock);
    if (g_order_count < NTHREADS * NSTEPS)
        g_order[g_order_count] = index;
    g_order_count++;
    pthread_mutex_unlock(&g_order_lock);
}

/* A binding chain stays length 1 when its owner is re-stamped on migration;
 * without re-localization every post-migration parameter-set! COW-clones a
 * node and the chain grows. */
static int parameter_chain_length(void)
{
    int length = 0;
    for (NplVal rest = npl_ctx()->current_parameters;
         npl_is_ptr(rest) &&
         npl_header(rest)->tag == BOX_PARAMETER_BINDING;
         rest = ((NplParameterBinding *)npl_header(rest))->parent)
        length++;
    return length;
}

/* One step of a virtual thread. The trailing argument is the resume value
 * (unspecified); the environment is the virtual thread's index. */
static NplVal step(NplVal environment, int64_t argc, NplVal *argv)
{
    (void)argc;
    (void)argv;
    int index = (int)npl_fixnum_value(environment);
    int step_index = __sync_fetch_and_add(&g_progress[index], 1);
    record(index);

    /* The virtual thread's own parameter binding must survive suspension and
 * must not be visible to any other virtual thread. */
    NplVal observed = npl_parameter_ref(g_param);
    if (!npl_is_fixnum(observed) ||
        npl_fixnum_value(observed) != 100 + index)
        fail("dynamic parameter isolation across virtual threads");
    if (npl_is_false(npl_vthread_current()))
        fail("current virtual thread not mounted");
    (void)npl_parameter_set(g_param, npl_fixnum(100 + index));
    if (parameter_chain_length() != 1)
        fail("parameter binding chain grew across carrier migration");

    /* Churn the heap so a missing GC edge is not masked by a still-clean
 * allocation region, then force a collection while the other virtual
 * threads' tokens are suspended. */
    for (int i = 0; i < 32; i++)
        (void)npl_cons(npl_fixnum(i), environment);
    npl_gc_collect();

    if (step_index + 1 < NSTEPS) {
        NplVal token = npl_make_closure(step, environment, 1);
        npl_vthread_park(token);
        return npl_nil();
    }

    NplVal result = npl_fixnum(index);
    NplVal root = npl_vthread_root();
    npl_tail_request_closure(root, 1, &result);
    return npl_nil();
}

static NplVal thunk(NplVal environment, int64_t argc, NplVal *argv)
{
    (void)argc;
    (void)argv;
    int index = (int)npl_fixnum_value(environment);
    (void)npl_parameter_set(g_param, npl_fixnum(100 + index));
    return step(environment, 0, NULL);
}

/* ---- phase 2: synchronous blocking work on the helper-worker pool ---- */

static NplVal async_work(NplVal environment, int64_t argc, NplVal *argv)
{
    (void)argc;
    /* The thunk must run on a helper, never on a carrier with a mounted
 * virtual thread; otherwise the carrier would be blocked by the work. */
    if (!npl_is_false(npl_vthread_current()))
        fail("blocking work ran on a carrier instead of a helper");
    for (int i = 0; i < 16; i++)
        (void)npl_cons(npl_fixnum(i), environment);
    NplVal result = npl_fixnum(700 + (int)npl_fixnum_value(environment));
    npl_tail_request_closure(argv[0], 1, &result);
    return npl_nil();
}

static NplVal async_after(NplVal environment, int64_t argc, NplVal *argv)
{
    (void)argc;
    int index = (int)npl_fixnum_value(environment);
    if (!npl_is_fixnum(argv[0]) || npl_fixnum_value(argv[0]) != 700 + index)
        fail("helper work result was not delivered to the virtual thread");
    NplVal root = npl_vthread_root();
    npl_tail_request_closure(root, 1, &argv[0]);
    return npl_nil();
}

static NplVal async_thunk(NplVal environment, int64_t argc, NplVal *argv)
{
    (void)argc;
    (void)argv;
    NplVal work = npl_make_closure(async_work, environment, 1);
    NplVal after = npl_make_closure(async_after, environment, 1);
    npl_vthread_await(work, after);
    return npl_nil();
}

/* ---- phase 3: the production scheduler ----
 *
 * Phases 1 and 2 run with forced migration, which pins every park to the
 * next carrier and disables stealing, so they never touch the injection
 * queue or a steal. This phase turns that off and runs many virtual threads
 * that mix plain yields, sleeps and blocking work: work is stolen between
 * the per-carrier queues and every external resume (timer expiry, helper
 * completion) goes through the injection queue. Nothing about the order is
 * deterministic here; what must hold is that every thread runs every step
 * exactly once and terminates. A lost wakeup shows up as a hang (the alarm)
 * and a double resume as a wrong count. */
#define NPHASE3 64
#define PHASE3_STEPS 8

static NplVal g_phase3[NPHASE3];
static int g_phase3_steps[NPHASE3];
static npl_io_fd_t g_io_pair[2];

/* A descriptor pair for the I/O waits: a pipe on POSIX, a loopback TCP pair
 * on Windows, where the poller needs a SOCKET rather than a CRT fd. */
#ifdef _WIN32
static int make_io_pair(npl_io_fd_t out[2])
{
    SOCKET listener = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    if (listener == INVALID_SOCKET) return -1;
    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    addr.sin_port = 0;
    if (bind(listener, (struct sockaddr *)&addr, sizeof(addr)) != 0 ||
        listen(listener, 1) != 0) {
        closesocket(listener);
        return -1;
    }
    int alen = (int)sizeof(addr);
    if (getsockname(listener, (struct sockaddr *)&addr, &alen) != 0) {
        closesocket(listener);
        return -1;
    }
    SOCKET writer = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    if (writer == INVALID_SOCKET) {
        closesocket(listener);
        return -1;
    }
    if (connect(writer, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
        closesocket(writer);
        closesocket(listener);
        return -1;
    }
    SOCKET reader = accept(listener, NULL, NULL);
    closesocket(listener);
    if (reader == INVALID_SOCKET) {
        closesocket(writer);
        return -1;
    }
    out[0] = (npl_io_fd_t)reader;
    out[1] = (npl_io_fd_t)writer;
    return 0;
}

static void close_io_pair(void)
{
    closesocket((SOCKET)g_io_pair[0]);
    closesocket((SOCKET)g_io_pair[1]);
}

static void signal_io_pair(void)
{
    const char ready[] = "ready";
    (void)send((SOCKET)g_io_pair[1], ready, (int)sizeof(ready), 0);
}
#else
static int make_io_pair(npl_io_fd_t out[2])
{
    int fds[2];
    if (pipe(fds) != 0) return -1;
    out[0] = (npl_io_fd_t)fds[0];
    out[1] = (npl_io_fd_t)fds[1];
    return 0;
}

static void close_io_pair(void)
{
    close((int)g_io_pair[0]);
    close((int)g_io_pair[1]);
}

static void signal_io_pair(void)
{
    const char ready[] = "ready";
    ssize_t written = write((int)g_io_pair[1], ready, sizeof(ready));
    (void)written;
}
#endif

static NplVal phase3_work(NplVal environment, int64_t argc, NplVal *argv)
{
    (void)argc;
    if (!npl_is_false(npl_vthread_current()))
        fail("phase 3 blocking work ran on a carrier instead of a helper");
    NplVal result = npl_fixnum(0);
    npl_tail_request_closure(argv[0], 1, &result);
    return npl_nil();
}

static NplVal phase3_step(NplVal environment, int64_t argc, NplVal *argv)
{
    (void)argc;
    (void)argv;
    int index = (int)npl_fixnum_value(environment);
    int step_index = __sync_fetch_and_add(&g_phase3_steps[index], 1);
    /* Step 3 parks on the shared descriptor, so the step that follows it is
     * resumed with the poller's result. It has to be readiness: the data is
     * there from the start, and a wait that fell through to its deadline
     * would still let the thread finish, which is exactly the silent failure
     * this phase is here to catch. */
    if (step_index > 0 && step_index % 4 == 0) {
        if (!npl_is_fixnum(argv[0]) ||
            npl_fixnum_value(argv[0]) != NPL_IO_RES_READY)
            fail("phase 3 I/O wait did not report readiness");
    }
    /* Churn the heap so a collection can land in any scheduling state. */
    for (int i = 0; i < 8; i++)
        (void)npl_cons(npl_fixnum(i), environment);
    if (step_index + 1 >= PHASE3_STEPS) {
        NplVal result = npl_fixnum(index);
        NplVal root = npl_vthread_root();
        npl_tail_request_closure(root, 1, &result);
        return npl_nil();
    }
    NplVal token = npl_make_closure(phase3_step, environment, 1);
    switch (step_index % 4) {
    case 3: {
        /* Park on a descriptor every other virtual thread is also parked
         * on: one fd entry, many waiters, one aggregate interest mask. */
        npl_io_arm_wait(npl_fixnum((int64_t)g_io_pair[0]),
                        npl_fixnum(NPL_IO_READ), npl_fixnum(5000));
        npl_vthread_park(token);
        break;
    }
    case 1: {
        /* An absolute SRFI 18 time one millisecond out. */
        NplVal now = npl_current_time();
        NplVal deadline =
            npl_thread_time(((NplTime *)npl_header(now))->seconds + 0.001);
        npl_vthread_arm_sleep(deadline);
        npl_vthread_park(token);
        break;
    }
    case 2: {
        NplVal work = npl_make_closure(phase3_work, environment, 1);
        npl_vthread_await(work, token);
        break;
    }
    default:
        npl_vthread_park(token);
        break;
    }
    return npl_nil();
}

static NplVal phase3_thunk(NplVal environment, int64_t argc, NplVal *argv)
{
    (void)argc;
    (void)argv;
    return phase3_step(environment, 0, NULL);
}

int main(int argc, char **argv)
{
    int carriers = (argc > 1) ? atoi(argv[1]) : 1;
    if (carriers < 1) carriers = 1;
#ifdef _WIN32
    npl_win32_alarm(120);
#else
    alarm(120);
#endif
    uintptr_t stack_marker = 0;
    npl_runtime_init();
    /* Cover main()'s frame: runtime_init_once recorded a marker deeper on
 * the stack, while Phase 2 allocates while gc_worker is collecting. */
    (void)npl_gc_swap_stack_bottom(
        (uintptr_t)(void *)&stack_marker + sizeof(stack_marker));

    npl_gc_root(&g_param);
    g_param = npl_make_parameter(npl_nil(), npl_fixnum(-1));

    for (int i = 0; i < NTHREADS; i++) {
        npl_gc_root(&g_vts[i]);
        NplVal environment = npl_fixnum(i);
        NplVal procedure = npl_make_closure(thunk, environment, 1);
        g_vts[i] = npl_vthread_make(procedure, npl_false(), npl_nil());
        if (npl_is_false(npl_vthread_p(g_vts[i])))
            fail("virtual-thread? predicate");
    }

    npl_virtual_thread_set_carriers(carriers);
    /* Keep this harness deterministic: enqueue the whole batch before any
 * carrier starts. Production virtual-thread-start! starts the scheduler
 * immediately. */
    npl_virtual_thread_defer_start();
    /* Enqueue the whole batch before any carrier starts: with one carrier
 * this gives deterministic round-robin; with M carriers it spreads the
 * initial batch across the per-carrier queues. */
    for (int i = 0; i < NTHREADS; i++) npl_vthread_start(g_vts[i]);

    pthread_t collector;
    if (pthread_create(&collector, NULL, gc_worker, NULL) != 0)
        fail("cannot start collector thread");
    npl_virtual_thread_run();

    for (int i = 0; i < NTHREADS; i++) {
        NplVal result = npl_vthread_join(g_vts[i]);
        if (!npl_is_fixnum(result) || npl_fixnum_value(result) != i)
            fail("end-result of virtual thread");
        if (!npl_is_false(npl_vthread_end_exception(g_vts[i])))
            fail("unexpected end-exception");
        if (npl_vthread_park_count(g_vts[i]) != NSTEPS - 1)
            fail("park count");
        if (npl_vthread_resume_count(g_vts[i]) != NSTEPS - 1)
            fail("one-shot resume count");
        /* With M > 1 every park hands the virtual thread to the next
 * carrier, so every resume is a migration. With one carrier there
 * is no migration at all. Both are deterministic. */
        int expected_migrations = carriers > 1 ? NSTEPS - 1 : 0;
        if (npl_vthread_migration_count(g_vts[i]) != expected_migrations)
            fail("cross-carrier migration count");
    }

    if (g_order_count != NTHREADS * NSTEPS)
        fail("total step count");
    int seen[NTHREADS] = { 0, 0, 0 };
    for (int i = 0; i < g_order_count && i < NTHREADS * NSTEPS; i++) {
        int index = g_order[i];
        if (index < 0 || index >= NTHREADS)
            fail("invalid virtual thread index in step log");
        else
            seen[index] = 1;
    }
    for (int i = 0; i < NTHREADS; i++)
        if (!seen[i]) fail("a virtual thread never ran");
    /* Ordering is only deterministic with a single carrier: with M carriers
 * each queue progresses independently. */
    if (carriers == 1) {
        for (int i = 0; i < NTHREADS; i++)
            if (g_order[i] != i)
                fail("virtual threads did not round-robin on one carrier");
    }

    /* Phase 2: await a synchronous blocking thunk on a helper worker. The
 * collector thread is still running, so concurrent GC covers the helper
 * trampolines and the suspended tokens too. */
    g_order_count = 0;
    for (int i = 0; i < NTHREADS; i++) {
        g_progress[i] = 0;
        NplVal environment = npl_fixnum(i);
        NplVal procedure = npl_make_closure(async_thunk, environment, 1);
        npl_gc_root(&procedure);
        g_vts[i] = npl_vthread_make(procedure, npl_false(), npl_nil());
        npl_gc_unroot(&procedure);
        npl_vthread_start(g_vts[i]);
    }
    for (int i = 0; i < NTHREADS; i++) {
        NplVal result = npl_vthread_join(g_vts[i]);
        if (!npl_is_fixnum(result) || npl_fixnum_value(result) != 700 + i)
            fail("async work result");
        if (!npl_is_false(npl_vthread_end_exception(g_vts[i])))
            fail("async end-exception");
        if (npl_vthread_park_count(g_vts[i]) != 1)
            fail("async park count");
        if (npl_vthread_resume_count(g_vts[i]) != 1)
            fail("async one-shot resume count");
        int async_expected = carriers > 1 ? 1 : 0;
        if (npl_vthread_migration_count(g_vts[i]) != async_expected)
            fail("async migration count");
    }

    /* Phase 3: production scheduling on the same carriers. */
    npl_virtual_thread_set_force_migrate(0);
    if (make_io_pair(g_io_pair) != 0)
        fail("cannot create the I/O descriptor pair");
    for (int i = 0; i < NPHASE3; i++) {
        g_phase3_steps[i] = 0;
        npl_gc_root(&g_phase3[i]);
        NplVal environment = npl_fixnum(i);
        NplVal procedure = npl_make_closure(phase3_thunk, environment, 1);
        npl_gc_root(&procedure);
        g_phase3[i] = npl_vthread_make(procedure, npl_false(), npl_nil());
        npl_gc_unroot(&procedure);
        npl_vthread_start(g_phase3[i]);
    }
    /* Level-triggered: one write makes the read end readable for every
     * virtual thread that arms an I/O wait on it, whenever it arms. */
    signal_io_pair();
    for (int i = 0; i < NPHASE3; i++) {
        NplVal result = npl_vthread_join(g_phase3[i]);
        if (!npl_is_fixnum(result) || npl_fixnum_value(result) != i)
            fail("phase 3 end-result");
        if (!npl_is_false(npl_vthread_end_exception(g_phase3[i])))
            fail("phase 3 end-exception");
        if (g_phase3_steps[i] != PHASE3_STEPS)
            fail("phase 3 step count");
        if (npl_vthread_park_count(g_phase3[i]) != PHASE3_STEPS - 1)
            fail("phase 3 park count");
        if (npl_vthread_resume_count(g_phase3[i]) != PHASE3_STEPS - 1)
            fail("phase 3 one-shot resume count");
    }

    close_io_pair();

    __atomic_store_n(&g_gc_done, 1, __ATOMIC_RELEASE);
    /* pthread_join is an unwrapped C wait: keep GC excluded while blocked,
 * otherwise the collector's world stop waits for this thread forever. */
    npl_gc_exclude();
    (void)pthread_join(collector, NULL);
    npl_gc_include();
    if (__atomic_load_n(&g_gc_collections, __ATOMIC_RELAXED) == 0)
        fail("no concurrent collections ran");

    npl_virtual_thread_shutdown();
    if (failures) {
        fprintf(stderr, "virtual threads: %d failure(s)\n", failures);
        return 1;
    }
    printf("PASS: %d carrier(s), one-shot tokens, dynamic-state isolation "
           "across migration, GC-surviving suspended tokens, "
           "%d production-mode threads\n", carriers, NPHASE3);
    return 0;
}
