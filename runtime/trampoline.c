/* Proper tail calls (trampoline), CPS application, and escape-only
 * continuations. Split from control.c, which owns dynamic state.
 *
 * the tail/escape/sync contexts point at C stack frames, so they are
 * per-thread fields of NplThreadContext (thread.h). Their frame types moved
 * there too; the collector walks every registered context's chain. */

#include "npl.h"
#include "thread.h"
#include <setjmp.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define CTX npl_ctx()

/* ---- Proper tail-call trampoline ---- */

/* Raise a primitive's error object from inside a C primitive: discard the
 * primitive's C frames up to the innermost trampoline, which then calls the
 * current handler with a continuation that re-raises (the raise is
 * non-continuable). Returns 0 when there is no handler or trampoline. */
int npl_raise_from_primitive(NplVal object)
{
    NplTailContext *context = CTX->tail_context;
    if (!context || npl_is_nil(npl_current_handler())) return 0;
    npl_gc_restore_root_count_internal(context->root_count);
    npl_handle_restore_internal(context->handle_count, context->handle_scope);
    (void)npl_gc_swap_stack_bottom(context->stack_bottom);
    CTX->escape_depth = context->escape_depth;
    CTX->tail_context = context;
    npl_raise(object, npl_nil(), 0);
    longjmp(context->unwind, 1);
}

static void mark_context_tails(NplThreadContext *owner, void *data)
{
    (void)data;
    if (!owner->attached) return;
    npl_gc_mark_candidate_internal(owner->fiber_resume_val);
    npl_gc_mark_candidate_internal(owner->fiber_restored_cap);
    for (NplTailContext *context = owner->tail_context; context;
         context = context->previous) {
        npl_gc_mark_candidate_internal(context->fiber_arguments);
        npl_gc_mark_candidate_internal(context->environment);
        npl_gc_mark_candidate_internal(context->saved_segment);
    }
    for (NplTailBuffer *buffer = owner->tail_buffers; buffer;
         buffer = buffer->previous)
        for (int64_t i = 0; i < buffer->argc; i++)
            npl_gc_mark_candidate_internal(buffer->arguments[i]);
    for (NplSyncFrame *frame = owner->sync_frame; frame;
         frame = frame->previous) {
        if (frame->did_raise)
            npl_gc_mark_candidate_internal(frame->raised);
    }
}

void npl_control_mark_roots(void)
{
    /* Every thread's active trampoline frames are roots; a collection on one
 * thread must keep another thread's in-flight arguments alive. */
    npl_default_prompt_mark_roots();
    npl_thread_foreach(mark_context_tails, NULL);
}

/* A copied fiber frame can retain argv even after its trampoline returns.
 * Each dispatch owns a managed vector so later shots can reuse those exact
 * addresses and values. Ordinary trampolines reuse their malloc buffer. */
static void set_fiber_arguments(NplTailContext *context, int64_t argc, NplVal *argv)
{
    /* Native callers may pass malloc-backed argv. Protect its contents over
     * the vector allocation, including exact roots updated by a minor GC. */
    int roots = npl_gc_root_count_internal();
    for (int64_t i = 0; i < argc; i++) npl_gc_root(&argv[i]);
    context->fiber_arguments = argc ? npl_make_vector(argc, argv) : npl_nil();
    context->arguments = argc
        ? ((NplVector *)npl_header(context->fiber_arguments))->data : NULL;
    npl_gc_restore_root_count_internal(roots);
}

