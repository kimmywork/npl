/*
 * dynamic-context.c — SRFI 18 captured dynamic environments and the wind
 * transfer. Split from control.c (which keeps the dynamic-state primitives)
 * so the per-extent environment machinery has one clear home.
 *
 * A call/cc continuation captures a heap NplDynamicContext (wind, handler,
 * parameters, and the source thread's initial handler frame). On invocation,
 * possibly on another thread, npl_wind_transfer reinstates that environment
 * on the *invoking* thread: every dynamic-wind before/after thunk runs with
 * the handler and parameter chain of its own extent, and the target context
 * is installed at completion. Parameter bindings are always thread-owned:
 * a per-thread extent mapping lets the same continuation be re-entered while
 * preserving in-place parameter mutations, and lets a cross-thread first
 * entry clone the source chain under the invoking thread's ownership.
 */
#define _POSIX_C_SOURCE 200809L

#include "npl.h"
#include "thread.h"
#include "thread-sched.h"
#include "parameter-localize.h"
#include <stdio.h>
#include <stdlib.h>

#define CTX npl_ctx()

static NplVal boxed(void *header)
{
    return (NplVal)(uintptr_t)header | TAG_PTR;
}

static NplVector *require_parameter_vector(NplVal value)
{
    if (!npl_is_ptr(value) || npl_header(value)->tag != BOX_VECTOR) {
        fprintf(stderr, "parameterize: invalid binding vectors\n");
        exit(1);
    }
    return (NplVector *)npl_header(value);
}

/* ---- per-logical-thread extent state ----
 *
 * The compiler's frames vector is an opaque extent key. Its first slot
 * holds (owner-id local baseline parameterization outer changes owner) entries.
 * Captured wind frames/closures keep this key alive; completed uncaptured
 * extents are collectible. Entries are published atomically, and only their
 * logical owner updates local state. No thread-rooted history is retained. */

/* Trace the owner object for lifetime/pruning, separately from its stable
 * lookup id. The primordial thread can acquire its heap object lazily. */
static NplVal extent_owner(void)
{
    if (CTX->logical_thread) return boxed(CTX->logical_thread);
    NplVal thread = CTX->current_thread_object;
    if (npl_is_ptr(thread) && npl_header(thread)->tag == BOX_THREAD)
        return thread;
    return npl_fixnum((int64_t)npl_binding_owner());
}

static int extent_owner_dead(NplVal owner)
{
    if (npl_is_ptr(owner) && npl_header(owner)->tag == BOX_THREAD) {
        return __atomic_load_n(&((NplThread *)npl_header(owner))->state,
                               __ATOMIC_ACQUIRE) == NPL_THREAD_TERMINATED;
    }
    if (npl_is_ptr(owner) && npl_header(owner)->tag == BOX_VIRTUAL_THREAD) {
        return ((NplVirtualThread *)npl_header(owner))->state == NPL_VTHREAD_TERMINATED;
    }
    return 0;
}

/* Called only during stop-the-world marking, without allocation. Unlink
 * terminated owners before tracing their local state. */
void npl_parameter_extents_prune(NplHeader *header)
{
    if (header->tag != BOX_VECTOR ||
        !(header->flags & NPL_FLAG_PARAMETER_EXTENT)) return;
    NplVector *frames = (NplVector *)header;
    NplVal first = frames->data[0];
    if (npl_is_ptr(first) && npl_header(first)->tag == BOX_VECTOR) {
        if (extent_owner_dead(((NplVector *)npl_header(first))->data[6]))
            frames->data[0] = npl_false();
        return;
    }
    NplVal *link = &frames->data[0];
    while (npl_is_ptr(*link) && npl_header(*link)->tag == BOX_PAIR) {
        NplPair *node = npl_pair_ptr(*link);
        NplVal owner = ((NplVector *)npl_header(node->car))->data[6];
        if (extent_owner_dead(owner)) *link = node->cdr;
        else link = &node->cdr;
    }
    if (npl_is_ptr(frames->data[0]) && npl_header(frames->data[0])->tag == BOX_PAIR) {
        NplPair *head = npl_pair_ptr(frames->data[0]);
        if (npl_is_nil(head->cdr))
            frames->data[0] = head->car;
    }
}

