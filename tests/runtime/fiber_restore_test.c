#include "fiber.h"
#include "thread.h"
#include <stdlib.h>

#define CHECK(expr) do { if (!(expr)) { fprintf(stderr, "fiber restore: %s at %d\n", #expr, __LINE__); exit(1); } } while (0)

typedef union {
    NplGenericFunction generic;
    NplVal (*zero)(NplVal);
    NplVal (*one)(NplVal, NplVal);
} Direct;

static NplVal saved_k;
static uintptr_t original_top;
static int shot;

static NplVal closure(Direct entry, int arity)
{
    NplVal proc = npl_make_closure(NULL, npl_nil(), arity);
    ((NplClosure *)npl_header(proc))->direct = entry.generic;
    return proc;
}

static NplVal keep(NplVal self, NplVal k)
{
    saved_k = k;
    return npl_fixnum(0);
}

static NplVal capture(NplVal env, int64_t argc, NplVal *argv)
{
    /* Also exercise native stack-resident links and a registered stack root. */
    volatile uintptr_t scalar = original_top - 3;
    NplVal root = npl_cons(npl_fixnum(55), npl_nil());
    npl_gc_root(&root);
    NplTailBuffer first = { npl_ctx()->tail_buffers, &root, 1 };
    NplTailBuffer second = { &first, &root, 1 };
    npl_ctx()->tail_buffers = &second;
    NplHandleScope outer, inner;
    npl_handle_scope_enter(&outer);
    NplHandle *a = npl_handle_new(npl_cons(npl_fixnum(11), npl_nil()));
    npl_handle_scope_enter(&inner);
    NplHandle *b = npl_handle_new(npl_cons(npl_fixnum(22), npl_nil()));
    NplVal value = npl_fiber_call_cc(closure((Direct){.one = keep}, 2));
    CHECK(value == npl_fixnum(shot));
    CHECK(scalar == original_top - 3);
    CHECK((npl_ctx()->fiber_stack_top != original_top) == (shot != 0));
    CHECK(npl_ctx()->handle_scope == &inner);
    CHECK(npl_ctx()->tail_buffers == &second && second.previous == &first);
    CHECK(first.arguments == &root && second.arguments == &root);
    CHECK(npl_ctx()->roots[npl_ctx()->root_count - 1] == &root);
    CHECK(inner.previous == &outer);
    CHECK(npl_handle_count_internal() == inner.saved_handle_count + 1);
    npl_gc_collect();
    CHECK(npl_pair_ptr(npl_handle_get(a))->car == npl_fixnum(11));
    CHECK(npl_pair_ptr(npl_handle_get(b))->car == npl_fixnum(22));
    CHECK(npl_pair_ptr(argv[0])->car == npl_fixnum(33));
    npl_handle_set(b, npl_false());
    npl_handle_scope_leave(&inner);
    CHECK(npl_ctx()->handle_scope == &outer);
    npl_handle_scope_leave(&outer);
    CHECK(npl_pair_ptr(root)->car == npl_fixnum(55));
    npl_ctx()->tail_buffers = first.previous;
    npl_gc_unroot(&root);
    return value;
}

static NplVal initial(NplVal self)
{
    original_top = npl_ctx()->fiber_stack_top;
    NplVal arg = npl_cons(npl_fixnum(33), npl_nil());
    return npl_call_sync(capture, npl_nil(), 1, &arg);
}

static NplVal invoke(NplVal self)
{
    Direct entry = {.generic = ((NplClosure *)npl_header(saved_k))->direct};
    return entry.one(saved_k, npl_fixnum(shot));
}

static NplVal occupy(NplVal self)
{
    NPL_HANDLE_SCOPE(caller);
    NplHandle *h = npl_handle_new(npl_cons(npl_fixnum(44), npl_nil()));
    CHECK(npl_ctx()->fiber_stack_top == original_top);
    for (shot = 1; shot <= 2; shot++) {
        NplVal value = npl_fiber_run(closure((Direct){.zero = invoke}, 1));
        CHECK(value == npl_fixnum(shot));
        CHECK(npl_ctx()->handle_scope == &caller);
        CHECK(npl_handle_count_internal() == caller.saved_handle_count + 1);
        CHECK(npl_pair_ptr(npl_handle_get(h))->car == npl_fixnum(44));
    }
    return npl_true();
}

int main(void)
{
    npl_runtime_init();
    npl_gc_root(&saved_k);
    CHECK(npl_fiber_run(closure((Direct){.zero = initial}, 1)) == npl_fixnum(0));
    npl_gc_collect();
    CHECK(npl_fiber_run(closure((Direct){.zero = occupy}, 1)) == npl_true());
    CHECK(npl_ctx()->handle_scope == NULL && npl_handle_count_internal() == 0);
    npl_gc_unroot(&saved_k);
    puts("PASS: fiber_restore_test");
    return 0;
}
