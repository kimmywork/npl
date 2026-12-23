/*
 * prompt.c — runtime prompt frames and per-thread meta-continuations.
 *
 * A prompt frame is part of the runtime dynamic context: call/cc captures the
 * current chain in NplDynamicContext and npl_wind_transfer reinstates it on the
 * invoking thread. This is the shared semantic boundary used by compiled code
 * and the evaluator; the library-level prompt operators no longer hide prompt
 * state in a parameter or in user thread-specific fields.
 *
 * A same-thread composable/non-composable invocation installs a one-shot
 * override in the invoking thread's context. The prompt terminal consumes it,
 * so the captured prefix returns to that invocation while a later return
 * through the same prompt uses the ordinary continuation.
 */
#include "npl.h"
#include "dap.h"
#include "thread.h"
#include "thread-sched.h"
#include <stdlib.h>

#define CTX npl_ctx()

static int require_prompt_status(NplVal value, const char *who,
                                 NplPromptFrame **frame_out, NplVal *err_out)
{
    if (!npl_is_boxed(value) || npl_header(value)->tag != BOX_PROMPT_FRAME) {
        *err_out = npl_make_error_object_internal("error", who,
                                                  "not a prompt frame", value);
        return 1;
    }
    *frame_out = (NplPromptFrame *)npl_header(value);
    return 0;
}

NplVal npl_prompt_make(NplVal tag, NplVal handler)
{
    NplPromptFrame *frame =
        (NplPromptFrame *)npl_alloc_object(sizeof(NplPromptFrame));
    frame->header.tag = BOX_PROMPT_FRAME;
    frame->header.flags = 0;
    frame->tag = tag;
    frame->handler = handler;
    frame->escape = npl_nil();
    frame->return_ = npl_nil();
    frame->parent = npl_nil();
    frame->origin = npl_nil();
    frame->root_context = npl_nil();
    frame->root_target = npl_nil();
    frame->barrier = 0;
    frame->root = 0;
    frame->root_kind = NPL_PROMPT_ROOT_NONE;
    return (NplVal)(uintptr_t)frame | TAG_BOXED;
}

NplVal npl_prompt_p(NplVal value)
{
    return npl_is_boxed(value) && npl_header(value)->tag == BOX_PROMPT_FRAME
               ? npl_true()
               : npl_false();
}

int npl_prompt_tag_status(NplVal value, NplVal *out)
{
    NplPromptFrame *frame = NULL;
    if (require_prompt_status(value, "prompt-tag", &frame, out) != 0) return 1;
    *out = frame->tag;
    return 0;
}

NplVal npl_prompt_tag(NplVal value)
{
    NplVal out = npl_nil();
    if (npl_prompt_tag_status(value, &out) != 0) npl_raise_record(out);
    return out;
}

int npl_prompt_handler_status(NplVal value, NplVal *out)
{
    NplPromptFrame *frame = NULL;
    if (require_prompt_status(value, "prompt-handler", &frame, out) != 0)
        return 1;
    *out = frame->handler;
    return 0;
}

NplVal npl_prompt_handler(NplVal value)
{
    NplVal out = npl_nil();
    if (npl_prompt_handler_status(value, &out) != 0) npl_raise_record(out);
    return out;
}

int npl_prompt_escape_status(NplVal value, NplVal *out)
{
    NplPromptFrame *frame = NULL;
    if (require_prompt_status(value, "prompt-escape", &frame, out) != 0)
        return 1;
    *out = frame->escape;
    return 0;
}

NplVal npl_prompt_escape(NplVal value)
{
    NplVal out = npl_nil();
    if (npl_prompt_escape_status(value, &out) != 0) npl_raise_record(out);
    return out;
}

int npl_prompt_set_escape_status(NplVal value, NplVal escape, NplVal *out)
{
    NplPromptFrame *frame = NULL;
    if (require_prompt_status(value, "prompt-escape-set!", &frame, out) != 0)
        return 1;
    frame->escape = escape;
    npl_gc_write_barrier(frame, escape);
    *out = npl_unspecified();
    return 0;
}

