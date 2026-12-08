/*
 * thread_test.c — acceptance for the native TLS current context.
 *
 * Checks that the generated executable's TLS slot, the per-thread dynamic
 * chains, and the process-wide registry behave as the thread design requires,
 * and that a collection enumerates every registered thread's roots. It links
 * libnpl_runtime.a directly, so standalone-slots.c supplies the two data
 * slots that a generated program would otherwise define.
 */

#define _POSIX_C_SOURCE 200809L

#include "npl.h"
#include "thread.h"
#include <pthread.h>
#include <stdio.h>

static int failures = 0;
/* Incremented by workers with __sync_fetch_and_add and read by main with
 * __atomic_load_n; volatile would add no synchronisation. */
static int ready = 0;

#define CHECK(condition, message)                                             \
    do {                                                                      \
        if (!(condition)) {                                                   \
            fprintf(stderr, "FAIL: %s\n", (message));                         \
            failures++;                                                       \
        }                                                                     \
    } while (0)

typedef struct {
    uintptr_t stack_value;
    NplVal dynamic_value;      /* a fixnum, so it is not a heap pointer */
    int *release;
    int ok;
} Worker;

static void *worker(void *argument)
{
    Worker *worker = (Worker *)argument;
    NplThreadContext *context = npl_thread_attach();
    if (!context) {
        worker->ok = 0;
        return NULL;
    }
    npl_stack_limit = worker->stack_value;
    context->current_parameters = worker->dynamic_value;
    context->current_wind = worker->dynamic_value;

    /* Stay registered while the main thread collects. A runtime-managed
 * blocking wait publishes its roots and machine context first and stays
 * parked, so a world stop never waits on this spin . */
    npl_gc_block_begin();
    /* Only after the blocked-state publication is complete may the main
 * thread collect; otherwise the world stop would wait for a thread that
 * spins without a poll site. */
    __sync_fetch_and_add(&ready, 1);
    while (!__atomic_load_n(worker->release, __ATOMIC_ACQUIRE)) {
        /* spin: the snapshot published above stays valid while parked */
    }
    npl_gc_block_end();

    if (npl_stack_limit != worker->stack_value ||
        npl_current_context() != context ||
        context->current_parameters != worker->dynamic_value ||
        context->current_wind != worker->dynamic_value ||
        !context->attached)
        worker->ok = 0;
    else
        worker->ok = 1;

    npl_thread_detach();
    return NULL;
}

static void *small_stack_worker(void *argument)
{
    int *ok = (int *)argument;
    NplThreadContext *context = npl_thread_attach();
    if (!context) {
        *ok = 0;
        return NULL;
    }
    uintptr_t marker = 0;
    uintptr_t sp = (uintptr_t)(void *)&marker;
    int bounds_ok = (context->stack_low > 0 &&
                     sp >= context->stack_low &&
                     context->stack_floor >= context->stack_low &&
                     context->window_bytes > 0 &&
                     npl_stack_limit >= context->stack_floor);
#ifdef _WIN32
    bounds_ok = bounds_ok &&
                (context->stack_high > context->stack_low &&
                 sp <= context->stack_high &&
                 context->stack_floor < context->stack_high &&
                 npl_stack_limit < context->stack_high);
#endif
    *ok = bounds_ok ? 1 : 0;
    npl_thread_detach();
    return NULL;
}

static void check_small_stack_worker(void)
{
    pthread_attr_t attr;
    pthread_attr_init(&attr);
    (void)pthread_attr_setstacksize(&attr, (size_t)128 * 1024);
    int ok = 0;
    pthread_t t;
    if (pthread_create(&t, &attr, small_stack_worker, &ok) != 0) {
        fprintf(stderr, "FAIL: small-stack pthread_create\n");
        failures++;
        pthread_attr_destroy(&attr);
        return;
    }
    pthread_attr_destroy(&attr);
    npl_gc_block_begin();
    pthread_join(t, NULL);
    npl_gc_block_end();
    CHECK(ok == 1, "small-stack worker derives valid stack bounds and limit");
}

int main(void)
{
    npl_runtime_init();
    NplThreadContext *main_context = npl_current_context();
    uintptr_t main_limit = npl_stack_limit;

    CHECK(main_context != NULL, "primordial thread registered");
    CHECK(main_context->attached == 1, "primordial context attached");
    CHECK(npl_thread_count() == 1, "one registered thread at init");
    CHECK(main_limit != 0, "stack limit initialized");

    /* A rooted heap object must survive a collection that walks every
 * registered context's root stack. */
    NplVal pair = npl_cons(npl_fixnum(11), npl_fixnum(22));
    npl_gc_root(&pair);

    int release = 0;
    Worker a = { (uintptr_t)0x1111000, npl_fixnum(101), &release, 0 };
    Worker b = { (uintptr_t)0x2222000, npl_fixnum(202), &release, 0 };
    pthread_t ta, tb;
    if (pthread_create(&ta, NULL, worker, &a) != 0 ||
        pthread_create(&tb, NULL, worker, &b) != 0) {
        fprintf(stderr, "FAIL: pthread_create\n");
        return 1;
    }

    /* Wait until both workers are registered AND have published their
 * blocked snapshot, then collect on the main thread while they are live. */
    while (__atomic_load_n(&ready, __ATOMIC_ACQUIRE) < 2) {
        /* spin */
    }
    npl_gc_collect();
    CHECK(npl_car(pair) == npl_fixnum(11), "root survives collection");
    CHECK(npl_stack_limit == main_limit, "main TLS slot unchanged by workers");
    CHECK(main_context->current_parameters == npl_nil(),
          "main dynamic state unchanged by workers");
    __atomic_store_n(&release, 1, __ATOMIC_RELEASE);

    pthread_join(ta, NULL);
    pthread_join(tb, NULL);
    CHECK(a.ok && b.ok, "workers keep independent TLS and dynamic state");
    CHECK(npl_thread_count() == 1, "detached workers unregistered");
    CHECK(npl_current_context() == main_context, "main context unchanged");
    npl_gc_unroot(&pair);
    check_small_stack_worker();

    if (failures) {
        fprintf(stderr, "thread context: %d failure(s)\n", failures);
        return 1;
    }
    puts("PASS: TLS current context, per-thread stack limit, attach/detach, "
         "GC root enumeration");
    return 0;
}