void npl_tail_request(NplGenericFunction function, NplVal environment,
                      int64_t argc, NplVal *argv)
{
    if (!CTX->tail_context) {
        fprintf(stderr, "npl_tail_request: no active trampoline\n");
        exit(1);
    }
    if (argc < 0 || (uint64_t)argc > UINT32_MAX) {
        fprintf(stderr, "npl_tail_request: unsupported arity %lld\n",
                (long long)argc);
        exit(1);
    }

    NplTailContext *context = CTX->tail_context;
    if (context->fiber_arguments) {
        npl_gc_root(&environment);
        set_fiber_arguments(context, argc, argv);
        npl_gc_unroot(&environment);
    } else {
        if ((uint64_t)argc > context->argument_capacity) {
            size_t capacity = context->argument_capacity;
            if (capacity == 0) capacity = 8;
            while (capacity < (uint64_t)argc) {
                if (capacity > SIZE_MAX / 2) npl_runtime_oom_internal();
                capacity *= 2;
            }
            NplVal *arguments = (NplVal *)realloc(
                context->arguments, capacity * sizeof(NplVal));
            if (!arguments) npl_runtime_oom_internal();
            context->arguments = arguments;
            context->argument_capacity = capacity;
            CTX->tail_buffers->arguments = arguments;
        }
        for (int64_t i = 0; i < argc; i++)
            context->arguments[i] = argv[i];
        CTX->tail_buffers->argc = argc;
    }
    CTX->tail_context->function = function;
    CTX->tail_context->environment = environment;
    CTX->tail_context->argc = argc;
    CTX->tail_context->pending = 1;
}

/* apply in CPS: argv = procedure, fixed arguments..., list, continuation.
 * Spread the list and tail-call the procedure with the continuation last. */
static void raise_in_tail(NplVal err)
{
    if (CTX->tail_context) {
        npl_raise(err, npl_nil(), 0);
        return;
    }
    npl_report_error_object(err);
    exit(1);
}

void npl_apply_tail(int64_t argc, NplVal *argv)
{
    if (argc < 3) {
        raise_in_tail(npl_make_error_object_internal(
            "error", "apply", "wrong number of arguments",
            npl_fixnum(argc - 1)));
        return;
    }
    NplVal procedure = argv[0];
    NplVal list = argv[argc - 2];
    NplVal continuation = argv[argc - 1];
    int64_t fixed = argc - 3;
    int64_t spread = 0;
    for (NplVal rest = list; !npl_is_nil(rest); rest = npl_pair_ptr(rest)->cdr) {
        if (!npl_is_pair(rest)) {
            raise_in_tail(npl_make_error_object_internal(
                "error", "apply", "expected a proper list", list));
            return;
        }
        if ((spread & 1023) == 1023) npl_safepoint_poll();
        if (spread >= (int64_t)UINT32_MAX - fixed - 1) {
            raise_in_tail(npl_make_error_object_internal(
                "error", "apply", "argument list too long", list));
            return;
        }
        spread++;
    }
    int64_t count = fixed + spread + 1;
    NplVal *arguments = (NplVal *)malloc((size_t)count * sizeof(NplVal));
    if (!arguments) npl_runtime_oom_internal();
    for (int64_t i = 0; i < fixed; i++) arguments[i] = argv[i + 1];
    int64_t index = fixed;
    for (NplVal rest = list; !npl_is_nil(rest); rest = npl_cdr(rest))
        arguments[index++] = npl_car(rest);
    arguments[count - 1] = continuation;
    /* npl_tail_request copies the arguments, so they may be freed here. */
    npl_tail_request_closure(procedure, count, arguments);
    free(arguments);
}

extern const char *npl_debug_lookup_name(uintptr_t fn_addr);
extern const char *npl_debug_lookup_pc_name(uintptr_t pc);

/* argc counts the trailing continuation of the CPS closure convention. */
void npl_wrong_argument_count(int64_t argc)
{
    uintptr_t ret_pc = (uintptr_t)__builtin_return_address(0);
    const char *name = ret_pc ? npl_debug_lookup_pc_name(ret_pc - 1u) : NULL;
    if (!name) name = "procedure";
    int64_t got = argc > 0 ? argc - 1 : 0;
    char msg[96];
    snprintf(msg, sizeof(msg), "wrong number of arguments (got %lld)",
             (long long)got);
    raise_in_tail(npl_make_error_object_internal(
        "error", name, msg, npl_fixnum(got)));
}

static int closure_accepts_arity(const NplClosure *closure, int64_t argc)
{
    if (argc < 0) return 0;
    if (closure->arity >= 0) return argc == closure->arity;
    return argc >= -closure->arity - 1;
}

