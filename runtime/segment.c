/*
 * segment.c — A compiler-emitted continuation segments.
 *
 * The CPS frontend wraps the local continuation closure at every non-direct
 * user procedure call boundary in a BOX_CONTINUATION_SEGMENT. A segment is
 * an immutable semantic frame: it holds the raw CPS closure, the parent
 * segment (the continuation that receives this frame's result) and the
 * nearest enclosing prompt at creation. Segments are callable exactly like
 * the closure they wrap, so compiled code and the evaluator's native control
 * operators use one representation.
 *
 * Creation is conditional on an active prompt: without a delimiter no
 * prompt operation can capture a prefix, so the ordinary call path keeps the
 * raw closure and pays no allocation.
 */
#include "npl.h"
#include "thread.h"
#include <stdlib.h>

#define CTX npl_ctx()

static int segment_tagged(NplVal value)
{
    return npl_is_ptr(value) &&
           npl_header(value)->tag == BOX_CONTINUATION_SEGMENT;
}

static NplVal make_segment(NplVal closure, NplVal parent, NplVal prompt,
                           NplVal marks)
{
    NplContinuationSegment *segment = (NplContinuationSegment *)
        npl_alloc_object(sizeof(NplContinuationSegment));
    segment->header.tag = BOX_CONTINUATION_SEGMENT;
    segment->header.flags = 0;
    segment->closure = closure;
    segment->parent = parent;
    segment->origin_prompt = prompt;
    segment->marks = marks;
    segment->id = CTX->next_segment_id++;
    segment->depth = segment_tagged(parent)
        ? ((NplContinuationSegment *)npl_header(parent))->depth + 1 : 1;
    return (NplVal)(uintptr_t)segment | TAG_PTR;
}

NplVal npl_segment_make(NplVal closure)
{
    if (!npl_is_ptr(closure) || npl_header(closure)->tag != BOX_CLOSURE)
        return closure;
    if (npl_is_nil(CTX->current_prompts))
        return closure;
    return make_segment(closure, CTX->current_segment,
                        CTX->current_prompts, npl_nil());
}

/* Runtime-created transition continuations (wind before/after, converter and
 * promise callbacks) are non-tail calls with no compiler-emitted segment.
 * Give them a frame unconditionally so a capture inside the thunk sees the
 * same semantic boundary the compiler would have emitted. */
NplVal npl_segment_ensure(NplVal closure)
{
    if (!npl_is_ptr(closure) || npl_header(closure)->tag != BOX_CLOSURE)
        return closure;
    return make_segment(closure, CTX->current_segment,
                        CTX->current_prompts, npl_nil());
}

NplVal npl_segment_p(NplVal value)
{
    return segment_tagged(value) ? npl_true() : npl_false();
}

NplVal npl_segment_current(void)
{
    return CTX->current_segment;
}

static NplContinuationSegment *require_segment(NplVal value, const char *who)
{
    if (!segment_tagged(value))
        npl_primitive_error(who, "not a continuation segment", value);
    return (NplContinuationSegment *)npl_header(value);
}

NplVal npl_segment_parent(NplVal value)
{
    return require_segment(value, "segment-parent")->parent;
}

NplVal npl_segment_closure(NplVal value)
{
    return require_segment(value, "segment-closure")->closure;
}

NplVal npl_segment_depth(NplVal value)
{
    uint64_t depth = segment_tagged(value)
        ? ((NplContinuationSegment *)npl_header(value))->depth : 0;
    return npl_fixnum((int64_t)depth);
}

/* ---- continuation marks ---- */

/* Keys compare by identity. Fixnums and characters are immediate tagged
 * values, so equal printed names with distinct record/string identity stay
 * distinct; symbols are interned and compare by identity too. */
static int mark_key_equal(NplVal left, NplVal right)
{
    return left == right;
}

static int marks_contain(NplVal marks, NplVal key)
{
    while (npl_is_ptr(marks) && npl_header(marks)->tag == BOX_PAIR) {
        NplVal entry = npl_car(marks);
        if (mark_key_equal(npl_car(entry), key)) return 1;
        marks = npl_cdr(marks);
    }
    return 0;
}

/* Replace the existing entry in place (same list length), or prepend when
 * the frame has no mark for key. The tail of the old list is shared. */