static NplVal extent_lookup(NplVal key)
{
    NplVector *frames = require_parameter_vector(key);
    if (!frames->length) return npl_nil();
    NplVal owner = npl_fixnum((int64_t)npl_binding_owner());
    NplVal rest = (NplVal)__atomic_load_n(&frames->data[0], __ATOMIC_ACQUIRE);
    if (npl_is_ptr(rest) && npl_header(rest)->tag == BOX_VECTOR) {
        return ((NplVector *)npl_header(rest))->data[0] == owner
                   ? rest
                   : npl_nil();
    }
    for (; npl_is_ptr(rest) && npl_header(rest)->tag == BOX_PAIR;
         rest = npl_cdr(rest)) {
        NplVal entry = npl_car(rest);
        if (((NplVector *)npl_header(entry))->data[0] == owner) return entry;
    }
    return npl_nil();
}

static NplVal extent_field(NplVal entry, int index)
{
    return ((NplVector *)npl_header(entry))->data[index];
}

static void extent_set_field(NplVal entry, int index, NplVal value)
{
    NplVector *vec = (NplVector *)npl_header(entry);
    vec->data[index] = value;
    npl_gc_write_barrier(vec, value);
}

static NplVal extent_local(NplVal entry) { return extent_field(entry, 1); }
static NplVal extent_baseline(NplVal entry) { return extent_field(entry, 2); }
static NplVal extent_parameterization(NplVal entry)
{
    return extent_field(entry, 3);
}
static NplVal extent_outer(NplVal entry) { return extent_field(entry, 4); }
static NplVal extent_thread_changes(NplVal entry)
{
    return extent_field(entry, 5);
}

static void extent_register(NplVal key, NplVal local, NplVal baseline,
                            NplVal parameterization, NplVal outer,
                            NplVal thread_changes)
{
    NplVal fields[7] = {
        npl_fixnum((int64_t)npl_binding_owner()),
        local, baseline, parameterization, outer, thread_changes,
        extent_owner()
    };
    NplVal entry = npl_make_vector(7, fields);
    npl_gc_root(&entry);
    NplVector *frames = require_parameter_vector(key);
    __atomic_fetch_or(&frames->header.flags, NPL_FLAG_PARAMETER_EXTENT,
                      __ATOMIC_RELAXED);
    NplVal expected = (NplVal)__atomic_load_n(
        &frames->data[0], __ATOMIC_ACQUIRE);
    /* Single-owner fast path: store entry vector directly without consing. */
    if (npl_is_false(expected)) {
        if (__atomic_compare_exchange_n(
                &frames->data[0], &expected, entry, 0,
                __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE)) {
            npl_gc_write_barrier_atomic(frames, entry);
            npl_gc_unroot(&entry);
            return;
        }
    }
    for (;;) {
        NplVal tail = npl_is_false(expected) ? npl_nil()
                      : (npl_is_ptr(expected) && npl_header(expected)->tag == BOX_VECTOR)
                            ? npl_cons(expected, npl_nil())
                            : expected;
        npl_gc_root(&tail);
        NplVal list = npl_cons(entry, tail);
        npl_gc_root(&list);
        int installed = __atomic_compare_exchange_n(
            &frames->data[0], &expected, list, 0,
            __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE);
        if (installed) npl_gc_write_barrier_atomic(frames, list);
        npl_gc_unroot(&list);
        npl_gc_unroot(&tail);
        if (installed) break;
    }
    npl_gc_unroot(&entry);
}