/* argc counts the trailing continuation; the irritant is the user-visible
 * argument count. */
static NplVal make_closure_arity_error(const char *who,
                                       const NplClosure *closure,
                                       int64_t argc)
{
    (void)who;
    int64_t got = argc > 0 ? argc - 1 : 0;
    const char *name = NULL;
    if (closure && closure->function) {
        uintptr_t addr = 0;
        memcpy(&addr, &closure->function, sizeof(addr));
        name = npl_debug_lookup_name(addr);
    }
    if (!name) name = "procedure";
    char msg[128];
    if (closure && closure->arity >= 0) {
        int64_t expected = closure->arity > 0 ? closure->arity - 1 : 0;
        snprintf(msg, sizeof(msg),
                 "wrong number of arguments (expected %lld, got %lld)",
                 (long long)expected, (long long)got);
    } else if (closure) {
        int64_t min_expected = -closure->arity - 2;
        if (min_expected < 0) min_expected = 0;
        snprintf(msg, sizeof(msg),
                 "wrong number of arguments (expected at least %lld, got %lld)",
                 (long long)min_expected, (long long)got);
    } else {
        snprintf(msg, sizeof(msg), "wrong number of arguments");
    }
    return npl_make_error_object_internal("error", name, msg, npl_fixnum(got));
}

static int segment_frame_same(NplVal left, NplVal right)
{
    if (!npl_is_boxed(left) || !npl_is_boxed(right)) return 0;
    if (npl_header(left)->tag != BOX_CONTINUATION_SEGMENT ||
        npl_header(right)->tag != BOX_CONTINUATION_SEGMENT)
        return 0;
    NplContinuationSegment *a = (NplContinuationSegment *)npl_header(left);
    NplContinuationSegment *b = (NplContinuationSegment *)npl_header(right);
    return a->id == b->id && a->parent == b->parent;
}

/* A mark-scope update replaces CTX->current_segment with a copy that keeps
 * the frame id. Compiled continuations still carry the original segment, so
 * a tail call in an evaluated body must keep the marked copy rather than
 * adopt the unmarked object and lose the frame's marks. */
static NplVal adopt_current_frame(NplVal incoming)
{
    if (segment_frame_same(incoming, CTX->current_segment)) {
        NplVal closure = ((NplContinuationSegment *)npl_header(incoming))->closure;
        if (closure == ((NplContinuationSegment *)
                            npl_header(CTX->current_segment))->closure)
            return CTX->current_segment;
        /* Cleanup relays share the semantic frame, but their return closure
 * must still run. Adopt marks without discarding that continuation. */
        return npl_segment_relay(closure, CTX->current_segment);
    }
    /* Evaluator-generated calls can pass a continuation segment that was
 * created before the current mark scope (it is an ancestor of the
 * current frame). Entering the callee inside the same dynamic extent
 * must not discard the marked copy of the nearer frame. */
    if (npl_is_boxed(incoming) && npl_is_boxed(CTX->current_segment) &&
        npl_header(incoming)->tag == BOX_CONTINUATION_SEGMENT &&
        npl_header(CTX->current_segment)->tag == BOX_CONTINUATION_SEGMENT) {
        /* Only a shallower segment can be a strict ancestor. In particular,
 * two relays at the same depth need no parent-chain walk. */
        uint64_t depth = ((NplContinuationSegment *)npl_header(incoming))->depth;
        NplVal frame = CTX->current_segment;
        while (((NplContinuationSegment *)npl_header(frame))->depth > depth) {
            frame = ((NplContinuationSegment *)npl_header(frame))->parent;
        }
        if (frame == incoming) return CTX->current_segment;
    }
    return incoming;
}