static NplVal mark_replace(NplVal marks, NplVal key, NplVal value)
{
    NplVal entry = npl_car(marks);
    if (mark_key_equal(npl_car(entry), key)) {
        NplVal replacement = npl_cons(key, value);
        return npl_cons(replacement, npl_cdr(marks));
    }
    NplVal rest = mark_replace(npl_cdr(marks), key, value);
    return npl_cons(entry, rest);
}

static NplVal marks_with(NplVal marks, NplVal key, NplVal value)
{
    if (marks_contain(marks, key))
        return mark_replace(marks, key, value);
    return npl_cons(npl_cons(key, value), marks);
}

static NplVal segment_copy_marks(NplContinuationSegment *segment, NplVal marks)
{
    NplVal copy_value = make_segment(segment->closure, segment->parent,
                                     segment->origin_prompt, marks);
    NplContinuationSegment *copy =
        (NplContinuationSegment *)npl_header(copy_value);
    copy->id = segment->id;
    return copy_value;
}

NplVal npl_segment_mark(NplVal continuation, NplVal key, NplVal value)
{
    NplVal marked;
    if (segment_tagged(continuation)) {
        NplContinuationSegment *segment =
            (NplContinuationSegment *)npl_header(continuation);
        marked = segment_copy_marks(
            segment, marks_with(segment->marks, key, value));
    } else {
        marked = make_segment(continuation, CTX->current_segment,
                              CTX->current_prompts,
                              npl_cons(npl_cons(key, value), npl_nil()));
    }
    CTX->current_segment = marked;
    return marked;
}

/* A dynamic-wind cleanup is an implementation continuation of the same
 * semantic frame as the body's destination. Preserve that frame's marks/id. */
NplVal npl_segment_relay(NplVal closure, NplVal continuation)
{
    if (!segment_tagged(continuation)) return npl_segment_make(closure);
    NplContinuationSegment *source =
        (NplContinuationSegment *)npl_header(continuation);
    NplVal result = segment_copy_marks(source, source->marks);
    NplContinuationSegment *relay =
        (NplContinuationSegment *)npl_header(result);
    relay->closure = closure;
    npl_gc_write_barrier(relay, closure);
    return result;
}

NplVal npl_segment_marks(NplVal value)
{
    return require_segment(value, "segment-marks")->marks;
}

NplVal npl_segment_id(NplVal value)
{
    return npl_fixnum((int64_t)require_segment(value, "segment-id")->id);
}

static NplVal scope_identity(NplVal environment, int64_t argc, NplVal *argv)
{
    (void)environment;
    if (argc != 1) {
        fprintf(stderr, "mark scope: invalid continuation\n");
        exit(1);
    }
    return argv[0];
}

NplVal npl_mark_scope_current(void)
{
    NplVal marks = CTX->marks;
    if (segment_tagged(marks)) return marks;
    return CTX->current_segment;
}

/* The evaluator scope token keeps both the actual segment and the effective
 * mark frame, so ending a nested scope restores the enclosing adapter state
 * even when helper calls changed CTX->current_segment meanwhile. */
static NplVal mark_scope_token(NplVal saved, NplVal saved_marks)
{
    return npl_cons(saved, saved_marks);
}

static NplVal mark_scope_base(void)
{
    NplVal marks = CTX->marks;
    if (segment_tagged(marks)) return marks;
    return CTX->current_segment;
}

NplVal npl_mark_scope_begin(NplVal key, NplVal value)
{
    NplVal saved = CTX->current_segment;
    NplVal saved_marks = CTX->marks;
    NplVal base = mark_scope_base();
    NplVal marked;
    if (segment_tagged(base) &&
        ((NplContinuationSegment *)npl_header(base))->origin_prompt ==
            CTX->current_prompts) {
        NplContinuationSegment *segment =
            (NplContinuationSegment *)npl_header(base);
        marked = segment_copy_marks(
            segment, marks_with(segment->marks, key, value));
    } else {
        NplVal closure = npl_make_closure(scope_identity, npl_nil(), 1);
        marked = make_segment(closure, base, CTX->current_prompts,
                              npl_cons(npl_cons(key, value), npl_nil()));
    }
    NplVal token = mark_scope_token(saved, saved_marks);
    CTX->current_segment = marked;
    CTX->marks = marked;
    return token;
}

