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

static int segment_error(const char *who, const char *message,
                         NplVal irritant, NplVal *out)
{
    *out = npl_make_error_object_internal("error", who, message, irritant);
    return 1;
}

static int segment_tagged(NplVal value)
{
    return npl_is_boxed(value) &&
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
    return (NplVal)(uintptr_t)segment | TAG_BOXED;
}

NplVal npl_segment_make(NplVal closure)
{
    if (!npl_is_boxed(closure) || npl_header(closure)->tag != BOX_CLOSURE)
        return closure;
    if (npl_is_nil(CTX->current_prompts))
        return closure;
    return make_segment(closure, CTX->current_segment,
                        CTX->current_prompts, npl_nil());
}

NplVal npl_segment_ensure(NplVal closure)
{
    if (!npl_is_boxed(closure) || npl_header(closure)->tag != BOX_CLOSURE)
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

static int require_segment_status(NplVal value, const char *who,
                                  NplContinuationSegment **seg_out,
                                  NplVal *err_out)
{
    if (!segment_tagged(value))
        return segment_error(who, "not a continuation segment", value, err_out);
    *seg_out = (NplContinuationSegment *)npl_header(value);
    return 0;
}

int npl_segment_parent_status(NplVal value, NplVal *out)
{
    NplContinuationSegment *seg = NULL;
    if (require_segment_status(value, "segment-parent", &seg, out) != 0)
        return 1;
    *out = seg->parent;
    return 0;
}

NplVal npl_segment_parent(NplVal value)
{
    NplVal out = npl_nil();
    if (npl_segment_parent_status(value, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_segment_closure_status(NplVal value, NplVal *out)
{
    NplContinuationSegment *seg = NULL;
    if (require_segment_status(value, "segment-closure", &seg, out) != 0)
        return 1;
    *out = seg->closure;
    return 0;
}

NplVal npl_segment_closure(NplVal value)
{
    NplVal out = npl_nil();
    if (npl_segment_closure_status(value, &out) != 0)
        npl_raise_record(out);
    return out;
}

NplVal npl_segment_depth(NplVal value)
{
    uint64_t depth = segment_tagged(value)
        ? ((NplContinuationSegment *)npl_header(value))->depth : 0;
    return npl_fixnum((int64_t)depth);
}

/* ---- continuation marks ---- */

static int mark_key_equal(NplVal left, NplVal right)
{
    return left == right;
}

static int marks_contain(NplVal marks, NplVal key)
{
    while (npl_is_pair(marks)) {
        NplVal entry = npl_car(marks);
        if (mark_key_equal(npl_car(entry), key)) return 1;
        marks = npl_cdr(marks);
    }
    return 0;
}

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

static NplVal make_segment_single_mark(NplVal closure, NplVal parent,
                                       NplVal prompt, NplVal key, NplVal value)
{
    NplVal seg_val = make_segment(closure, parent, prompt, npl_nil());
    NplContinuationSegment *seg = (NplContinuationSegment *)npl_header(seg_val);
    seg->mark_count = 1u;
    seg->mark_keys[0] = key;
    seg->mark_vals[0] = value;
    return seg_val;
}

static NplVal segment_copy_with_mark(NplContinuationSegment *segment,
                                     NplVal key, NplVal value)
{
    uint32_t mc = segment->mark_count;
    if (mc > NPL_SEGMENT_INLINE_MARKS) mc = NPL_SEGMENT_INLINE_MARKS;
    int found = -1;
    for (uint32_t i = 0; i < mc; i++) {
        if (mark_key_equal(segment->mark_keys[i], key)) {
            found = (int)i;
            break;
        }
    }
    NplVal new_overflow = segment->marks;
    int add_overflow = (found < 0 && mc == NPL_SEGMENT_INLINE_MARKS);
    if (add_overflow) {
        npl_gc_root(&key);
        npl_gc_root(&value);
        new_overflow = marks_with(segment->marks, key, value);
        npl_gc_unroot(&value);
        npl_gc_unroot(&key);
    }
    npl_gc_root(&new_overflow);
    NplVal copy_value = make_segment(segment->closure, segment->parent,
                                     segment->origin_prompt, new_overflow);
    npl_gc_unroot(&new_overflow);
    NplContinuationSegment *copy =
        (NplContinuationSegment *)npl_header(copy_value);
    copy->id = segment->id;
    copy->mark_count = mc;
    for (uint32_t i = 0; i < mc; i++) {
        copy->mark_keys[i] = segment->mark_keys[i];
        copy->mark_vals[i] = segment->mark_vals[i];
    }
    if (found >= 0) {
        copy->mark_vals[found] = value;
    } else if (!add_overflow) {
        copy->mark_keys[mc] = key;
        copy->mark_vals[mc] = value;
        copy->mark_count = mc + 1u;
    }
    return copy_value;
}

static NplVal segment_copy_marks(NplContinuationSegment *segment, NplVal marks)
{
    NplVal copy_value = make_segment(segment->closure, segment->parent,
                                     segment->origin_prompt, marks);
    NplContinuationSegment *copy =
        (NplContinuationSegment *)npl_header(copy_value);
    copy->id = segment->id;
    uint32_t mc = segment->mark_count;
    if (mc > NPL_SEGMENT_INLINE_MARKS) mc = NPL_SEGMENT_INLINE_MARKS;
    copy->mark_count = mc;
    for (uint32_t i = 0; i < mc; i++) {
        copy->mark_keys[i] = segment->mark_keys[i];
        copy->mark_vals[i] = segment->mark_vals[i];
    }
    return copy_value;
}

NplVal npl_segment_mark(NplVal continuation, NplVal key, NplVal value)
{
    NplVal marked;
    if (segment_tagged(continuation)) {
        NplContinuationSegment *segment =
            (NplContinuationSegment *)npl_header(continuation);
        marked = segment_copy_with_mark(segment, key, value);
    } else {
        marked = make_segment_single_mark(continuation, CTX->current_segment,
                                          CTX->current_prompts, key, value);
    }
    CTX->current_segment = marked;
    return marked;
}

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

int npl_segment_marks_status(NplVal value, NplVal *out)
{
    NplContinuationSegment *seg = NULL;
    if (require_segment_status(value, "segment-marks", &seg, out) != 0)
        return 1;
    uint32_t mc = seg->mark_count;
    if (mc > NPL_SEGMENT_INLINE_MARKS) mc = NPL_SEGMENT_INLINE_MARKS;
    if (mc == 0) {
        *out = seg->marks;
        return 0;
    }
    NplVal list = seg->marks;
    npl_gc_root(&value);
    npl_gc_root(&list);
    for (uint32_t i = 0; i < mc; i++) {
        seg = (NplContinuationSegment *)npl_header(value);
        NplVal pair = npl_cons(seg->mark_keys[i], seg->mark_vals[i]);
        list = npl_cons(pair, list);
    }
    npl_gc_unroot(&list);
    npl_gc_unroot(&value);
    *out = list;
    return 0;
}

NplVal npl_segment_marks(NplVal value)
{
    NplVal out = npl_nil();
    if (npl_segment_marks_status(value, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_segment_id_status(NplVal value, NplVal *out)
{
    NplContinuationSegment *seg = NULL;
    if (require_segment_status(value, "segment-id", &seg, out) != 0)
        return 1;
    *out = npl_fixnum((int64_t)seg->id);
    return 0;
}

NplVal npl_segment_id(NplVal value)
{
    NplVal out = npl_nil();
    if (npl_segment_id_status(value, &out) != 0)
        npl_raise_record(out);
    return out;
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
        marked = segment_copy_with_mark(segment, key, value);
    } else {
        NplVal closure = npl_make_closure(scope_identity, npl_nil(), 1);
        marked = make_segment_single_mark(closure, base, CTX->current_prompts,
                                          key, value);
    }
    NplVal token = mark_scope_token(saved, saved_marks);
    CTX->current_segment = marked;
    CTX->marks = marked;
    return token;
}

NplVal npl_mark_scope_begin_frame(NplVal key, NplVal value)
{
    NplVal saved = CTX->current_segment;
    NplVal saved_marks = CTX->marks;
    NplVal base = mark_scope_base();
    NplVal closure = npl_make_closure(scope_identity, npl_nil(), 1);
    NplVal marked = make_segment_single_mark(closure, base, CTX->current_prompts,
                                             key, value);
    NplVal token = mark_scope_token(saved, saved_marks);
    CTX->current_segment = marked;
    CTX->marks = marked;
    return token;
}

NplVal npl_mark_scope_save(void)
{
    return npl_cons(CTX->current_segment, CTX->marks);
}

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
    if (argc < 1) {
        NplVal err = npl_make_error_object_internal(
            "error", "eval", "missing continuation", procedure);
        if (CTX->tail_context != NULL) {
            npl_raise(err, npl_nil(), 0);
            return npl_nil();
        }
        npl_raise_record(err);
        return npl_nil();
    }
    NplVal continuation = argv[argc - 1];
    if (segment_tagged(continuation))
        continuation = ((NplContinuationSegment *)npl_header(continuation))->closure;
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

static NplVal eval_callback(NplVal procedure, int64_t argc, NplVal *argv)
{
    NplVal k = argv[argc - 1];
    NplVal closure = segment_tagged(k)
        ? ((NplContinuationSegment *)npl_header(k))->closure : k;
    if (!(npl_is_boxed(closure) && npl_header(closure)->tag == BOX_CLOSURE &&
          ((NplClosure *)npl_header(closure))->function == eval_callback_return)) {
        NplVal state = npl_cons(npl_mark_scope_save(), k);
        NplVal cleanup = npl_make_closure(eval_callback_return, state, -1);
        argv[argc - 1] = npl_segment_relay(cleanup, k);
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
    if (npl_is_boxed(procedure) && npl_header(procedure)->tag == BOX_CLOSURE &&
        ((NplClosure *)npl_header(procedure))->function == eval_callback)
        procedure = ((NplClosure *)npl_header(procedure))->environment;
    return npl_make_closure(mark_scope_call, procedure, -1);
}

NplVal npl_mark_scope_end(NplVal saved)
{
    if (npl_is_pair(saved)) {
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
    return (NplVal)(uintptr_t)graft | TAG_BOXED;
}

NplVal npl_graft_p(NplVal value)
{
    if (!npl_is_boxed(value)) return npl_false();
    return npl_header(value)->tag == BOX_CONTINUATION_GRAFT
               ? npl_true()
               : npl_false();
}

static int require_graft_status(NplVal value, const char *who,
                                NplContinuationGraft **graft_out,
                                NplVal *err_out)
{
    if (!npl_is_boxed(value) ||
        npl_header(value)->tag != BOX_CONTINUATION_GRAFT)
        return segment_error(who, "not a continuation graft", value, err_out);
    *graft_out = (NplContinuationGraft *)npl_header(value);
    return 0;
}

int npl_graft_procedure_status(NplVal value, NplVal *out)
{
    NplContinuationGraft *g = NULL;
    if (require_graft_status(value, "graft-procedure", &g, out) != 0) return 1;
    *out = g->procedure;
    return 0;
}

NplVal npl_graft_procedure(NplVal value)
{
    NplVal out = npl_nil();
    if (npl_graft_procedure_status(value, &out) != 0) npl_raise_record(out);
    return out;
}

int npl_graft_arguments_status(NplVal value, NplVal *out)
{
    NplContinuationGraft *g = NULL;
    if (require_graft_status(value, "graft-arguments", &g, out) != 0) return 1;
    *out = g->arguments;
    return 0;
}

NplVal npl_graft_arguments(NplVal value)
{
    NplVal out = npl_nil();
    if (npl_graft_arguments_status(value, &out) != 0) npl_raise_record(out);
    return out;
}

int npl_graft_prompt_status(NplVal value, NplVal *out)
{
    NplContinuationGraft *g = NULL;
    if (require_graft_status(value, "graft-prompt", &g, out) != 0) return 1;
    *out = g->prompt;
    return 0;
}

NplVal npl_graft_prompt(NplVal value)
{
    NplVal out = npl_nil();
    if (npl_graft_prompt_status(value, &out) != 0) npl_raise_record(out);
    return out;
}

int npl_graft_target_status(NplVal value, NplVal *out)
{
    NplContinuationGraft *g = NULL;
    if (require_graft_status(value, "graft-target", &g, out) != 0) return 1;
    *out = g->target;
    return 0;
}

NplVal npl_graft_target(NplVal value)
{
    NplVal out = npl_nil();
    if (npl_graft_target_status(value, &out) != 0) npl_raise_record(out);
    return out;
}

int npl_graft_splice_status(NplVal value, NplVal *out)
{
    NplContinuationGraft *g = NULL;
    if (require_graft_status(value, "graft-splice", &g, out) != 0) return 1;
    *out = g->splice;
    return 0;
}

NplVal npl_graft_splice(NplVal value)
{
    NplVal out = npl_nil();
    if (npl_graft_splice_status(value, &out) != 0) npl_raise_record(out);
    return out;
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
    return (NplVal)(uintptr_t)continuation | TAG_BOXED;
}

static int require_continuation_status(NplVal value, const char *who,
                                       NplContinuation **cont_out,
                                       NplVal *err_out)
{
    if (!npl_is_boxed(value) || npl_header(value)->tag != BOX_CONTINUATION)
        return segment_error(who, "not a continuation", value, err_out);
    *cont_out = (NplContinuation *)npl_header(value);
    return 0;
}

NplVal npl_continuation_p(NplVal value)
{
    return npl_is_boxed(value) && npl_header(value)->tag == BOX_CONTINUATION
               ? npl_true()
               : npl_false();
}

int npl_continuation_kind_status(NplVal value, NplVal *out)
{
    NplContinuation *c = NULL;
    if (require_continuation_status(value, "continuation-kind", &c, out) != 0)
        return 1;
    *out = c->kind;
    return 0;
}

NplVal npl_continuation_kind(NplVal value)
{
    NplVal out = npl_nil();
    if (npl_continuation_kind_status(value, &out) != 0) npl_raise_record(out);
    return out;
}

int npl_continuation_origin_status(NplVal value, NplVal *out)
{
    NplContinuation *c = NULL;
    if (require_continuation_status(value, "continuation-origin", &c, out) != 0)
        return 1;
    *out = c->origin;
    return 0;
}

NplVal npl_continuation_origin(NplVal value)
{
    NplVal out = npl_nil();
    if (npl_continuation_origin_status(value, &out) != 0) npl_raise_record(out);
    return out;
}

int npl_continuation_tag_status(NplVal value, NplVal *out)
{
    NplContinuation *c = NULL;
    if (require_continuation_status(value, "continuation-tag", &c, out) != 0)
        return 1;
    *out = c->tag;
    return 0;
}

NplVal npl_continuation_tag(NplVal value)
{
    NplVal out = npl_nil();
    if (npl_continuation_tag_status(value, &out) != 0) npl_raise_record(out);
    return out;
}

int npl_continuation_prompts_status(NplVal value, NplVal *out)
{
    NplContinuation *c = NULL;
    if (require_continuation_status(value, "continuation-prompts", &c, out) != 0)
        return 1;
    *out = c->prompts;
    return 0;
}

NplVal npl_continuation_prompts(NplVal value)
{
    NplVal out = npl_nil();
    if (npl_continuation_prompts_status(value, &out) != 0) npl_raise_record(out);
    return out;
}

int npl_continuation_graft_status(NplVal value, NplVal *out)
{
    NplContinuation *c = NULL;
    if (require_continuation_status(value, "continuation-graft", &c, out) != 0)
        return 1;
    *out = c->graft;
    return 0;
}

NplVal npl_continuation_graft(NplVal value)
{
    NplVal out = npl_nil();
    if (npl_continuation_graft_status(value, &out) != 0) npl_raise_record(out);
    return out;
}

int npl_continuation_segment_status(NplVal value, NplVal *out)
{
    NplContinuation *c = NULL;
    if (require_continuation_status(value, "continuation-segment", &c, out) != 0)
        return 1;
    *out = c->segment;
    return 0;
}

NplVal npl_continuation_segment(NplVal value)
{
    NplVal out = npl_nil();
    if (npl_continuation_segment_status(value, &out) != 0) npl_raise_record(out);
    return out;
}

int npl_continuation_splices_status(NplVal value, NplVal *out)
{
    NplContinuation *c = NULL;
    if (require_continuation_status(value, "continuation-splices", &c, out) != 0)
        return 1;
    *out = c->prompt_splices;
    return 0;
}

NplVal npl_continuation_splices(NplVal value)
{
    NplVal out = npl_nil();
    if (npl_continuation_splices_status(value, &out) != 0) npl_raise_record(out);
    return out;
}