void npl_tail_request_closure(NplVal value, int64_t argc, NplVal *argv)
{
    while (npl_is_boxed(value) &&
           npl_header(value)->tag == BOX_CONTINUATION)
        value = ((NplContinuation *)npl_header(value))->procedure;
    if (npl_is_boxed(value) &&
        npl_header(value)->tag == BOX_CONTINUATION_SEGMENT) {
        NplContinuationSegment *segment =
            (NplContinuationSegment *)npl_header(value);
        CTX->current_segment = segment->parent;
        value = segment->closure;
    } else if (argc > 0 && npl_is_boxed(argv[argc - 1]) &&
               npl_header(argv[argc - 1])->tag ==
                   BOX_CONTINUATION_SEGMENT) {
        /* A procedure call's trailing continuation establishes the frame
 * that a capture inside the callee belongs to. */
        CTX->current_segment = adopt_current_frame(argv[argc - 1]);
    }
    if (npl_is_boxed(value) && npl_header(value)->tag == BOX_PROMISE) {
        if (argc != 1) {
            fprintf(stderr, "force: expected zero arguments\n");
            exit(1);
        }
        npl_force(value, argv[0]);
        return;
    }
    if (npl_is_boxed(value) && npl_header(value)->tag == BOX_PARAMETER) {
        npl_parameter_dispatch(value, argc, argv);
        return;
    }
    if (!npl_is_boxed(value) || npl_header(value)->tag != BOX_CLOSURE) {
        raise_in_tail(npl_make_error_object_internal(
            "error", "application", "not a procedure", value));
        return;
    }
    NplClosure *closure = (NplClosure *)npl_header(value);
    if (!closure_accepts_arity(closure, argc)) {
        raise_in_tail(make_closure_arity_error("npl_tail_request_closure",
                                               closure, argc));
        return;
    }
    npl_tail_request(closure->function, closure->environment, argc, argv);
}

static NplVal run_trampoline(NplGenericFunction function, NplVal environment,
                             int64_t argc, NplVal *argv, int owns_argv)
{
    /* The stack scan must reach every compiled frame, including the caller
 * of a nested trampoline (npl_call_sync), whose temporaries may be live
 * only in its C frame. So a trampoline only extends the scanned range
 * toward older frames (the stack grows down): it moves the bottom when
 * none is set or when it runs below the current one, as a host program
 * may first enter NPL from a frame older than npl_runtime_init's. */
    uintptr_t stack_boundary = 0;
    uintptr_t here = (uintptr_t)(void *)&stack_boundary;
    uintptr_t saved_stack_bottom = npl_gc_stack_bottom_internal();
    uintptr_t stack_bottom =
        saved_stack_bottom > here ? saved_stack_bottom : here;
    (void)npl_gc_swap_stack_bottom(stack_bottom);
    NplTailContext context;
    context.previous = CTX->tail_context;
    context.function = function;
    context.environment = environment;
    context.argc = argc;
    context.arguments = NULL;
    context.argument_capacity = 0;
    if (argc < 0 || (uint64_t)argc > UINT32_MAX) {
        fprintf(stderr, "npl_trampoline: unsupported arity %lld\n",
                (long long)argc);
        exit(1);
    }
    context.fiber_arguments = 0;
    if (CTX->current_fiber) {
        npl_gc_root(&context.environment);
        set_fiber_arguments(&context, argc, argv);
        npl_gc_unroot(&context.environment);
        environment = context.environment;
        if (owns_argv) free(argv);
    } else {
        if (owns_argv) {
            context.arguments = argv;
            context.argument_capacity = (size_t)argc;
        } else if (argc > 0) {
            context.arguments = (NplVal *)malloc((size_t)argc * sizeof(NplVal));
            if (!context.arguments) npl_runtime_oom_internal();
            context.argument_capacity = (size_t)argc;
            for (int64_t i = 0; i < argc; i++) context.arguments[i] = argv[i];
        }
        NplTailBuffer *buffer = (NplTailBuffer *)malloc(sizeof(*buffer));
        if (!buffer) npl_runtime_oom_internal();
        buffer->previous = CTX->tail_buffers;
        buffer->arguments = context.arguments;
        buffer->argc = argc;
        CTX->tail_buffers = buffer;
    }
    CTX->tail_context = &context;
    context.root_count = npl_gc_root_count_internal();
    context.handle_count = npl_handle_count_internal();
    context.handle_scope = CTX->handle_scope;
    context.stack_bottom = stack_bottom;
    context.escape_depth = CTX->escape_depth;
    context.stack_limit = NPL_STACK_LIMIT_GET();
    context.saved_segment = CTX->current_segment;

    int saved_shared = npl_shared_depth();
    int saved_cleanup = npl_cleanup_depth();
    NplVal result = npl_nil();
    argv = context.arguments;
    if (setjmp(context.unwind) != 0) {
        /* A primitive error unwound to here: its handler call is pending.
 * Release only locks, cleanup buffers, and GC roots acquired inside
 * this trampoline so outer C callers keep their own frames intact. */
        npl_cleanup_release_to(saved_cleanup);
        npl_shared_release_to(saved_shared);
        npl_gc_restore_root_count_internal(context.root_count);
        npl_handle_restore_internal(context.handle_count, context.handle_scope);
        NPL_STACK_LIMIT_SET(context.stack_limit);
        CTX->current_segment = context.saved_segment;
        function = context.function;
        environment = context.environment;
        argc = context.argc;
        argv = context.arguments;
    }
    for (;;) {
        /* Safepoint at every CPS dispatch step: a collection may be waiting,
 * and cancellation is observed at the same poll. */
        npl_safepoint_poll();
        context.pending = 0;
        result = function(environment, argc, argv);
        if (!context.pending) break;
        function = context.function;
        environment = context.environment;
        argc = context.argc;
        argv = context.arguments;
    }

    (void)npl_gc_swap_stack_bottom(saved_stack_bottom);
    if (!context.fiber_arguments) {
        NplTailBuffer *active_buffer = CTX->tail_buffers;
        if (!active_buffer || active_buffer->arguments != context.arguments) {
            fprintf(stderr, "npl_trampoline: tail buffer stack corrupted\n");
            exit(1);
        }
        CTX->tail_buffers = active_buffer->previous;
        free(active_buffer->arguments);
        free(active_buffer);
    }
    CTX->tail_context = context.previous;
    CTX->current_segment = context.saved_segment;
    return result;
}