/* Non-tail evaluator mark: the body gets its own semantic frame, matching
 * the compiler's non-tail continuation segment. A fresh id makes the frame
 * distinct; the enclosing mark frame is restored on normal return. */
NplVal npl_mark_scope_begin_frame(NplVal key, NplVal value)
{
    NplVal saved = CTX->current_segment;
    NplVal saved_marks = CTX->marks;
    NplVal base = mark_scope_base();
    NplVal closure = npl_make_closure(scope_identity, npl_nil(), 1);
    NplVal marked = make_segment(closure, base, CTX->current_prompts,
                                 npl_cons(npl_cons(key, value), npl_nil()));
    NplVal token = mark_scope_token(saved, saved_marks);
    CTX->current_segment = marked;
    CTX->marks = marked;
    return token;
}

/* Boundary token: the evaluator restores the mark scope of the enclosing
 * continuation boundary (native callback or top-level form) instead of running a
 * cleanup for every tail-mark iteration. */
NplVal npl_mark_scope_save(void)
{
    return npl_cons(CTX->current_segment, CTX->marks);
}

/* A non-tail evaluated call starts a fresh, initially unmarked frame. */
NplVal npl_mark_scope_push(void)
{
    NplVal saved = npl_mark_scope_save();
    npl_gc_root(&saved);
    NplVal closure = npl_make_closure(scope_identity, npl_nil(), 1);
    NplVal frame = make_segment(closure, mark_scope_base(),
                                CTX->current_prompts, npl_nil());
    CTX->current_segment = frame;
    CTX->marks = frame;
    npl_gc_unroot(&saved);
    return saved;
}

/* Bridge an evaluator call to a native CPS procedure using the evaluator's
 * effective frame, while retaining the actual return/cleanup closure. */
static NplVal mark_scope_call(NplVal procedure, int64_t argc, NplVal *argv)
{
    if (argc < 1) npl_primitive_error("eval", "missing continuation", procedure);
    NplVal continuation = argv[argc - 1];
    if (segment_tagged(continuation))
        continuation = npl_segment_closure(continuation);
    argv[argc - 1] = npl_segment_relay(continuation, npl_mark_scope_current());
    npl_tail_request_closure(procedure, argc, argv);
    return npl_nil();
}

static NplVal eval_callback_return(NplVal state, int64_t argc, NplVal *argv)
{
    npl_mark_scope_end(npl_car(state));
    npl_tail_request_closure(npl_cdr(state), argc, argv);
    return npl_nil();
}

/* A native caller (map, a converter, etc.) has no evaluator call boundary.
 * Restore its scope when its callback returns. Tail entries from evaluated
 * code already have a destination and bypass this adapter below. */
static NplVal eval_callback(NplVal procedure, int64_t argc, NplVal *argv)
{
    NplVal k = argv[argc - 1];
    NplVal closure = segment_tagged(k) ? npl_segment_closure(k) : k;
    if (!(npl_is_ptr(closure) && npl_header(closure)->tag == BOX_CLOSURE &&
          ((NplClosure *)npl_header(closure))->function == eval_callback_return)) {
        NplVal state = npl_cons(npl_mark_scope_save(), k);
        NplVal cleanup = npl_make_closure(eval_callback_return, state, -1);
        argv[argc - 1] = npl_segment_relay(cleanup, k);
        /* Do not inherit an outer evaluator mark scope across a prompt
         * boundary; eval_callback_return restores the saved scope on return. */
        if (segment_tagged(CTX->marks) &&
            ((NplContinuationSegment *)npl_header(CTX->marks))->origin_prompt !=
                CTX->current_prompts)
            CTX->marks = segment_tagged(k) ? k : npl_nil();
    }
    npl_tail_request_closure(procedure, argc, argv);
    return npl_nil();
}

NplVal npl_eval_callback(NplVal procedure)
{
    return npl_make_closure(eval_callback, procedure,
                            ((NplClosure *)npl_header(procedure))->arity);
}

NplVal npl_mark_scope_procedure(NplVal procedure)
{
    if (npl_is_ptr(procedure) && npl_header(procedure)->tag == BOX_CLOSURE &&
        ((NplClosure *)npl_header(procedure))->function == eval_callback)
        procedure = ((NplClosure *)npl_header(procedure))->environment;
    return npl_make_closure(mark_scope_call, procedure, -1);
}