static void thread_changes_install(NplVal changes, int use_new)
{
    for (NplVal rest = changes; !npl_is_nil(rest); rest = npl_cdr(rest)) {
        NplVal change = npl_car(rest);
        NplVal parameter = npl_car(change);
        NplVal cell = use_new ? npl_car(npl_cdr(npl_cdr(change)))
                              : npl_car(npl_cdr(change));
        (void)npl_thread_cell_install(parameter, cell);
    }
}

static void extent_install(NplVal entry, int use_new)
{
    CTX->current_parameters =
        use_new ? extent_local(entry) : extent_baseline(entry);
    NplVal parameterization =
        use_new ? extent_parameterization(entry) : extent_outer(entry);
    CTX->current_parameterization = parameterization;
    CTX->parameter_cells = npl_parameterization_cells(parameterization);
    thread_changes_install(extent_thread_changes(entry), use_new);
}

/* Legacy chain cloning and localization live in parameter-localize.c. */

/* A continuation may be re-entered on the same destination thread after its
 * localized parameter bindings have been mutated. Seed the next transfer's
 * cache from those existing extent mappings so source bindings resolve to
 * the same destination nodes. The wind frames retain the source extent key
 * and source chain needed to pair each binding with its localized copy. */
static void seed_extent_cache(NplVal target, NplVal *cache)
{
    for (NplVal frame_value = target; !npl_is_nil(frame_value);) {
        NplWindFrame *frame =
            require_wind_frame(frame_value, "continuation");
        NplVal key = frame->extent_key;
        if (!npl_is_nil(key)) {
            NplVal entry = extent_lookup(key);
            if (!npl_is_nil(entry)) {
                NplVal source = frame->parameters;
                NplVal local = extent_local(entry);
                uint32_t count = ((NplParameterization *)
                    npl_header(frame->parameterization))->legacy_count;
                for (uint32_t i = 0; i < count &&
                     npl_is_ptr(source) &&
                     npl_header(source)->tag == BOX_PARAMETER_BINDING &&
                     npl_is_ptr(local) &&
                     npl_header(local)->tag == BOX_PARAMETER_BINDING; i++) {
                    if (npl_is_nil(npl_parameter_cache_find(*cache, source)))
                        npl_parameter_cache_put(cache, NULL, source, local);
                    source = ((NplParameterBinding *)
                        npl_header(source))->parent;
                    local = ((NplParameterBinding *)
                        npl_header(local))->parent;
                }
            }
        }
        frame_value = frame->parent;
    }
}

/* User handler frames are kept by identity: npl_handler_pop validates
 * current_handler == frame, so rebuilding frames would break re-entry. The
 * source thread's initial handler frame is resolved at raise time against
 * the invoking thread's own initial handler (see npl_raise in control.c). */
static NplVal localize_handler(NplVal source)
{
    return source;
}

static NplVal find_initial_handler(NplVal chain)
{
    for (NplVal rest = chain;
         npl_is_ptr(rest) &&
         npl_header(rest)->tag == BOX_HANDLER_FRAME;
         rest = ((NplHandlerFrame *)npl_header(rest))->parent) {
        if (npl_header(rest)->flags & NPL_FLAG_INITIAL_HANDLER)
            return rest;
    }
    return npl_nil();
}

NplVal npl_capture_dynamic_context(void)
{
    NplDynamicContext *context = (NplDynamicContext *)
        npl_alloc_object(sizeof(NplDynamicContext));
    context->header.tag = BOX_DYNAMIC_CONTEXT;
    context->header.flags = 0;
    context->wind = CTX->current_wind;
    context->handler = CTX->current_handler;
    context->parameters = CTX->current_parameters;
    context->parameter_cells = CTX->parameter_cells;
    context->prompts = CTX->current_prompts;
    context->prompt_overrides = CTX->prompt_overrides;
    context->prompt_splices = CTX->prompt_splices;
    context->parameterization = CTX->current_parameterization;
    context->segment = npl_mark_scope_current();
    context->marks = CTX->marks;
    context->source_initial_handler =
        find_initial_handler(CTX->current_handler);
    return boxed(context);
}

