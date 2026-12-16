/* Verify npl_call_sync normal error return:
 * - raising #f and boxed values through single and nested sync boundaries
 * - outer shared lock, GC root slot, and tail-buffer lifetimes across raise
 * - fiber capture & restore inside npl_call_sync with raise and normal return */

#include "fiber.h"
#include "npl.h"
#include "thread.h"
#include <stdio.h>
#include <stdlib.h>

#define CHECK(expr) do { \
    if (!(expr)) { \
        fprintf(stderr, "sync_callback_test: FAIL %s at %d\n", #expr, __LINE__); \
        exit(1); \
    } \
} while (0)

static NplVal g_caught;
static int g_caught_flag;
static NplVal g_outer_root;
static int g_outer_root_base;
static int g_outer_lock_base;
static NplTailBuffer *g_outer_tail_buf;

static NplVal outer_handler(NplVal env, int64_t argc, NplVal *argv)
{
    (void)env;
    CHECK(argc == 2);
    g_caught_flag = 1;
    g_caught = argv[0];
    /* Outer trampoline unwound its own inner locks/roots, while outer caller's
     * pre-trampoline locks and roots remain intact. */
    CHECK(npl_shared_depth() == g_outer_lock_base);
    CHECK(npl_gc_root_count_internal() == g_outer_root_base);
    CHECK(npl_ctx()->tail_buffers == g_outer_tail_buf);
    return npl_fixnum(999);
}

static NplVal inner_raise_with_resources(NplVal env, int64_t argc, NplVal *argv)
{
    (void)argc;
    (void)argv;
    /* Acquire an inner shared lock and inner GC root inside the sync callback.
     * npl_call_sync must release these inner resources while preserving the
     * outer caller's lock, root slot, and tail buffer. */
    NplVal inner_root = npl_cons(npl_fixnum(7), npl_nil());
    npl_gc_root(&inner_root);
    npl_shared_lock();
    CHECK(npl_shared_depth() == g_outer_lock_base + 1);
    CHECK(npl_gc_root_count_internal() == g_outer_root_base + 1);
    npl_raise(env, npl_nil(), 0);
    return npl_nil();
}

static NplVal outer_trampoline_entry(NplVal env, int64_t argc, NplVal *argv)
{
    (void)argc;
    (void)argv;
    /* Record the outer trampoline's own tail buffer and root/lock baselines. */
    g_outer_tail_buf = npl_ctx()->tail_buffers;
    g_outer_root_base = npl_gc_root_count_internal();
    g_outer_lock_base = npl_shared_depth();
    NplVal h = npl_handler_push(npl_make_closure(outer_handler, npl_nil(), 2));
    NplVal result = npl_call_sync(inner_raise_with_resources, env, 0, NULL);
    npl_handler_pop(h);
    return result;
}

static void test_outer_resource_lifetimes(void)
{
    /* Acquire an outer lock and outer GC root BEFORE entering the trampoline. */
    g_outer_root = npl_cons(npl_fixnum(123), npl_nil());
    npl_gc_root(&g_outer_root);
    npl_shared_lock();
    int pre_lock = npl_shared_depth();
    int pre_root = npl_gc_root_count_internal();
    CHECK(pre_lock == 1);

    /* Case 1: raise #f */
    g_caught_flag = 0;
    g_caught = npl_nil();
    NplVal res = npl_trampoline(outer_trampoline_entry, npl_false(), 0, NULL);
    CHECK(res == npl_fixnum(999));
    CHECK(g_caught_flag == 1);
    CHECK(g_caught == npl_false());
    CHECK(npl_shared_depth() == pre_lock);
    CHECK(npl_gc_root_count_internal() == pre_root);
    CHECK(npl_pair_ptr(g_outer_root)->car == npl_fixnum(123));

    /* Case 2: raise a fresh young pair */
    g_caught_flag = 0;
    g_caught = npl_nil();
    NplVal err_pair = npl_cons(npl_fixnum(42), npl_fixnum(84));
    res = npl_trampoline(outer_trampoline_entry, err_pair, 0, NULL);
    CHECK(res == npl_fixnum(999));
    CHECK(g_caught_flag == 1);
    CHECK(npl_is_pair(g_caught));
    CHECK(npl_pair_ptr(g_caught)->car == npl_fixnum(42));
    CHECK(npl_pair_ptr(g_caught)->cdr == npl_fixnum(84));
    CHECK(npl_shared_depth() == pre_lock);
    CHECK(npl_gc_root_count_internal() == pre_root);

    npl_shared_unlock();
    npl_gc_unroot(&g_outer_root);
    CHECK(npl_shared_depth() == 0);
}

