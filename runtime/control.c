/* Runtime control, dynamic state, and tail-call machinery.
 *
 * the wind/handler/parameter chains are per-thread, held in the current
 * NplThreadContext. The three chains are registered as GC roots once, at
 * thread attach (thread.c), so every thread's dynamic state is visible to a
 * collection. Parameter *objects* stay process-wide; their bindings below
 * are not. */

#include "npl.h"
#include "dap.h"
#include "thread.h"
#include <setjmp.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define CTX npl_ctx()

static int control_error(const char *who, const char *message,
                         NplVal irritant, NplVal *out)
{
    *out = npl_make_error_object_internal("error", who, message, irritant);
    return 1;
}

static NplVal primordial_uncaught(NplVal environment, int64_t argc,
                                  NplVal *argv)
{
    (void)environment;
    (void)argc;
    npl_report_error_object(argv[0]);
    exit(1);
}

void npl_control_init(void)
{
    CTX->current_wind = npl_nil();
    CTX->current_handler = npl_nil();
    CTX->current_parameters = npl_nil();
    CTX->parameter_cells = npl_nil();
    CTX->thread_local_cells = npl_nil();
    NplVal root = npl_parameterization_root();
    npl_gc_root(&root);
    CTX->current_parameterization = root;
    npl_gc_unroot(&root);
    NplVal handler = npl_make_closure(primordial_uncaught, npl_nil(), 2);
    CTX->initial_handler = npl_handler_push_initial(handler);
}

NplVal npl_make_values(int64_t argc, NplVal *argv)
{
    if (argc == 1) return argv[0];
    if (argc < 0 || (uint64_t)argc > UINT32_MAX) {
        fprintf(stderr, "values: unsupported value count\n");
        exit(1);
    }
    NplValues *values = (NplValues *)npl_alloc_object(
        sizeof(NplValues) + (size_t)argc * sizeof(NplVal));
    values->header.tag = BOX_VALUES;
    values->header.flags = 0;
    values->count = (uint32_t)argc;
    values->capacity = (uint32_t)argc;
    for (int64_t i = 0; i < argc; i++) values->data[i] = argv[i];
    return (NplVal)(uintptr_t)values | TAG_BOXED;
}

NplVal npl_list_to_values(NplVal list)
{
    int64_t count = 0;
    for (NplVal rest = list; !npl_is_nil(rest); rest = npl_cdr(rest)) {
        if (!npl_is_pair(rest)) {
            fprintf(stderr, "continuation: arguments are not a proper list\n");
            exit(1);
        }
        if ((uint64_t)count == UINT32_MAX) npl_runtime_oom_internal();
        count++;
    }
    if (count == 1) return npl_car(list);

    npl_gc_root(&list);
    NplValues *values = (NplValues *)npl_alloc_object(
        sizeof(NplValues) + (size_t)count * sizeof(NplVal));
    values->header.tag = BOX_VALUES;
    values->header.flags = 0;
    values->count = (uint32_t)count;
    values->capacity = (uint32_t)count;
    NplVal rest = list;
    for (int64_t i = 0; i < count; i++) {
        values->data[i] = npl_car(rest);
        rest = npl_cdr(rest);
    }
    npl_gc_unroot(&list);
    return (NplVal)(uintptr_t)values | TAG_BOXED;
}

int npl_expect_one_status(NplVal value, NplVal *out)
{
    if (npl_is_boxed(value) && npl_header(value)->tag == BOX_VALUES) {
        NplValues *values = (NplValues *)npl_header(value);
        return control_error("value context", "expected 1 value",
                             npl_fixnum((int64_t)values->count), out);
    }
    *out = value;
    return 0;
}