NplVal npl_prompt_set_escape(NplVal value, NplVal escape)
{
    NplVal out = npl_nil();
    if (npl_prompt_set_escape_status(value, escape, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_prompt_return_status(NplVal value, NplVal *out)
{
    NplPromptFrame *frame = NULL;
    if (require_prompt_status(value, "prompt-return", &frame, out) != 0)
        return 1;
    *out = frame->return_;
    return 0;
}

NplVal npl_prompt_return(NplVal value)
{
    NplVal out = npl_nil();
    if (npl_prompt_return_status(value, &out) != 0) npl_raise_record(out);
    return out;
}

int npl_prompt_set_return_status(NplVal value, NplVal return_value, NplVal *out)
{
    NplPromptFrame *frame = NULL;
    if (require_prompt_status(value, "prompt-return-set!", &frame, out) != 0)
        return 1;
    frame->return_ = return_value;
    npl_gc_write_barrier(frame, return_value);
    *out = npl_unspecified();
    return 0;
}

NplVal npl_prompt_set_return(NplVal value, NplVal return_value)
{
    NplVal out = npl_nil();
    if (npl_prompt_set_return_status(value, return_value, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_prompt_push_status(NplVal value, NplVal *out)
{
    NplPromptFrame *frame = NULL;
    if (require_prompt_status(value, "prompt-push!", &frame, out) != 0)
        return 1;
    frame->parent = CTX->current_prompts;
    frame->origin = CTX->current_segment;
    npl_gc_write_barrier(frame, frame->parent);
    npl_gc_write_barrier(frame, frame->origin);
    CTX->current_prompts = value;
    *out = npl_unspecified();
    return 0;
}

NplVal npl_prompt_push(NplVal value)
{
    NplVal out = npl_nil();
    if (npl_prompt_push_status(value, &out) != 0) npl_raise_record(out);
    return out;
}

int npl_prompt_pop_status(NplVal value, NplVal *out)
{
    NplPromptFrame *frame = NULL;
    if (require_prompt_status(value, "prompt-pop!", &frame, out) != 0)
        return 1;
    if (CTX->current_prompts == value)
        CTX->current_prompts = frame->parent;
    *out = npl_unspecified();
    return 0;
}

NplVal npl_prompt_pop(NplVal value)
{
    NplVal out = npl_nil();
    if (npl_prompt_pop_status(value, &out) != 0) npl_raise_record(out);
    return out;
}

NplVal npl_prompt_enter(NplVal tag, NplVal handler, NplVal escape, NplVal barrier)
{
    NplPromptFrame *frame =
        (NplPromptFrame *)npl_alloc_object(sizeof(NplPromptFrame));
    frame->header.tag = BOX_PROMPT_FRAME;
    frame->header.flags = 0;
    frame->tag = tag;
    frame->handler = handler;
    frame->escape = escape;
    frame->return_ = escape;
    frame->parent = CTX->current_prompts;
    frame->origin = CTX->current_segment;
    frame->root_context = npl_nil();
    frame->root_target = npl_nil();
    frame->barrier = npl_is_false(barrier) ? 0 : 1;
    frame->root = 0;
    frame->root_kind = NPL_PROMPT_ROOT_NONE;
    NplVal value = (NplVal)(uintptr_t)frame | TAG_BOXED;
    CTX->current_prompts = value;
    return value;
}

int npl_prompt_take_return_status(NplVal prompt, NplVal *out);

int npl_prompt_leave_status(NplVal value, NplVal *out)
{
    NplPromptFrame *frame = NULL;
    if (require_prompt_status(value, "prompt-leave!", &frame, out) != 0)
        return 1;
    if (CTX->current_prompts == value)
        CTX->current_prompts = frame->parent;
    if (npl_is_nil(CTX->prompt_overrides)) {
        *out = npl_false();
        return 0;
    }
    return npl_prompt_take_return_status(value, out);
}

NplVal npl_prompt_leave(NplVal value)
{
    NplVal out = npl_nil();
    if (npl_prompt_leave_status(value, &out) != 0) npl_raise_record(out);
    return out;
}

NplVal npl_prompt_splice_next(NplVal frame)
{
    for (NplVal rest = CTX->prompt_splices;
         npl_is_pair(rest);
         rest = npl_pair_ptr(rest)->cdr) {
        NplVal entry = npl_pair_ptr(rest)->car;
        if (npl_is_pair(entry) &&
            npl_pair_ptr(entry)->car == frame)
            return npl_pair_ptr(entry)->cdr;
    }
    return npl_false();
}

NplVal npl_prompt_splices_capture(void)
{
    NplVal result = npl_nil();
    npl_gc_root(&result);
    NplVal tail = npl_nil();
    for (NplVal rest = CTX->prompt_splices; !npl_is_nil(rest); rest = npl_cdr(rest)) {
        NplVal node = npl_cons(npl_car(rest), npl_nil());
        if (npl_is_nil(tail)) result = node;
        else npl_set_cdr(tail, node);
        tail = node;
    }
    npl_gc_unroot(&result);
    return result;
}

int npl_prompt_install_splice_status(NplVal origin, NplVal tail, NplVal *out)
{
    NplPromptFrame *frame = NULL;
    if (require_prompt_status(origin, "prompt-install-splice!",
                              &frame, out) != 0)
        return 1;
    NplVal entry = npl_cons(origin, tail);
    CTX->prompt_splices = npl_cons(entry, CTX->prompt_splices);
    *out = npl_unspecified();
    return 0;
}

NplVal npl_prompt_install_splice(NplVal origin, NplVal tail)
{
    NplVal out = npl_nil();
    if (npl_prompt_install_splice_status(origin, tail, &out) != 0)
        npl_raise_record(out);
    return out;
}

NplVal npl_prompt_remove_splice(NplVal origin)
{
    NplVal previous = npl_false();
    NplVal rest = CTX->prompt_splices;
    while (npl_is_pair(rest)) {
        NplVal entry = npl_pair_ptr(rest)->car;
        NplVal next = npl_pair_ptr(rest)->cdr;
        if (npl_is_pair(entry) &&
            npl_pair_ptr(entry)->car == origin) {
            if (npl_is_false(previous))
                CTX->prompt_splices = next;
            else
                npl_set_cdr(previous, next);
            return npl_unspecified();
        }
        previous = rest;
        rest = next;
    }
    return npl_unspecified();
}

static NplVal prompt_next(NplVal frame)
{
    NplVal tail = npl_prompt_splice_next(frame);
    if (npl_is_false(tail))
        return ((NplPromptFrame *)npl_header(frame))->parent;
    return tail;
}

NplVal npl_prompt_swap_chain(NplVal chain)
{
    NplVal saved = CTX->current_prompts;
    CTX->current_prompts = chain;
    return saved;
}

NplVal npl_prompt_find(NplVal tag)
{
    NplVal rest = CTX->current_prompts;
    while (npl_is_boxed(rest) && npl_header(rest)->tag == BOX_PROMPT_FRAME) {
        if (((NplPromptFrame *)npl_header(rest))->tag == tag)
            return rest;
        rest = prompt_next(rest);
    }
    return npl_false();
}

NplVal npl_prompt_current(void)
{
    return CTX->current_prompts;
}

static NplVal prompt_list(NplVal frame, NplVal origin)
{
    if (!npl_is_boxed(frame) || npl_header(frame)->tag != BOX_PROMPT_FRAME)
        return npl_nil();
    if (frame == origin)
        return npl_cons(frame, npl_nil());
    return npl_cons(frame, prompt_list(prompt_next(frame), origin));
}

NplVal npl_prompt_list_current(void)
{
    return prompt_list(CTX->current_prompts, npl_nil());
}

NplVal npl_prompt_list_from(NplVal origin)
{
    if (!npl_is_boxed(origin) ||
        npl_header(origin)->tag != BOX_PROMPT_FRAME)
        return npl_nil();
    return prompt_list(CTX->current_prompts, origin);
}

int npl_prompt_origin_status(NplVal value, NplVal *out)
{
    NplPromptFrame *frame = NULL;
    if (require_prompt_status(value, "prompt-origin", &frame, out) != 0)
        return 1;
    *out = frame->origin;
    return 0;
}

NplVal npl_prompt_origin(NplVal value)
{
    NplVal out = npl_nil();
    if (npl_prompt_origin_status(value, &out) != 0) npl_raise_record(out);
    return out;
}

int npl_prompt_inside_p_status(NplVal prompt, NplVal segment, NplVal splices,
                               NplVal *out)
{
    NplPromptFrame *frame = NULL;
    if (require_prompt_status(prompt, "prompt-inside?", &frame, out) != 0)
        return 1;
    if (frame->root) {
        *out = npl_true();
        return 0;
    }
    if (!npl_is_boxed(segment) ||
        npl_header(segment)->tag != BOX_CONTINUATION_SEGMENT) {
        *out = npl_false();
        return 0;
    }
    NplVal origin =
        ((NplContinuationSegment *)npl_header(segment))->origin_prompt;
    while (npl_is_boxed(origin) && npl_header(origin)->tag == BOX_PROMPT_FRAME) {
        if (origin == prompt) {
            *out = npl_true();
            return 0;
        }
        NplVal next = ((NplPromptFrame *)npl_header(origin))->parent;
        for (NplVal rest = splices; !npl_is_nil(rest); rest = npl_cdr(rest)) {
            NplVal entry = npl_car(rest);
            if (npl_car(entry) == origin) { next = npl_cdr(entry); break; }
        }
        origin = next;
    }
    *out = npl_false();
    return 0;
}

NplVal npl_prompt_inside_p(NplVal prompt, NplVal segment, NplVal splices)
{
    NplVal out = npl_nil();
    if (npl_prompt_inside_p_status(prompt, segment, splices, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_prompt_set_barrier_status(NplVal value, NplVal flag, NplVal *out)
{
    NplPromptFrame *frame = NULL;
    if (require_prompt_status(value, "prompt-set-barrier!", &frame, out) != 0)
        return 1;
    frame->barrier = npl_is_false(flag) ? 0 : 1;
    *out = npl_unspecified();
    return 0;
}

NplVal npl_prompt_set_barrier(NplVal value, NplVal flag)
{
    NplVal out = npl_nil();
    if (npl_prompt_set_barrier_status(value, flag, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_prompt_barrier_p_status(NplVal value, NplVal *out)
{
    NplPromptFrame *frame = NULL;
    if (require_prompt_status(value, "prompt-barrier?", &frame, out) != 0)
        return 1;
    *out = frame->barrier ? npl_true() : npl_false();
    return 0;
}

NplVal npl_prompt_barrier_p(NplVal value)
{
    NplVal out = npl_nil();
    if (npl_prompt_barrier_p_status(value, &out) != 0) npl_raise_record(out);
    return out;
}

int npl_prompt_root_p_status(NplVal value, NplVal *out)
{
    NplPromptFrame *frame = NULL;
    if (require_prompt_status(value, "prompt-root?", &frame, out) != 0)
        return 1;
    *out = frame->root ? npl_true() : npl_false();
    return 0;
}

NplVal npl_prompt_root_p(NplVal value)
{
    NplVal out = npl_nil();
    if (npl_prompt_root_p_status(value, &out) != 0) npl_raise_record(out);
    return out;
}

NplVal npl_prompt_override_total(void)
{
    int64_t count = 0;
    for (NplVal rest = CTX->prompt_overrides;
         npl_is_pair(rest);
         rest = npl_cdr(rest))
        count++;
    return npl_fixnum(count);
}

int npl_prompt_install_override_status(NplVal prompt, NplVal target,
                                       NplVal *out)
{
    NplPromptFrame *frame = NULL;
    if (require_prompt_status(prompt, "prompt-install-override!",
                              &frame, out) != 0)
        return 1;
    NplVal entry = npl_cons(prompt, target);
    CTX->prompt_overrides = npl_cons(entry, CTX->prompt_overrides);
    *out = npl_unspecified();
    return 0;
}

NplVal npl_prompt_install_override(NplVal prompt, NplVal target)
{
    NplVal out = npl_nil();
    if (npl_prompt_install_override_status(prompt, target, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_prompt_take_return_status(NplVal prompt, NplVal *out)
{
    NplPromptFrame *frame = NULL;
    if (require_prompt_status(prompt, "prompt-take-return!", &frame, out) != 0)
        return 1;
    NplVal previous = npl_false();
    NplVal rest = CTX->prompt_overrides;
    while (npl_is_pair(rest)) {
        NplVal entry = npl_car(rest);
        NplVal next = npl_cdr(rest);
        if (npl_is_pair(entry) &&
            npl_car(entry) == prompt) {
            if (npl_is_false(previous))
                CTX->prompt_overrides = next;
            else
                npl_set_cdr(previous, next);
            npl_prompt_remove_splice(prompt);
            *out = npl_cdr(entry);
            return 0;
        }
        previous = rest;
        rest = next;
    }
    npl_prompt_remove_splice(prompt);
    *out = npl_false();
    return 0;
}

NplVal npl_prompt_take_return(NplVal prompt)
{
    NplVal out = npl_nil();
    if (npl_prompt_take_return_status(prompt, &out) != 0)
        npl_raise_record(out);
    return out;
}

/* ---- default prompt root ---- */

static NplVal g_default_prompt_tag = 0;

NplVal npl_default_prompt_tag(void)
{
    if (g_default_prompt_tag == 0) {
        NplPromptTag *tag =
            (NplPromptTag *)npl_alloc_object(sizeof(NplPromptTag));
        tag->header.tag = BOX_PROMPT_TAG;
        tag->header.flags = NPL_FLAG_LITERAL;
        g_default_prompt_tag = (NplVal)(uintptr_t)tag | TAG_BOXED;
    }
    return g_default_prompt_tag;
}

static NplVal default_root_return(NplVal environment, int64_t argc,
                                  NplVal *argv)
{
    if (argc != 1 || !npl_is_boxed(environment) ||
        npl_header(environment)->tag != BOX_PROMPT_FRAME) {
        fprintf(stderr, "default prompt: invalid root return\n");
        exit(1);
    }
    NplPromptFrame *prompt = (NplPromptFrame *)npl_header(environment);
    NplVal target = npl_prompt_take_return(environment);
    if (CTX->current_prompts == environment)
        CTX->current_prompts = prompt->parent;
    NplVal continuation = npl_is_false(target) ? prompt->return_ : target;
    npl_tail_request_closure(continuation, 1, &argv[0]);
    return npl_nil();
}

void npl_default_prompt_mark_roots(void)
{
    if (g_default_prompt_tag != 0)
        npl_gc_mark_candidate_internal(g_default_prompt_tag);
}

NplVal npl_default_prompt_run(NplVal body, NplVal halt)
{
    NplVal prompt = npl_prompt_make(npl_default_prompt_tag(), npl_nil());
    NplPromptFrame *frame = (NplPromptFrame *)npl_header(prompt);
    frame->root = 1;
    frame->escape = halt;
    frame->return_ = halt;
    npl_gc_write_barrier(frame, halt);
    npl_prompt_push(prompt);
    NplVal continuation = npl_make_closure(default_root_return, prompt, 1);
    NplVal arguments[1] = { continuation };
    return npl_apply(body, 1, arguments);
}

static NplVal program_root_exit(NplVal environment, int64_t argc,
                                NplVal *argv)
{
    (void)environment;
    (void)argc;
    (void)argv;
    return npl_fixnum(0);
}

NplVal npl_default_prompt_begin(void)
{
    if (!npl_is_nil(CTX->default_prompt)) return npl_unspecified();
    NplVal prompt = npl_prompt_make(npl_default_prompt_tag(), npl_nil());
    npl_gc_root(&prompt);
    NplPromptFrame *frame = (NplPromptFrame *)npl_header(prompt);
    frame->root = 1;
    NplVal escape = npl_make_closure(program_root_exit, npl_nil(), -1);
    frame = (NplPromptFrame *)npl_header(prompt);
    frame->escape = escape;
    frame->return_ = escape;
    npl_gc_write_barrier(frame, escape);
    NplVal context = npl_capture_dynamic_context();
    frame = (NplPromptFrame *)npl_header(prompt);
    frame->root_context = context;
    npl_gc_write_barrier(frame, context);
    npl_prompt_push(prompt);
    CTX->default_prompt = prompt;
    npl_gc_unroot(&prompt);
    return npl_unspecified();
}

void npl_default_prompt_set_root(NplVal target, uint32_t kind)
{
    if (npl_is_nil(CTX->default_prompt)) return;
    NplPromptFrame *frame =
        (NplPromptFrame *)npl_header(CTX->default_prompt);
    frame->root_target = target;
    npl_gc_write_barrier(frame, target);
    frame->root_kind = kind;
}

int npl_prompt_root_kind_status(NplVal value, NplVal *out)
{
    NplPromptFrame *frame = NULL;
    if (require_prompt_status(value, "prompt-root-kind", &frame, out) != 0)
        return 1;
    *out = npl_fixnum((int64_t)frame->root_kind);
    return 0;
}

NplVal npl_prompt_root_kind(NplVal value)
{
    NplVal out = npl_nil();
    if (npl_prompt_root_kind_status(value, &out) != 0) npl_raise_record(out);
    return out;
}

NplVal npl_default_prompt_current(void)
{
    return CTX->default_prompt;
}

NplVal npl_default_prompt_finish_value(NplVal value)
{
    if (npl_is_nil(CTX->default_prompt)) return value;
    NplPromptFrame *frame =
        (NplPromptFrame *)npl_header(CTX->default_prompt);
    NplVal target = npl_prompt_take_return(CTX->default_prompt);
    if (npl_is_false(target)) return value;
    if (target == frame->return_ || target == frame->escape)
        return value;
    NplVal argument = value;
    return npl_apply(target, 1, &argument);
}

NplVal npl_default_prompt_finish(NplVal value)
{
    if (npl_is_nil(CTX->default_prompt)) return npl_fixnum(0);
    NplVal target = npl_prompt_take_return(CTX->default_prompt);
    if (npl_is_false(target)) return npl_fixnum(0);
    NplVal argument = value;
    return npl_apply(target, 1, &argument);
}

/* ---- B0 root abort and completion ---- */

static NplVal root_handler_done(NplVal environment, int64_t argc,
                                NplVal *argv)
{
    if (argc != 1 || !npl_is_boxed(environment) ||
        npl_header(environment)->tag != BOX_ROOT_ABORT) {
        fprintf(stderr, "default prompt: invalid handler completion\n");
        exit(1);
    }
    NplRootAbort *abort = (NplRootAbort *)npl_header(environment);
    return npl_prompt_root_finish(abort->prompt, argv[0]);
}

static NplVal root_abort_entry(NplVal environment, int64_t argc,
                               NplVal *argv)
{
    (void)argc;
    (void)argv;
    if (!npl_is_boxed(environment) ||
        npl_header(environment)->tag != BOX_ROOT_ABORT) {
        fprintf(stderr, "default prompt: invalid root abort\n");
        exit(1);
    }
    npl_gc_root(&environment);
    NplVal continuation = npl_make_closure(root_handler_done, environment, 1);
    NplRootAbort *abort = (NplRootAbort *)npl_header(environment);
    if (CTX->default_prompt == abort->prompt)
        CTX->default_prompt = npl_nil();

    uint32_t count = 0;
    for (NplVal rest = abort->arguments; !npl_is_nil(rest);
         rest = npl_cdr(rest)) {
        if (!npl_is_pair(rest)) {
            fprintf(stderr, "default prompt: arguments are not a list\n");
            exit(1);
        }
        count++;
    }
    NplVal *arguments =
        (NplVal *)malloc((size_t)(count + 1) * sizeof(NplVal));
    if (!arguments) npl_runtime_oom_internal();
    npl_cleanup_push(free, arguments);
    uint32_t index = 0;
    for (NplVal rest = abort->arguments; !npl_is_nil(rest);
         rest = npl_cdr(rest))
        arguments[index++] = npl_car(rest);
    arguments[count] = continuation;
    npl_tail_request_closure(abort->handler, (int64_t)count + 1, arguments);
    npl_cleanup_pop();
    free(arguments);
    npl_gc_unroot(&environment);
    return npl_nil();
}

static NplVal root_abort_start(NplVal environment, int64_t argc, NplVal *argv)
{
    if (!npl_is_boxed(environment) ||
        npl_header(environment)->tag != BOX_ROOT_ABORT || argc < 1) {
        fprintf(stderr, "default prompt: invalid root abort start\n");
        exit(1);
    }
    NplRootAbort *abort = (NplRootAbort *)npl_header(environment);
    abort->arguments = argv[0];
    npl_gc_write_barrier(abort, argv[0]);
    npl_wind_transfer(((NplPromptFrame *)npl_header(abort->prompt))->root_context,
                      npl_nil(),
                      npl_make_closure(root_abort_entry, environment, 1),
                      npl_nil());
    return npl_nil();
}

int npl_prompt_root_abort_status(NplVal prompt, NplVal handler, NplVal *out)
{
    NplPromptFrame *frame = NULL;
    if (require_prompt_status(prompt, "prompt-root-abort", &frame, out) != 0)
        return 1;
    if (!frame->root) {
        fprintf(stderr, "default prompt: root abort on a non-root prompt\n");
        exit(1);
    }
    NplRootAbort *abort =
        (NplRootAbort *)npl_alloc_object(sizeof(NplRootAbort));
    abort->header.tag = BOX_ROOT_ABORT;
    abort->header.flags = 0;
    abort->prompt = prompt;
    abort->handler = handler;
    abort->arguments = npl_nil();
    NplVal abort_value = (NplVal)(uintptr_t)abort | TAG_BOXED;
    npl_gc_root(&abort_value);
    NplVal closure = npl_make_closure(root_abort_start, abort_value, 2);
    npl_gc_unroot(&abort_value);
    *out = closure;
    return 0;
}

NplVal npl_prompt_root_abort(NplVal prompt, NplVal handler)
{
    NplVal out = npl_nil();
    if (npl_prompt_root_abort_status(prompt, handler, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_prompt_root_finish_status(NplVal prompt, NplVal values, NplVal *out)
{
    NplPromptFrame *frame = NULL;
    if (require_prompt_status(prompt, "prompt-root-finish", &frame, out) != 0)
        return 1;
    if (!frame->root) {
        fprintf(stderr, "default prompt: finish on a non-root prompt\n");
        exit(1);
    }
    switch (frame->root_kind) {
    case NPL_PROMPT_ROOT_PROGRAM:
        if (!CTX->program_jump) {
            fprintf(stderr, "default prompt: no program root\n");
            exit(1);
        }
        CTX->program_result = npl_fixnum(0);
        longjmp(*CTX->program_jump, 1);
        break;
    case NPL_PROMPT_ROOT_NATIVE: {
        NplThread *thread =
            (NplThread *)npl_header(npl_thread_current_object());
        thread->end_result = values;
        npl_gc_write_barrier(thread, values);
        if (!thread->armed) {
            fprintf(stderr, "default prompt: native root is not armed\n");
            exit(1);
        }
        longjmp(thread->terminate_jump, 1);
        break;
    }
    case NPL_PROMPT_ROOT_VIRTUAL:
        if (!frame->root_target || npl_is_nil(frame->root_target)) {
            fprintf(stderr, "default prompt: no virtual root\n");
            exit(1);
        }
        npl_vthread_finish_root(frame->root_target, values);
        if (!CTX->mount_jump) {
            fprintf(stderr, "default prompt: no virtual mount root\n");
            exit(1);
        }
        longjmp(*CTX->mount_jump, 1);
        break;
    default:
        fprintf(stderr, "default prompt: unset root kind\n");
        exit(1);
    }
    *out = npl_nil();
    return 0;
}

NplVal npl_prompt_root_finish(NplVal prompt, NplVal values)
{
    NplVal out = npl_nil();
    if (npl_prompt_root_finish_status(prompt, values, &out) != 0)
        npl_raise_record(out);
    return out;
}

/* Generated main runs the program body here so a root completion can unwind
 * nested trampolines (including synchronous library callbacks) to one C
 * landing pad. */
NplVal npl_program_run(NplVal body, NplVal halt)
{
    jmp_buf jump;
    jmp_buf *previous_jump = CTX->program_jump;
    NplVal previous_result = CTX->program_result;
    NplVal previous_prompts = CTX->current_prompts;
    NplVal previous_default = CTX->default_prompt;
    int saved_root_count = npl_gc_root_count_internal();
    int saved_cleanup = npl_cleanup_depth();
    int saved_handle_count = npl_handle_count_internal();
    NplHandleScope *saved_handle_scope = CTX->handle_scope;
    uintptr_t saved_stack_bottom = npl_gc_stack_bottom_internal();
    NplVal result;

    CTX->program_jump = &jump;
    CTX->program_result = npl_nil();
    if (setjmp(jump) == 0) {
        npl_default_prompt_begin();
        npl_default_prompt_set_root(npl_nil(), NPL_PROMPT_ROOT_PROGRAM);
        if (!previous_jump) npl_dap_wait_configuration_if_needed();
        result = npl_apply(body, 1, &halt);
    } else {
        npl_shared_release_all();
        npl_cleanup_release_to(saved_cleanup);
        npl_trampoline_release_abandoned();
        npl_gc_restore_root_count_internal(saved_root_count);
        npl_handle_restore_internal(saved_handle_count, saved_handle_scope);
        (void)npl_gc_swap_stack_bottom(saved_stack_bottom);
        result = CTX->program_result;
    }
    CTX->program_jump = previous_jump;
    CTX->program_result = previous_result;
    CTX->current_prompts = previous_prompts;
    CTX->default_prompt = previous_default;
    return result;
}

NplVal npl_program_exit_value(void)
{
    return CTX->program_result;
}