/* ---- parameterize primitives (moved from control.c) ---- */

NplVal npl_parameters_enter(NplVal parameters_value, NplVal values_value,
                            NplVal frames_value)
{
    NplVector *parameters = require_parameter_vector(parameters_value);
    NplVector *values = require_parameter_vector(values_value);
    NplVector *frames = require_parameter_vector(frames_value);
    if (parameters->length != values->length ||
        parameters->length != frames->length) {
        fprintf(stderr, "parameterize: inconsistent binding vectors\n");
        exit(1);
    }
    if (!parameters->length) return npl_nil();
    /* npl_wind_push runs in the before thunk's continuation (control.scm);
 * publish the extent key for it. A transfer never pushes a frame and
 * discards this at the start of its next step. */
    CTX->pending_extent_key = frames_value;

    NplVal entry = extent_lookup(frames_value);
    if (!npl_is_nil(entry)) {
        /* Re-entry, or a transfer that already localized this extent: reuse
 * the extent's chain, parameterization and thread cells so in-place
 * mutations survive. */
        extent_install(entry, 1);
        return npl_nil();
    }

    NplVal outer = npl_parameterization_current();
    NplVal cells = npl_nil();
    NplVal baseline = CTX->current_parameters;
    NplVal local = baseline;
    uint32_t legacy_count = 0;
    NplVal thread_parameters = npl_nil();
    NplVal thread_cells = npl_nil();
    NplVal thread_changes = npl_nil();
    npl_gc_root(&local);
    npl_gc_root(&cells);
    npl_gc_root(&thread_parameters);
    npl_gc_root(&thread_cells);
    npl_gc_root(&thread_changes);
    for (uint32_t i = 0; i < parameters->length; i++) {
        NplParameter *parameter =
            require_parameter(parameters->data[i], "parameterize");
        if (parameter->kind == NPL_PARAMETER_ORDINARY) {
            NplVal cell = npl_parameter_cell_new(values->data[i]);
            npl_gc_root(&cell);
            cells = npl_parameter_cells_push(cells, parameters->data[i], cell);
            npl_gc_unroot(&cell);
        } else if (parameter->kind == NPL_PARAMETER_THREAD) {
            NplVal old_cell =
                npl_thread_cell_ref(parameters->data[i], parameter->value);
            NplVal new_cell = npl_parameter_cell_new(values->data[i]);
            npl_gc_root(&old_cell);
            npl_gc_root(&new_cell);
            NplVal change = npl_cons(
                parameters->data[i],
                npl_cons(old_cell, npl_cons(new_cell, npl_nil())));
            thread_changes = npl_cons(change, thread_changes);
            thread_parameters =
                npl_cons(parameters->data[i], thread_parameters);
            thread_cells = npl_cons(
                npl_cons(parameters->data[i], new_cell), thread_cells);
            npl_gc_unroot(&new_cell);
            npl_gc_unroot(&old_cell);
        } else {
            NplVal cell = npl_parameter_cell_new(values->data[i]);
            npl_gc_root(&cell);
            NplParameterBinding *binding = (NplParameterBinding *)
                npl_alloc_object(sizeof(NplParameterBinding));
            binding->header.tag = BOX_PARAMETER_BINDING;
            binding->header.flags = 0;
            binding->parent = local;
            binding->parameter = parameters->data[i];
            binding->cell = cell;
            binding->owner = npl_binding_owner();
            local = boxed(binding);
            npl_gc_unroot(&cell);
            legacy_count++;
        }
    }
    NplVal parameterization =
        npl_parameterization_make(local, cells, outer, 0);
    npl_gc_root(&parameterization);
    NplParameterization *record =
        (NplParameterization *)npl_header(parameterization);
    record->legacy_count = legacy_count;
    record->thread_parameters = thread_parameters;
    record->thread_cells = thread_cells;
    npl_gc_write_barrier(record, thread_parameters);
    npl_gc_write_barrier(record, thread_cells);
    CTX->current_parameters = local;
    CTX->current_parameterization = parameterization;
    CTX->parameter_cells = cells;
    thread_changes_install(thread_changes, 1);
    extent_register(frames_value, local, baseline, parameterization, outer,
                    thread_changes);
    npl_gc_unroot(&parameterization);
    npl_gc_unroot(&thread_changes);
    npl_gc_unroot(&thread_cells);
    npl_gc_unroot(&thread_parameters);
    npl_gc_unroot(&cells);
    npl_gc_unroot(&local);
    return npl_nil();
}