NplVal npl_trampoline(NplGenericFunction function, NplVal environment,
                      int64_t argc, NplVal *argv)
{
    return run_trampoline(function, environment, argc, argv, 0);
}

/* A cancellation / uncaught-exception longjmp to thread_entry skips the
 * trampoline epilogues. Heap-owned records remain valid after that unwind. */
void npl_trampoline_release_abandoned(void)
{
    NplTailBuffer *buffer = CTX->tail_buffers;
    while (buffer) {
        NplTailBuffer *previous = buffer->previous;
        free(buffer->arguments);
        free(buffer);
        buffer = previous;
    }
    CTX->tail_buffers = NULL;
    CTX->tail_context = NULL;
}

NplVal npl_apply(NplVal value, int64_t argc, NplVal *argv)
{
    while (npl_is_boxed(value) &&
           npl_header(value)->tag == BOX_CONTINUATION)
        value = ((NplContinuation *)npl_header(value))->procedure;
    if (npl_is_boxed(value) &&
        npl_header(value)->tag == BOX_CONTINUATION_SEGMENT) {
        NplContinuationSegment *segment =
            (NplContinuationSegment *)npl_header(value);
        CTX->current_segment = segment->parent;
        value = segment->closure;
    } else if (argc > 0 && npl_is_boxed(argv[argc - 1]) &&
               npl_header(argv[argc - 1])->tag ==
                   BOX_CONTINUATION_SEGMENT) {
        CTX->current_segment = adopt_current_frame(argv[argc - 1]);
    }
    if (npl_is_boxed(value) && npl_header(value)->tag == BOX_PARAMETER) {
        npl_parameter_dispatch(value, argc, argv);
        return npl_nil();
    }
    if (!npl_is_boxed(value) || npl_header(value)->tag != BOX_CLOSURE) {
        NplVal err = npl_make_error_object_internal(
            "error", "application", "not a procedure", value);
        npl_raise_record(err);
    }
    NplClosure *closure = (NplClosure *)npl_header(value);
    if (!closure_accepts_arity(closure, argc)) {
        npl_raise_record(make_closure_arity_error("npl_apply", closure, argc));
    }
    return npl_trampoline(closure->function, closure->environment, argc, argv);
}