NplVal npl_mark_scope_end(NplVal saved)
{
    if (npl_is_ptr(saved) && npl_header(saved)->tag == BOX_PAIR) {
        CTX->current_segment = npl_car(saved);
        CTX->marks = npl_cdr(saved);
    } else {
        CTX->current_segment = saved;
        CTX->marks = npl_nil();
    }
    return npl_unspecified();
}

NplVal npl_graft_make(NplVal procedure, NplVal arguments,
                      NplVal prompt, NplVal target, NplVal splice)
{
    NplContinuationGraft *graft = (NplContinuationGraft *)
        npl_alloc_object(sizeof(NplContinuationGraft));
    graft->header.tag = BOX_CONTINUATION_GRAFT;
    graft->header.flags = 0;
    graft->procedure = procedure;
    graft->arguments = arguments;
    graft->prompt = prompt;
    graft->target = target;
    graft->splice = splice;
    return (NplVal)(uintptr_t)graft | TAG_PTR;
}

NplVal npl_graft_p(NplVal value)
{
    if (!npl_is_ptr(value)) return npl_false();
    return npl_header(value)->tag == BOX_CONTINUATION_GRAFT
               ? npl_true()
               : npl_false();
}

static NplContinuationGraft *require_graft(NplVal value, const char *who)
{
    if (!npl_is_ptr(value) ||
        npl_header(value)->tag != BOX_CONTINUATION_GRAFT)
        npl_primitive_error(who, "not a continuation graft", value);
    return (NplContinuationGraft *)npl_header(value);
}

NplVal npl_graft_procedure(NplVal value)
{
    return require_graft(value, "graft-procedure")->procedure;
}

NplVal npl_graft_arguments(NplVal value)
{
    return require_graft(value, "graft-arguments")->arguments;
}

NplVal npl_graft_prompt(NplVal value)
{
    return require_graft(value, "graft-prompt")->prompt;
}

NplVal npl_graft_target(NplVal value)
{
    return require_graft(value, "graft-target")->target;
}

NplVal npl_graft_splice(NplVal value)
{
    return require_graft(value, "graft-splice")->splice;
}

NplVal npl_continuation_make(NplVal procedure, NplVal kind, NplVal origin,
                             NplVal tag, NplVal prompts, NplVal graft)
{
    NplVal splices = npl_prompt_splices_capture();
    npl_gc_root(&splices);
    NplContinuation *continuation = (NplContinuation *)
        npl_alloc_object(sizeof(NplContinuation));
    continuation->header.tag = BOX_CONTINUATION;
    continuation->header.flags = 0;
    continuation->procedure = procedure;
    continuation->kind = kind;
    continuation->origin = origin;
    continuation->tag = tag;
    continuation->prompts = prompts;
    continuation->graft = graft;
    continuation->segment = npl_mark_scope_current();
    continuation->prompt_splices = splices;
    npl_gc_unroot(&splices);
    return (NplVal)(uintptr_t)continuation | TAG_PTR;
}

static NplContinuation *require_continuation(NplVal value, const char *who)
{
    if (!npl_is_ptr(value) || npl_header(value)->tag != BOX_CONTINUATION)
        npl_primitive_error(who, "not a continuation", value);
    return (NplContinuation *)npl_header(value);
}

NplVal npl_continuation_p(NplVal value)
{
    return npl_is_ptr(value) && npl_header(value)->tag == BOX_CONTINUATION
               ? npl_true()
               : npl_false();
}

NplVal npl_continuation_kind(NplVal value)
{
    return require_continuation(value, "continuation-kind")->kind;
}

NplVal npl_continuation_origin(NplVal value)
{
    return require_continuation(value, "continuation-origin")->origin;
}

NplVal npl_continuation_tag(NplVal value)
{
    return require_continuation(value, "continuation-tag")->tag;
}

NplVal npl_continuation_prompts(NplVal value)
{
    return require_continuation(value, "continuation-prompts")->prompts;
}

NplVal npl_continuation_graft(NplVal value)
{
    return require_continuation(value, "continuation-graft")->graft;
}

NplVal npl_continuation_segment(NplVal value)
{
    return require_continuation(value, "continuation-segment")->segment;
}

NplVal npl_continuation_splices(NplVal value)
{
    return require_continuation(value, "continuation-splices")->prompt_splices;
}