NplVal npl_parameters_leave(NplVal frames_value)
{
    (void)require_parameter_vector(frames_value);
    NplVal entry = extent_lookup(frames_value);
    if (!npl_is_nil(entry)) extent_install(entry, 0);
    /* No mapping means the environment was installed by a wind transfer,
 * which already restored the enclosing environment for this step. */
    return npl_nil();
}

/* ---- wind transfer (moved from control.c, extended for SRFI 18) ---- */

static uint32_t wind_depth(NplVal value)
{
    uint32_t depth = 0;
    while (!npl_is_nil(value)) {
        value = require_wind_frame(value, "continuation")->parent;
        if (depth == UINT32_MAX) npl_runtime_oom_internal();
        depth++;
    }
    return depth;
}

static NplVal wind_parent(NplVal value)
{
    return require_wind_frame(value, "continuation")->parent;
}

static NplVal wind_common_ancestor(NplVal source, NplVal target)
{
    uint32_t source_depth = wind_depth(source);
    uint32_t target_depth = wind_depth(target);
    while (source_depth > target_depth) {
        source = wind_parent(source);
        source_depth--;
    }
    while (target_depth > source_depth) {
        target = wind_parent(target);
        target_depth--;
    }
    while (source != target) {
        source = wind_parent(source);
        target = wind_parent(target);
    }
    return source;
}

static NplVal wind_transition_resume(NplVal environment, int64_t argc,
                                     NplVal *argv);

/* Install the dynamic environment of one extent before running its thunk
 * (SRFI 18: each before/after thunk runs in the environment in effect when
 * the corresponding dynamic-wind was executed). Legacy transfers have no
 * captured context and keep the old behaviour. */