int npl_apply_status(NplVal value, int64_t argc, NplVal *argv, NplVal *out)
{
    while (npl_is_boxed(value) &&
           npl_header(value)->tag == BOX_CONTINUATION)
        value = ((NplContinuation *)npl_header(value))->procedure;
    if (npl_is_boxed(value) && npl_header(value)->tag == BOX_PARAMETER) {
        npl_parameter_dispatch(value, argc, argv);
        *out = npl_nil();
        return 0;
    }
    if (!npl_is_boxed(value) || npl_header(value)->tag != BOX_CLOSURE) {
        *out = npl_make_error_object_internal(
            "error", "application", "not a procedure", value);
        return 1;
    }
    NplClosure *closure = (NplClosure *)npl_header(value);
    if (!closure_accepts_arity(closure, argc)) {
        *out = make_closure_arity_error("npl_apply", closure, argc);
        return 1;
    }
    *out = npl_trampoline(closure->function, closure->environment, argc, argv);
    return 0;
}

/* Entry bridge for npl_call_sync so non-closure procedures (parameters,
 * continuations, continuation segments) reuse npl_tail_request_closure's full
 * CPS dispatch while still returning synchronously through sync_return. */
static NplVal sync_apply_entry(NplVal procedure, int64_t argc, NplVal *argv)
{
    npl_tail_request_closure(procedure, argc, argv);
    return npl_nil();
}

typedef struct {
    NplVal value;
    int status;
} NplSyncResult;

static NplSyncResult call_sync_core(NplGenericFunction function,
                                    NplVal environment,
                                    int64_t argc, NplVal *argv);

static NplSyncResult apply_sync_core(NplVal value, int64_t argc, NplVal *argv)
{
    if (npl_is_boxed(value) && npl_header(value)->tag == BOX_CLOSURE) {
        NplClosure *closure = (NplClosure *)npl_header(value);
        if (!closure_accepts_arity(closure, argc + 1)) {
            NplSyncResult err = {
                make_closure_arity_error("npl_apply_sync", closure, argc + 1), 1
            };
            return err;
        }
        return call_sync_core(closure->function, closure->environment,
                              argc, argv);
    }
    if (npl_is_false(npl_procedure_p(value)) &&
        (!npl_is_boxed(value) ||
         npl_header(value)->tag != BOX_CONTINUATION_SEGMENT)) {
        NplSyncResult err = {
            npl_make_error_object_internal("error", "application",
                                           "not a procedure", value),
            1
        };
        return err;
    }
    return call_sync_core(sync_apply_entry, value, argc, argv);
}

int npl_apply_sync_status(NplVal value, int64_t argc, NplVal *argv, NplVal *out)
{
    NplSyncResult r = apply_sync_core(value, argc, argv);
    *out = r.value;
    return r.status;
}

/* (procedure argument ...) from C, returning its value: hash table
 * equality and hash procedures (hashtable.c). */
NplVal npl_apply_sync(NplVal value, int64_t argc, NplVal *argv)
{
    NplSyncResult r = apply_sync_core(value, argc, argv);
    if (r.status != 0)
        npl_raise_record(r.value);
    return r.value;
}

/* ---- Escape-only continuations ----
 * NplEscapeFrame and NPL_MAX_ESCAPE_DEPTH are in thread.h. */