NplVal npl_expect_one(NplVal value)
{
    NplVal out = npl_nil();
    if (npl_expect_one_status(value, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_values_dispatch_status(NplVal consumer_value, NplVal continuation,
                               NplVal value, NplVal *err_out)
{
    if (npl_is_false(npl_procedure_p(consumer_value)))
        return control_error("call-with-values", "expected a procedure",
                             consumer_value, err_out);

    uint32_t count = 1;
    NplVal *values = &value;
    if (npl_is_boxed(value) && npl_header(value)->tag == BOX_VALUES) {
        NplValues *multiple = (NplValues *)npl_header(value);
        count = multiple->count;
        values = multiple->data;
    }

    size_t argc = (size_t)count + 1;
    NplVal *arguments = (NplVal *)malloc(argc * sizeof(NplVal));
    if (!arguments) npl_runtime_oom_internal();
    npl_cleanup_push(free, arguments);
    for (uint32_t i = 0; i < count; i++) arguments[i] = values[i];
    arguments[count] = continuation;
    npl_tail_request_closure(consumer_value, (int64_t)argc, arguments);
    npl_cleanup_pop();
    free(arguments);
    return 0;
}

void npl_values_dispatch(NplVal consumer_value, NplVal continuation,
                         NplVal value)
{
    NplVal err = npl_nil();
    if (npl_values_dispatch_status(consumer_value, continuation,
                                   value, &err) != 0) {
        if (CTX->tail_context != NULL) {
            npl_raise(err, npl_nil(), 0);
            return;
        }
        npl_raise_record(err);
    }
}

NplWindFrame *require_wind_frame(NplVal value, const char *who)
{
    if (!npl_is_boxed(value) || npl_header(value)->tag != BOX_WIND_FRAME) {
        fprintf(stderr, "%s: invalid wind frame\n", who);
        exit(1);
    }
    return (NplWindFrame *)npl_header(value);
}

NplVal npl_current_wind(void)
{
    return CTX->current_wind;
}

NplVal npl_current_handler(void)
{
    return CTX->current_handler;
}

#define PROMISE_DONE 0u
#define PROMISE_DELAY 1u
#define PROMISE_CHAIN 2u
#define PROMISE_REDIRECT 3u

static NplVal make_promise_state(uint32_t state, NplVal value)
{
    NplPromise *promise = (NplPromise *)npl_alloc_object(sizeof(NplPromise));
    promise->header.tag = BOX_PROMISE;
    promise->header.flags = 0;
    promise->state = state;
    promise->reserved = 0;
    promise->value = value;
    return (NplVal)(uintptr_t)promise | TAG_BOXED;
}

static NplVal make_promise(NplVal value)
{
    if (npl_is_boxed(value) && npl_header(value)->tag == BOX_PROMISE)
        return value;
    return make_promise_state(PROMISE_DONE, value);
}

static int make_delayed_promise_status(NplVal thunk, uint32_t state,
                                       const char *who, NplVal *out)
{
    if (npl_is_false(npl_procedure_p(thunk)))
        return control_error(who, "expected a procedure", thunk, out);
    *out = make_promise_state(state, thunk);
    return 0;
}

int npl_promise_op_status(int64_t argc, NplVal *argv, NplVal *out)
{
    if (argc != 2 || !npl_is_fixnum(argv[0])) {
        fprintf(stderr, "promise operation: expected two arguments\n");
        exit(1);
    }
    switch (npl_fixnum_value(argv[0])) {
    case 0:
        *out = make_promise(argv[1]);
        return 0;
    case 1:
        *out = (npl_is_boxed(argv[1]) &&
                npl_header(argv[1])->tag == BOX_PROMISE)
            ? npl_true() : npl_false();
        return 0;
    case 2:
        return make_delayed_promise_status(argv[1], PROMISE_DELAY, "delay", out);
    case 3:
        return make_delayed_promise_status(argv[1], PROMISE_CHAIN,
                                           "delay-force", out);
    default:
        fprintf(stderr, "promise operation: invalid operation\n");
        exit(1);
    }
}

NplVal npl_promise_op(int64_t argc, NplVal *argv)
{
    NplVal out = npl_nil();
    if (npl_promise_op_status(argc, argv, &out) != 0)
        npl_raise_record(out);
    return out;
}

static void promise_force_step(NplVal context_value, NplVal value);

static NplVal promise_force_resume(NplVal environment, int64_t argc,
                                   NplVal *argv)
{
    if (argc != 1 || !npl_is_boxed(environment) ||
        npl_header(environment)->tag != BOX_PROMISE_CONTEXT) {
        fprintf(stderr, "force: invalid promise callback\n");
        exit(1);
    }
    NplPromiseContext *context =
        (NplPromiseContext *)npl_header(environment);
    if (!npl_is_boxed(context->current) ||
        npl_header(context->current)->tag != BOX_PROMISE) {
        fprintf(stderr, "force: invalid promise state\n");
        exit(1);
    }
    NplPromise *promise = (NplPromise *)npl_header(context->current);
    if (promise->state == PROMISE_DELAY) {
        promise->state = PROMISE_DONE;
        promise->value = argv[0];
        npl_gc_write_barrier(promise, argv[0]);
        promise_force_step(environment, context->current);
    } else if (promise->state == PROMISE_CHAIN) {
        promise->state = PROMISE_REDIRECT;
        promise->value = argv[0];
        npl_gc_write_barrier(promise, argv[0]);
        promise_force_step(environment, argv[0]);
    } else {
        promise_force_step(environment, context->current);
    }
    return npl_nil();
}

static void promise_force_step(NplVal context_value, NplVal value)
{
    NplPromiseContext *context =
        (NplPromiseContext *)npl_header(context_value);
    while (npl_is_boxed(value) &&
           npl_header(value)->tag == BOX_PROMISE) {
        NplPromise *promise = (NplPromise *)npl_header(value);
        if (promise->state == PROMISE_DONE) {
            value = promise->value;
            break;
        }
        if (promise->state == PROMISE_REDIRECT) {
            npl_safepoint_poll();
            value = promise->value;
            continue;
        }
        context->current = value;
        npl_gc_write_barrier(context, value);
        NplVal callback = npl_segment_ensure(npl_make_closure(
            promise_force_resume, context_value, 1));
        npl_tail_request_closure(promise->value, 1, &callback);
        return;
    }

    if (npl_is_boxed(context->root) &&
        npl_header(context->root)->tag == BOX_PROMISE) {
        NplPromise *root = (NplPromise *)npl_header(context->root);
        if (root->state != PROMISE_DONE) {
            root->state = PROMISE_DONE;
            root->value = value;
            npl_gc_write_barrier(root, value);
        } else {
            value = root->value;
        }
    }
    npl_tail_request_closure(context->continuation, 1, &value);
}

void npl_force(NplVal value, NplVal continuation)
{
    if (!npl_is_boxed(value) || npl_header(value)->tag != BOX_PROMISE) {
        npl_tail_request_closure(continuation, 1, &value);
        return;
    }
    NplPromiseContext *context =
        (NplPromiseContext *)npl_alloc_object(sizeof(NplPromiseContext));
    context->header.tag = BOX_PROMISE_CONTEXT;
    context->header.flags = 0;
    context->root = value;
    context->current = value;
    context->continuation = continuation;
    promise_force_step((NplVal)(uintptr_t)context | TAG_BOXED, value);
}

int npl_handler_push_status(NplVal procedure, NplVal *out)
{
    if (npl_is_false(npl_procedure_p(procedure)))
        return control_error("with-exception-handler",
                             "handler is not a procedure", procedure, out);
    NplHandlerFrame *frame =
        (NplHandlerFrame *)npl_alloc_object(sizeof(NplHandlerFrame));
    frame->header.tag = BOX_HANDLER_FRAME;
    frame->header.flags = 0;
    frame->parent = CTX->current_handler;
    frame->procedure = procedure;
    CTX->current_handler = (NplVal)(uintptr_t)frame | TAG_BOXED;
    *out = CTX->current_handler;
    return 0;
}

NplVal npl_handler_push(NplVal procedure)
{
    NplVal out = npl_nil();
    if (npl_handler_push_status(procedure, &out) != 0)
        npl_raise_record(out);
    return out;
}

NplVal npl_handler_push_initial(NplVal procedure)
{
    NplVal frame = npl_handler_push(procedure);
    npl_header_set_flag(npl_header(frame), NPL_FLAG_INITIAL_HANDLER);
    return frame;
}

NplVal npl_handler_pop(NplVal value)
{
    if (!npl_is_boxed(value) || npl_header(value)->tag != BOX_HANDLER_FRAME ||
        CTX->current_handler != value) {
        fprintf(stderr, "with-exception-handler: non-current handler exit\n");
        exit(1);
    }
    NplHandlerFrame *frame = (NplHandlerFrame *)npl_header(value);
    CTX->current_handler = frame->parent;
    return npl_nil();
}

static NplVal raise_handler_returned(NplVal environment, int64_t argc,
                                     NplVal *argv);

void npl_raise(NplVal value, NplVal continuation, int64_t continuable)
{
    npl_debug_capture_backtrace();
    npl_dap_on_exception("raised", value);
    if (npl_is_nil(CTX->current_handler)) {
        if (!npl_is_nil(CTX->initial_handler)) {
            CTX->current_handler = CTX->initial_handler;
        } else {
            npl_report_error_object(value);
            exit(1);
        }
    }
    if (!npl_is_boxed(CTX->current_handler) ||
        npl_header(CTX->current_handler)->tag != BOX_HANDLER_FRAME) {
        fprintf(stderr, "raise: invalid handler chain\n");
        exit(1);
    }

    NplVal frame_value = CTX->current_handler;
    NplHandlerFrame *frame = (NplHandlerFrame *)npl_header(frame_value);
    if ((frame->header.flags & NPL_FLAG_INITIAL_HANDLER) &&
        frame_value != CTX->initial_handler &&
        !npl_is_nil(CTX->initial_handler)) {
        frame_value = CTX->initial_handler;
        frame = (NplHandlerFrame *)npl_header(frame_value);
    }
    NplRaiseContext *context =
        (NplRaiseContext *)npl_alloc_object(sizeof(NplRaiseContext));
    context->header.tag = BOX_RAISE_CONTEXT;
    context->header.flags = 0;
    context->frame = frame_value;
    context->continuation = continuation;
    context->value = value;
    context->continuable = continuable ? 1u : 0u;
    context->reserved = 0;
    NplVal context_value = (NplVal)(uintptr_t)context | TAG_BOXED;

    CTX->current_handler = frame->parent;
    NplVal callback = npl_make_closure(
        raise_handler_returned, context_value, 1);
    NplVal arguments[2] = { value, callback };
    npl_tail_request_closure(frame->procedure, 2, arguments);
}

static NplVal raise_handler_returned(NplVal environment, int64_t argc,
                                     NplVal *argv)
{
    if (argc != 1 || !npl_is_boxed(environment) ||
        npl_header(environment)->tag != BOX_RAISE_CONTEXT) {
        fprintf(stderr, "raise: invalid handler callback\n");
        exit(1);
    }
    NplRaiseContext *context = (NplRaiseContext *)npl_header(environment);
    if (context->continuable) {
        CTX->current_handler = context->frame;
        npl_tail_request_closure(context->continuation, 1, argv);
    } else {
        npl_raise(context->value, npl_nil(), 0);
    }
    return npl_nil();
}

int npl_wind_push_status(NplVal before, NplVal after, NplVal *out)
{
    if (npl_is_false(npl_procedure_p(before)))
        return control_error("dynamic-wind", "expected a procedure",
                             before, out);
    if (npl_is_false(npl_procedure_p(after)))
        return control_error("dynamic-wind", "expected a procedure",
                             after, out);
    NplWindFrame *frame = (NplWindFrame *)npl_alloc_object(sizeof(NplWindFrame));
    frame->header.tag = BOX_WIND_FRAME;
    frame->header.flags = 0;
    frame->parent = CTX->current_wind;
    frame->before = before;
    frame->after = after;
    frame->handler = CTX->current_handler;
    frame->parameters = CTX->current_parameters;
    frame->prompts = CTX->current_prompts;
    frame->prompt_splices = CTX->prompt_splices;
    frame->parameterization = CTX->current_parameterization;
    frame->segment = CTX->current_segment;
    frame->marks = CTX->marks;
    frame->extent_key = CTX->pending_extent_key;
    CTX->pending_extent_key = npl_nil();
    frame->id = CTX->next_wind_id++;
    CTX->current_wind = (NplVal)(uintptr_t)frame | TAG_BOXED;
    *out = CTX->current_wind;
    return 0;
}

NplVal npl_wind_push(NplVal before, NplVal after)
{
    NplVal out = npl_nil();
    if (npl_wind_push_status(before, after, &out) != 0)
        npl_raise_record(out);
    return out;
}

NplVal npl_wind_pop(NplVal value)
{
    NplWindFrame *frame = require_wind_frame(value, "dynamic-wind");
    if (CTX->current_wind != value) {
        fprintf(stderr, "dynamic-wind: non-current frame exit\n");
        exit(1);
    }
    CTX->current_wind = frame->parent;
    return npl_nil();
}

NplVal npl_wind_exit_step(void)
{
    if (npl_is_nil(CTX->current_wind)) return npl_false();
    NplWindFrame *frame = require_wind_frame(CTX->current_wind, "exit");
    CTX->current_wind = frame->parent;
    return frame->after;
}