static void install_frame_environment(NplWindTransition *transition,
                                      NplWindFrame *frame)
{
    if (npl_is_nil(transition->context)) return;
    CTX->current_handler = frame->handler;
    /* a before/after thunk runs in the extent's own prompt and
 * segment environment. Without this an outer after thunk still sees a
 * prompt that the transfer has already left. */
    CTX->current_prompts = frame->prompts;
    CTX->prompt_splices = frame->prompt_splices;
    CTX->current_parameterization = frame->parameterization;
    CTX->parameter_cells = npl_parameterization_cells(frame->parameterization);
    CTX->current_segment = frame->segment;
    CTX->marks = frame->marks;
    NplVal key = frame->extent_key;
    uint32_t count = 0;
    if (!npl_is_nil(key))
        count = ((NplParameterization *)
            npl_header(frame->parameterization))->legacy_count;

    NplVal entry = npl_is_nil(key) ? npl_nil() : extent_lookup(key);
    /* Same-owner call-with-parameterization re-entry: reinstall the
 * snapshot's thread-parameter cells even without an extent key. */
    if (npl_is_nil(key) &&
        npl_is_ptr(frame->parameterization) &&
        npl_header(frame->parameterization)->tag == BOX_PARAMETERIZATION) {
        NplParameterization *parameterization =
            (NplParameterization *)npl_header(frame->parameterization);
        (void)npl_parameterization_restore_thread_cells(parameterization, 0);
    }

    NplVal baseline;
    /* Reuse the transfer's (src . copy) cache: a binding shared with the
 * destination chain must stay the SAME node, so a parameter-set! in this
 * before/after thunk is visible to the continuation body. */
    NplVal local = npl_parameter_localize_chain(
        frame->parameters, &transition->cache, transition, 0, 0,
        count, &baseline);
    CTX->current_parameters = local;
    if (npl_is_nil(key)) return;
    if (!npl_is_nil(entry)) {
        /* The cache may have reparented these nodes. Keep this extent's
 * topology consistent while retaining its existing mutable cells. */
        extent_set_field(entry, 1, local);
        extent_set_field(entry, 2, baseline);
        extent_install(entry, 1);
        return;
    }

    /* First entry on this thread for a captured parameterize extent. The
 * extent's ordinary cells are shared from the source parameterization,
 * while thread parameters use this thread's current cell: a foreign
 * continuation must not replace the invoking logical thread's local
 * value. The old and new cell are therefore the same here. */
    NplVal parameterization = frame->parameterization;
    NplVal outer = CTX->current_parameterization;
    NplVal thread_changes = npl_nil();
    npl_gc_root(&thread_changes);
    if (npl_is_ptr(parameterization) &&
        npl_header(parameterization)->tag == BOX_PARAMETERIZATION) {
        NplParameterization *record =
            (NplParameterization *)npl_header(parameterization);
        outer = record->previous;
        for (NplVal rest = record->thread_parameters; !npl_is_nil(rest);
             rest = npl_cdr(rest)) {
            NplVal parameter = npl_car(rest);
            NplVal cell = npl_thread_cell_ref(
                parameter, require_parameter(parameter, "parameterize")->value);
            NplVal change = npl_cons(
                parameter, npl_cons(cell, npl_cons(cell, npl_nil())));
            thread_changes = npl_cons(change, thread_changes);
        }
    }
    extent_register(key, local, baseline, parameterization, outer,
                    thread_changes);
    npl_gc_unroot(&thread_changes);
    extent_install(extent_lookup(key), 1);
}

/* A composable graft carries the invoking continuation's prompt chain. It is
 * installed after the captured environment has been reinstated, so the
 * captured prefix continues into the caller's prompts without replacing the
 * captured winds/parameters/handlers. */
static void install_graft_splice(NplVal value)
{
    if (npl_is_false(npl_graft_p(value))) return;
    NplVal splice = npl_graft_splice(value);
    if (npl_is_false(splice)) return;
    npl_prompt_install_splice(npl_graft_prompt(value), splice);
}