static NplVal escape_continuation(NplVal environment, int64_t argc,
                                  NplVal *argv)
{
    if (argc != 1 || !npl_is_fixnum(environment)) {
        fprintf(stderr, "continuation: expected one argument\n");
        exit(1);
    }
    uint64_t id = (uint64_t)npl_fixnum_value(environment);
    for (int i = CTX->escape_depth - 1; i >= 0; i--) {
        NplEscapeFrame *frame = &CTX->escape_frames[i];
        if (frame->id == id) {
            frame->value = argv[0];
            CTX->tail_context = frame->saved_tail_context;
            CTX->escape_depth = i + 1;
            longjmp(frame->jump, 1);
        }
    }
    fprintf(stderr, "continuation: invoked outside its dynamic extent\n");
    exit(1);
}

static void tail_buffers_release_to(NplTailBuffer *checkpoint);

/* Retained for the runtime ABI. The self-hosted compiler lowers call/cc
 * through control conversion, so no emitted program calls this entry point;
 * keep it for C extensions that link the runtime directly. */
NplVal npl_call_cc(NplVal procedure)
{
    npl_bump_cont_capture_epoch();
    if (CTX->escape_depth >= NPL_MAX_ESCAPE_DEPTH) {
        fprintf(stderr, "call/cc: escape nesting limit exceeded\n");
        exit(1);
    }

    int index = CTX->escape_depth++;
    NplEscapeFrame *frame = &CTX->escape_frames[index];
    frame->id = CTX->next_escape_id++;
    frame->saved_tail_context = CTX->tail_context;
    frame->saved_tail_buffers = CTX->tail_buffers;
    frame->saved_stack_limit = NPL_STACK_LIMIT_GET();
    int saved_shared = npl_shared_depth();
    int saved_cleanup = npl_cleanup_depth();
    size_t saved_roots = npl_gc_root_count_internal();
    int saved_handles = npl_handle_count_internal();
    NplHandleScope *saved_handle_scope = CTX->handle_scope;
    NplSyncFrame *saved_sync_frame = CTX->sync_frame;

    NplVal result;
    if (setjmp(frame->jump) == 0) {
        NplVal continuation = npl_make_closure(
            escape_continuation, npl_fixnum((int64_t)frame->id), 1);
        NplVal argv[1] = { continuation };
        result = npl_apply(procedure, 1, argv);
    } else {
        CTX->sync_frame = saved_sync_frame;
        tail_buffers_release_to(frame->saved_tail_buffers);
        npl_cleanup_release_to(saved_cleanup);
        npl_shared_release_to(saved_shared);
        npl_gc_restore_root_count_internal(saved_roots);
        npl_handle_restore_internal(saved_handles, saved_handle_scope);
        result = frame->value;
        NPL_STACK_LIMIT_SET(frame->saved_stack_limit);
    }

    CTX->escape_depth = index;
    return result;
}

/* ---- Synchronous calls of library procedures ----
 *
 * npl_call_sync applies a registered function in value position: it supplies
 * the continuation itself and runs a nested trampoline. Compiled code uses it
 * only for library procedures that neither capture continuations nor call
 * user code (the public numeric aliases, compiler backend/numeric.scm).
 *
 * A raise inside the callee must not run the caller's handler on the nested
 * trampoline: a handler that escapes (guard) would resume the caller's code
 * on the wrong C frame. A sentinel handler therefore takes the raised object
 * out of the nested trampoline, and the call re-raises it non-continuably in
 * the caller's trampoline, as a primitive error is (npl_raise_from_primitive).
 * The library raises its argument errors with raise, so the observable
 * handler call is unchanged. As with escape continuations, the nested
 * trampoline's argument buffer is not freed on that path. */

/* NplSyncFrame is in thread.h; CTX->sync_frame / CTX->next_sync_id are now fields
 * of the current thread's context (see CTX below). */

static NplVal sync_return(NplVal environment, int64_t argc, NplVal *argv)
{
    (void)environment;
    if (argc != 1) {
        fprintf(stderr, "npl_call_sync: expected one result\n");
        exit(1);
    }
    return argv[0];
}

/* Handler procedure (value, continuation): record the raised object and let
 * the nested trampoline exit normally instead of longjmping across it. */