/* ---- Fiber capture & restore with raise inside npl_call_sync ---- */

typedef union {
    NplGenericFunction generic;
    NplVal (*zero)(NplVal);
    NplVal (*one)(NplVal, NplVal);
} Direct;

static NplVal g_saved_k;
static int g_shot;

static NplVal make_direct(Direct entry, int arity)
{
    NplVal proc = npl_make_closure(NULL, npl_nil(), arity);
    ((NplClosure *)npl_header(proc))->direct = entry.generic;
    return proc;
}

static NplVal keep_k(NplVal self, NplVal k)
{
    (void)self;
    g_saved_k = k;
    return npl_fixnum(0);
}

static NplVal fiber_sync_body(NplVal env, int64_t argc, NplVal *argv)
{
    (void)env;
    (void)argc;
    NplVal val = npl_fiber_call_cc(make_direct((Direct){.one = keep_k}, 2));
    if (val == npl_fixnum(1)) {
        /* On shot 1, raise #f inside the restored npl_call_sync! */
        npl_raise(npl_false(), npl_nil(), 0);
        return npl_nil();
    }
    /* On shot 0 and shot 2, return normally via sync_return continuation. */
    npl_tail_request_closure(argv[0], 1, &val);
    return npl_nil();
}

static NplVal fiber_catch_handler(NplVal env, int64_t argc, NplVal *argv)
{
    (void)env;
    CHECK(argc == 2);
    CHECK(argv[0] == npl_false());
    return npl_fixnum(777);
}

static NplVal fiber_outer_trampoline(NplVal env, int64_t argc, NplVal *argv)
{
    (void)env;
    (void)argc;
    (void)argv;
    NplVal h = npl_handler_push(
        npl_make_closure(fiber_catch_handler, npl_nil(), 2));
    NplVal r = npl_call_sync(fiber_sync_body, npl_nil(), 0, NULL);
    npl_handler_pop(h);
    return r;
}

static NplVal fiber_initial(NplVal self)
{
    (void)self;
    return npl_trampoline(fiber_outer_trampoline, npl_nil(), 0, NULL);
}

static NplVal fiber_resume(NplVal self)
{
    (void)self;
    Direct entry = {.generic = ((NplClosure *)npl_header(g_saved_k))->direct};
    return entry.one(g_saved_k, npl_fixnum(g_shot));
}

static void test_fiber_restore_with_sync_raise(void)
{
#ifndef _WIN32
    npl_gc_root(&g_saved_k);
    /* Initial run captures continuation inside npl_call_sync and returns 0. */
    CHECK(npl_fiber_run(make_direct((Direct){.zero = fiber_initial}, 1)) ==
          npl_fixnum(0));
    npl_gc_collect();
    /* Shot 1: restored fiber raises #f inside npl_call_sync, caught by outer
     * handler returning 777. */
    g_shot = 1;
    CHECK(npl_fiber_run(make_direct((Direct){.zero = fiber_resume}, 1)) ==
          npl_fixnum(777));
    npl_gc_collect();
    /* Shot 2: restored fiber returns 2 normally. */
    g_shot = 2;
    CHECK(npl_fiber_run(make_direct((Direct){.zero = fiber_resume}, 1)) ==
          npl_fixnum(2));
    npl_gc_unroot(&g_saved_k);
#endif
}

int main(void)
{
    npl_runtime_init();
    npl_gc_root(&g_caught);
    test_outer_resource_lifetimes();
    test_fiber_restore_with_sync_raise();
    npl_gc_unroot(&g_caught);
    puts("PASS: sync_callback_test");
    return 0;
}