static void schedule_wind_transition(NplVal transition_value)
{
    NplWindTransition *transition =
        (NplWindTransition *)npl_header(transition_value);
    /* A before thunk may publish a pending extent key; a transfer never
 * pushes a wind frame, so discard anything left from the last step. */
    CTX->pending_extent_key = npl_nil();

    if (!npl_is_nil(transition->entering)) {
        CTX->current_wind = transition->entering;
        transition->entering = npl_nil();
    }

    NplVal thunk = npl_nil();
    if (transition->exit_index < transition->exit_count) {
        NplVal frame_value = transition->frames[transition->exit_index++];
        NplWindFrame *frame = require_wind_frame(frame_value, "continuation");
        install_frame_environment(transition, frame);
        CTX->current_wind = frame->parent;
        thunk = frame->after;
    } else if (transition->entry_index < transition->entry_count) {
        CTX->current_handler = transition->target_handler;
        uint32_t reverse = transition->entry_count -
                           transition->entry_index - 1;
        NplVal frame_value =
            transition->frames[transition->exit_count + reverse];
        NplWindFrame *frame = require_wind_frame(frame_value, "continuation");
        transition->entry_index++;
        transition->entering = frame_value;
        npl_gc_write_barrier(transition, frame_value);
        install_frame_environment(transition, frame);
        thunk = frame->before;
    } else {
        CTX->current_wind = transition->target;
        CTX->current_handler = transition->target_handler;
        if (!npl_is_nil(transition->context)) {
            CTX->current_parameters = transition->target_parameters;
            CTX->current_prompts = transition->target_prompts;
            CTX->prompt_overrides = transition->target_prompt_overrides;
            CTX->current_segment = transition->target_segment;
            CTX->marks = transition->target_marks;
            CTX->prompt_splices = transition->target_prompt_splices;
            CTX->current_parameterization =
                transition->target_parameterization;
            NplVal cells =
                npl_parameterization_cells(transition->target_parameterization);
            if (npl_is_nil(cells) && npl_is_ptr(transition->context) &&
                npl_header(transition->context)->tag == BOX_DYNAMIC_CONTEXT)
                cells = ((NplDynamicContext *)
                             npl_header(transition->context))->parameter_cells;
            CTX->parameter_cells = cells;
        }
        install_graft_splice(transition->value);
        NplVal argument = transition->value;
        npl_tail_request_closure(transition->continuation, 1, &argument);
        return;
    }

    NplVal resume = npl_segment_ensure(npl_make_closure(
        wind_transition_resume, transition_value, 1));
    npl_tail_request_closure(thunk, 1, &resume);
}

static NplVal wind_transition_resume(NplVal environment, int64_t argc,
                                     NplVal *argv)
{
    (void)argv;
    if (argc != 1 || !npl_is_ptr(environment) ||
        npl_header(environment)->tag != BOX_WIND_TRANSITION) {
        fprintf(stderr, "dynamic-wind: invalid transition callback\n");
        exit(1);
    }
    schedule_wind_transition(environment);
    return npl_nil();
}

static NplVal make_transition(NplVal target, NplVal target_handler,
                              NplVal continuation, NplVal value,
                              NplVal context, NplVal target_parameters,
                              NplVal target_prompts,
                              NplVal target_prompt_overrides,
                              NplVal target_prompt_splices,
                              NplVal target_parameterization,
                              NplVal target_segment, NplVal target_marks,
                              NplVal cache)
{
    NplVal common = wind_common_ancestor(CTX->current_wind, target);
    uint32_t exit_count = 0;
    for (NplVal frame = CTX->current_wind; frame != common;
         frame = wind_parent(frame))
        exit_count++;
    uint32_t entry_count = 0;
    for (NplVal frame = target; frame != common;
         frame = wind_parent(frame))
        entry_count++;

    size_t total = (size_t)exit_count + entry_count;
    NplWindTransition *transition = (NplWindTransition *)npl_alloc_object(
        sizeof(NplWindTransition) + total * sizeof(NplVal));
    transition->header.tag = BOX_WIND_TRANSITION;
    transition->header.flags = 0;
    transition->exit_count = exit_count;
    transition->exit_index = 0;
    transition->entry_count = entry_count;
    transition->entry_index = 0;
    transition->target = target;
    transition->target_handler = target_handler;
    transition->continuation = continuation;
    transition->value = value;
    transition->entering = npl_nil();
    transition->context = context;
    transition->target_parameters = target_parameters;
    transition->target_prompts = target_prompts;
    transition->target_prompt_overrides = target_prompt_overrides;
    transition->target_prompt_splices = target_prompt_splices;
    transition->target_parameterization = target_parameterization;
    transition->target_segment = target_segment;
    transition->target_marks = target_marks;
    transition->cache = cache;

    size_t index = 0;
    for (NplVal frame = CTX->current_wind; frame != common;
         frame = wind_parent(frame))
        transition->frames[index++] = frame;
    for (NplVal frame = target; frame != common;
         frame = wind_parent(frame))
        transition->frames[index++] = frame;
    return boxed(transition);
}