static NplVal sync_raise_forward(NplVal environment, int64_t argc,
                                 NplVal *argv)
{
    NplSyncFrame *frame = CTX->sync_frame;
    if (argc != 2 || !frame || !npl_is_fixnum(environment) ||
        (uint64_t)npl_fixnum_value(environment) != frame->id) {
        fprintf(stderr, "npl_call_sync: invalid raise forward\n");
        exit(1);
    }
    frame->did_raise = 1;
    frame->raised = argv[0];
    return npl_nil();
}

/* A nonlocal synchronous recovery can unwind nested trampoline frames while
 * leaving their heap-owned argument-buffer records linked from the thread
 * context. Release only records newer than the checkpoint saved at entry. */
static void tail_buffers_release_to(NplTailBuffer *checkpoint)
{
    while (CTX->tail_buffers != checkpoint) {
        NplTailBuffer *buffer = CTX->tail_buffers;
        if (!buffer) {
            fprintf(stderr, "npl_call_sync: tail buffer checkpoint lost\n");
            exit(1);
        }
        CTX->tail_buffers = buffer->previous;
        free(buffer->arguments);
        free(buffer);
    }
}

static NplSyncResult call_sync_core(NplGenericFunction function,
                                    NplVal environment,
                                    int64_t argc, NplVal *argv)
{
    if (argc < 0 || (uint64_t)argc >= UINT32_MAX) {
        fprintf(stderr, "npl_call_sync: unsupported arity %lld\n",
                (long long)argc);
        exit(1);
    }
    NplSyncFrame frame;
    frame.previous = CTX->sync_frame;
    frame.id = CTX->next_sync_id++;
    frame.did_raise = 0;
    frame.raised = npl_nil();
    frame.saved_root_count = npl_gc_root_count_internal();
    frame.saved_handle_count = npl_handle_count_internal();
    frame.saved_handle_scope = CTX->handle_scope;

    /* Allocate before the copy: the malloc'd buffer is not a GC root, but
     * these locals are on the scanned C stack. */
    NplVal continuation = npl_make_closure(sync_return, npl_nil(), 1);
    NplVal sentinel = npl_make_closure(
        sync_raise_forward, npl_fixnum((int64_t)frame.id), 2);
    NplVal handler = npl_handler_push(sentinel);
    NplVal *arguments =
        (NplVal *)malloc((size_t)(argc + 1) * sizeof(NplVal));
    if (!arguments) npl_runtime_oom_internal();
    for (int64_t i = 0; i < argc; i++) arguments[i] = argv[i];
    arguments[argc] = continuation;
    CTX->sync_frame = &frame;

    int saved_shared = npl_shared_depth();
    int saved_cleanup = npl_cleanup_depth();
    NplVal result = run_trampoline(function, environment, argc + 1,
                                   arguments, 1);
    CTX->sync_frame = frame.previous;
    if (!frame.did_raise) {
        npl_handler_pop(handler);
        NplSyncResult ok = {result, 0};
        return ok;
    }

    /* npl_raise already made the sentinel's parent the current handler, and
     * run_trampoline already unwound its own tail context and tail buffer. */
    npl_cleanup_release_to(saved_cleanup);
    npl_shared_release_to(saved_shared);
    npl_gc_restore_root_count_internal(frame.saved_root_count);
    npl_handle_restore_internal(frame.saved_handle_count, frame.saved_handle_scope);
    NplSyncResult err = {frame.raised, 1};
    return err;
}

int npl_call_sync_status(NplGenericFunction function, NplVal environment,
                         int64_t argc, NplVal *argv, NplVal *out)
{
    NplSyncResult r = call_sync_core(function, environment, argc, argv);
    *out = r.value;
    return r.status;
}

NplVal npl_call_sync(NplGenericFunction function, NplVal environment,
                     int64_t argc, NplVal *argv)
{
    NplSyncResult r = call_sync_core(function, environment, argc, argv);
    if (r.status != 0) {
        if (!npl_raise_from_primitive(r.value)) {
            npl_report_error_object(r.value);
            exit(1);
        }
        exit(1);
    }
    return r.value;
}