static void transfer_legacy(NplVal target, NplVal target_handler,
                            NplVal continuation, NplVal value)
{
    if (!npl_is_nil(target))
        (void)require_wind_frame(target, "continuation");
    if (!npl_is_nil(target_handler) &&
        (!npl_is_ptr(target_handler) ||
         npl_header(target_handler)->tag != BOX_HANDLER_FRAME)) {
        fprintf(stderr, "continuation: invalid handler state\n");
        exit(1);
    }
    if (CTX->current_wind == target) {
        CTX->current_handler = target_handler;
        npl_tail_request_closure(continuation, 1, &value);
        return;
    }
    schedule_wind_transition(make_transition(
        target, target_handler, continuation, value,
        npl_nil(), npl_nil(), npl_nil(), npl_nil(), npl_nil(), npl_nil(),
        npl_nil(), npl_nil(), npl_nil()));
}

static void transfer_with_context(NplVal context_value,
                                  NplVal continuation, NplVal value)
{
    if (!npl_is_ptr(context_value) ||
        npl_header(context_value)->tag != BOX_DYNAMIC_CONTEXT) {
        fprintf(stderr, "continuation: invalid dynamic context\n");
        exit(1);
    }
    NplDynamicContext *context =
        (NplDynamicContext *)npl_header(context_value);
    NplVal target = context->wind;
    if (!npl_is_nil(target))
        (void)require_wind_frame(target, "continuation");
    /* Build ONE localized destination chain and record (src . copy) for
 * every binding. install_frame_environment later reuses these copies for
 * the wind frames, so shared bindings are not cloned twice. */
    NplVal cache = npl_nil();
    seed_extent_cache(target, &cache);
    NplVal ignored_baseline;
    int reuse_source = npl_parameter_chain_owned(context->parameters);
    NplVal target_parameters = npl_parameter_localize_chain(
        context->parameters, &cache, NULL, 0, reuse_source,
        0, &ignored_baseline);
    NplVal target_handler = localize_handler(context->handler);

    NplVal target_prompts = context->prompts;
    NplVal target_prompt_overrides = context->prompt_overrides;
    NplVal target_prompt_splices = context->prompt_splices;
    NplVal target_parameterization = context->parameterization;
    NplVal target_segment = context->segment;
    NplVal target_marks = context->marks;
    if (CTX->current_wind == target) {
        CTX->current_handler = target_handler;
        CTX->current_parameters = target_parameters;
        CTX->current_prompts = target_prompts;
        CTX->prompt_overrides = target_prompt_overrides;
        CTX->prompt_splices = target_prompt_splices;
        CTX->current_parameterization = target_parameterization;
        NplVal cells = npl_parameterization_cells(target_parameterization);
        if (npl_is_nil(cells))
            cells = context->parameter_cells;
        CTX->parameter_cells = cells;
        CTX->current_segment = target_segment;
        CTX->marks = target_marks;
        install_graft_splice(value);
        npl_tail_request_closure(continuation, 1, &value);
        return;
    }
    schedule_wind_transition(make_transition(
        target, target_handler, continuation, value,
        context_value, target_parameters, target_prompts,
        target_prompt_overrides, target_prompt_splices,
        target_parameterization, target_segment, target_marks, cache));
}

/* The first argument is a BOX_DYNAMIC_CONTEXT for a compiler emitted after
 * the relay, and the old target-wind value for a legacy seed. Keeping the
 * 4-argument shape lets a pre-relay compiler (and npli) link against this
 * runtime without an ABI break. */
void npl_wind_transfer(NplVal first, NplVal second,
                       NplVal continuation, NplVal value)
{
    if (npl_is_ptr(first) &&
        npl_header(first)->tag == BOX_DYNAMIC_CONTEXT) {
        transfer_with_context(first, continuation, value);
        return;
    }
    transfer_legacy(first, second, continuation, value);
}
