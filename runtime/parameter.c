/*
 * parameter.c — parameter objects, parameterizations, and SRFI 226
 * thread-local cells.
 *
 * The representation deliberately keeps two structures:
 *
 * - `bindings` is the SRFI 18/SRFI 39 per-thread copy-on-write binding
 * chain used by `(scheme base)` parameters. Its behaviour is unchanged.
 * - `cells` holds this mapping's explicit ordinary overrides. `previous`
 * resolves unbound parameters through the enclosing mapping. Captures
 * retain the `mapping` owner rather than copying its current list head,
 * so future parameters resolve to the same lazily installed default cell.
 *
 * Thread parameters and the `(srfi 226 thread-local)` component use a
 * per-logical-thread association list of cells. That state follows the
 * virtual-thread record, not a foreign continuation: invoking a continuation
 * on another thread selects the invoking thread's cell.
 */
#include "npl.h"
#include "thread.h"
#include <stdio.h>
#include <stdlib.h>

#define CTX npl_ctx()

static NplVal boxed(void *header)
{
    return (NplVal)(uintptr_t)header | TAG_PTR;
}

NplVal npl_parameter_cell_new(NplVal value)
{
    NplParameterCell *cell =
        (NplParameterCell *)npl_alloc_object(sizeof(NplParameterCell));
    cell->header.tag = BOX_PARAMETER_CELL;
    cell->header.flags = 0;
    cell->value = value;
    return boxed(cell);
}

NplVal npl_parameter_cell_value(NplVal cell)
{
    if (!npl_is_ptr(cell) || npl_header(cell)->tag != BOX_PARAMETER_CELL)
        npl_primitive_error("parameter", "invalid parameter cell", cell);
    return npl_parameter_value_load(&((NplParameterCell *)npl_header(cell))->value);
}

void npl_parameter_cell_set(NplVal cell, NplVal value)
{
    if (!npl_is_ptr(cell) || npl_header(cell)->tag != BOX_PARAMETER_CELL)
        npl_primitive_error("parameter", "invalid parameter cell", cell);
    NplParameterCell *record = (NplParameterCell *)npl_header(cell);
    npl_parameter_value_store(record, &record->value, value);
}

NplVal npl_parameter_cells_push(NplVal cells, NplVal parameter, NplVal cell)
{
    return npl_cons(npl_cons(parameter, cell), cells);
}

static NplVal parameter_thread_cell_entries(NplVal cells);

static NplVal parameter_cell_find(NplVal cells, NplVal parameter)
{
    for (NplVal rest = cells; !npl_is_nil(rest); rest = npl_cdr(rest)) {
        NplVal entry = npl_car(rest);
        if (npl_is_ptr(entry) && npl_header(entry)->tag == BOX_PAIR &&
            npl_car(entry) == parameter)
            return npl_cdr(entry);
    }
    return npl_nil();
}

/* ---- parameterization objects ---- */

NplVal npl_parameterization_make(NplVal bindings, NplVal cells,
                                 NplVal previous, int root)
{
    NplParameterization *parameterization = (NplParameterization *)
        npl_alloc_object(sizeof(NplParameterization));
    parameterization->header.tag = BOX_PARAMETERIZATION;
    parameterization->header.flags = 0;
    parameterization->bindings = bindings;
    parameterization->cells = cells;
    parameterization->mapping = npl_nil();
    parameterization->thread_parameters = npl_nil();
    parameterization->thread_cells = npl_nil();
    parameterization->previous = previous;
    parameterization->owner = npl_binding_owner();
    parameterization->root = root ? 1u : 0u;
    parameterization->legacy_count = 0;
    return boxed(parameterization);
}

NplVal npl_parameterization_root(void)
{
    return npl_parameterization_make(npl_nil(), npl_nil(), npl_nil(), 1);
}

/* Captures retain the mapping owner, including cells first created later. */
static NplVal parameter_mapping(NplVal value)
{
    NplParameterization *record = (NplParameterization *)npl_header(value);
    return npl_is_nil(record->mapping) ? value : record->mapping;
}

NplVal npl_parameterization_cells(NplVal parameterization)
{
    if (!npl_is_ptr(parameterization) ||
        npl_header(parameterization)->tag != BOX_PARAMETERIZATION)
        return npl_nil();
    return (NplVal)__atomic_load_n(
        &((NplParameterization *)npl_header(
            parameter_mapping(parameterization)))->cells,
        __ATOMIC_ACQUIRE);
}

NplVal npl_parameterization_current(void)
{
    NplVal current = CTX->current_parameterization;
    if (npl_is_ptr(current) &&
        npl_header(current)->tag == BOX_PARAMETERIZATION) {
        CTX->parameter_cells = npl_parameterization_cells(current);
        return current;
    }
    current = npl_parameterization_root();
    npl_gc_root(&current);
    CTX->current_parameterization = current;
    CTX->parameter_cells = npl_nil();
    npl_gc_unroot(&current);
    return CTX->current_parameterization;
}

NplVal npl_parameterization_inherit(void)
{
    /* Ordinary cells are shared at creation, including the initial mapping.
 * Thread-local cells are cloned separately by the thread constructor. */
    return npl_parameterization_current();
}

static NplParameterization *require_parameterization(NplVal value,
                                                     const char *who)
{
    if (!npl_is_ptr(value) ||
        npl_header(value)->tag != BOX_PARAMETERIZATION)
        npl_primitive_error(who, "not a parameterization", value);
    return (NplParameterization *)npl_header(value);
}

NplVal npl_parameterization_p(NplVal value)
{
    return npl_is_ptr(value) &&
                   npl_header(value)->tag == BOX_PARAMETERIZATION
               ? npl_true()
               : npl_false();
}

/* Preserve the ordinary mapping by reference; capture thread/legacy state
 * separately without freezing the mapping's current association-list head. */
NplVal npl_parameterization_capture(void)
{
    NplVal current = npl_parameterization_current();
    NplVal thread_cells =
        parameter_thread_cell_entries(CTX->thread_local_cells);
    npl_gc_root(&thread_cells);
    NplVal snapshot = npl_parameterization_make(
        CTX->current_parameters, npl_nil(), npl_nil(), 0);
    npl_gc_root(&snapshot);
    NplParameterization *record = (NplParameterization *)npl_header(snapshot);
    record->mapping = parameter_mapping(current);
    record->thread_cells = thread_cells;
    npl_gc_write_barrier(record, record->mapping);
    npl_gc_write_barrier(record, thread_cells);
    npl_gc_unroot(&snapshot);
    npl_gc_unroot(&thread_cells);
    return snapshot;
}

/* Install a parameterization and return the previous one. The caller
 * restores the returned object on exit (call-with-parameterization). */
NplVal npl_parameterization_enter(NplVal value)
{
    NplParameterization *parameterization =
        require_parameterization(value, "call-with-parameterization");
    NplVal old = npl_parameterization_current();
    npl_gc_root(&old);
    npl_gc_root(&value);
    NplVal old_bindings = CTX->current_parameters;
    npl_gc_root(&old_bindings);
    NplVal old_thread_cells = npl_parameterization_restore_thread_cells(parameterization, 1);
    npl_gc_root(&old_thread_cells);
    /* This private token restores the actual caller state, not the legacy
 * chain stored in a mapping shared with the creator of this thread. */
    NplVal saved = npl_parameterization_make(
        old_bindings, npl_nil(), old, 0);
    NplParameterization *record = (NplParameterization *)npl_header(saved);
    record->thread_cells = old_thread_cells;
    npl_gc_write_barrier(record, old_thread_cells);
    CTX->current_parameters = (NplVal)__atomic_load_n(
        &parameterization->bindings, __ATOMIC_ACQUIRE);
    CTX->current_parameterization = value;
    CTX->parameter_cells = npl_parameterization_cells(value);
    npl_gc_unroot(&old_thread_cells);
    npl_gc_unroot(&old_bindings);
    npl_gc_unroot(&value);
    npl_gc_unroot(&old);
    return saved;
}

NplVal npl_parameterization_leave(NplVal value)
{
    NplParameterization *parameterization =
        require_parameterization(value, "call-with-parameterization");
    if (parameterization->owner == npl_binding_owner()) {
        for (NplVal rest = parameterization->thread_cells;
             !npl_is_nil(rest); rest = npl_cdr(rest)) {
            NplVal entry = npl_car(rest);
            (void)npl_thread_cell_install(npl_car(entry), npl_cdr(entry));
        }
    }
    CTX->current_parameters = (NplVal)__atomic_load_n(
        &parameterization->bindings, __ATOMIC_ACQUIRE);
    CTX->current_parameterization = parameterization->previous;
    CTX->parameter_cells =
        npl_parameterization_cells(parameterization->previous);
    return npl_unspecified();
}

/* ---- parameter objects ---- */

NplParameter *require_parameter(NplVal value, const char *who)
{
    if (!npl_is_ptr(value) || npl_header(value)->tag != BOX_PARAMETER)
        npl_primitive_error(who, "not a parameter", value);
    return (NplParameter *)npl_header(value);
}

NplVal npl_make_parameter_kind(NplVal kind_value, NplVal converter,
                               NplVal value)
{
    if (!npl_is_fixnum(kind_value))
        npl_primitive_error("make-parameter", "invalid parameter kind",
                            kind_value);
    int64_t kind = npl_fixnum_value(kind_value);
    if (kind < NPL_PARAMETER_LEGACY || kind > NPL_PARAMETER_THREAD)
        npl_primitive_error("make-parameter", "invalid parameter kind",
                            kind_value);
    if (!npl_is_nil(converter) && npl_is_false(npl_procedure_p(converter)))
        npl_primitive_error("make-parameter", "expected a procedure",
                            converter);
    NplParameter *parameter =
        (NplParameter *)npl_alloc_object(sizeof(NplParameter));
    parameter->header.tag = BOX_PARAMETER;
    parameter->header.flags = 0;
    parameter->converter = converter;
    parameter->value = value;
    parameter->kind = (uint32_t)kind;
    parameter->reserved = 0;
    return boxed(parameter);
}

NplVal npl_make_parameter(NplVal converter, NplVal value)
{
    return npl_make_parameter_kind(
        npl_fixnum(NPL_PARAMETER_LEGACY), converter, value);
}

/* Resolve (or lazily create) the cell of an ordinary parameter in the
 * current parameterization. Publication uses a compare-and-swap on the
 * parameterization's cell list; allocation happens outside any lock, and a
 * losing inserter retries against the winner's list. */
static NplVal ordinary_parameter_cell(NplVal parameter_value, NplVal initial,
                                      int create)
{
    NplVal current = parameter_mapping(npl_parameterization_current());
    NplParameterization *parameterization =
        (NplParameterization *)npl_header(current);
    for (;;) {
        NplVal cells = (NplVal)__atomic_load_n(&parameterization->cells,
                                               __ATOMIC_ACQUIRE);
        CTX->parameter_cells = cells;
        NplVal found = parameter_cell_find(cells, parameter_value);
        if (!npl_is_nil(found)) return found;
        if (!npl_is_nil(parameterization->previous)) {
            current = parameter_mapping(parameterization->previous);
            parameterization = (NplParameterization *)npl_header(current);
            continue;
        }
        if (!create) return npl_nil();

        NplVal cell = npl_parameter_cell_new(initial);
        npl_gc_root(&cell);
        NplVal entry = npl_cons(parameter_value, cell);
        npl_gc_root(&entry);
        NplVal fresh = npl_cons(entry, cells);
        npl_gc_root(&fresh);
        NplVal expected = cells;
        int inserted = __atomic_compare_exchange_n(
            &parameterization->cells, &expected, fresh, 0,
            __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE);
        if (inserted)
            npl_gc_write_barrier_atomic(parameterization, fresh);
        npl_gc_unroot(&fresh);
        npl_gc_unroot(&entry);
        npl_gc_unroot(&cell);
        if (inserted) {
            CTX->parameter_cells = fresh;
            return cell;
        }
        /* `expected` now holds the list published by the winner; retry. */
    }
}

/* ---- per-logical-thread cells ---- */

static NplVal thread_cell_find(NplVal key)
{
    for (NplVal rest = CTX->thread_local_cells; !npl_is_nil(rest);
         rest = npl_cdr(rest)) {
        NplVal entry = npl_car(rest);
        if (npl_is_ptr(entry) && npl_header(entry)->tag == BOX_PAIR &&
            npl_car(entry) == key)
            return npl_car(npl_cdr(entry));
    }
    return npl_nil();
}

NplVal npl_thread_cell_for_key(NplVal key)
{
    return thread_cell_find(key);
}

NplVal npl_thread_cell_ref(NplVal key, NplVal initial)
{
    NplVal cell = thread_cell_find(key);
    if (!npl_is_nil(cell)) return cell;
    cell = npl_parameter_cell_new(initial);
    npl_gc_root(&cell);
    /* (key active . default): a parameterize changes only the active cell.
 * Snapshots taken before the first lookup still denote the default. */
    NplVal entry = npl_cons(key, npl_cons(cell, cell));
    npl_gc_root(&entry);
    NplVal fresh = npl_cons(entry, CTX->thread_local_cells);
    npl_gc_root(&fresh);
    /* The thread-local cell list is itself a GC root field of the context,
 * so assigning the new head publishes the cell. */
    CTX->thread_local_cells = fresh;
    npl_gc_unroot(&fresh);
    npl_gc_unroot(&entry);
    npl_gc_unroot(&cell);
    return cell;
}

NplVal npl_thread_cell_install(NplVal key, NplVal cell)
{
    for (NplVal rest = CTX->thread_local_cells; !npl_is_nil(rest);
         rest = npl_cdr(rest)) {
        NplVal entry = npl_car(rest);
        if (npl_is_ptr(entry) && npl_header(entry)->tag == BOX_PAIR &&
            npl_car(entry) == key) {
            npl_set_car(npl_cdr(entry), cell);
            return cell;
        }
    }
    NplVal entry = npl_cons(key, npl_cons(cell, cell));
    npl_gc_root(&entry);
    NplVal fresh = npl_cons(entry, CTX->thread_local_cells);
    npl_gc_root(&fresh);
    CTX->thread_local_cells = fresh;
    npl_gc_unroot(&fresh);
    npl_gc_unroot(&entry);
    return cell;
}

/* Thread-parameter entries currently in this logical thread's cell table.
 * Thread-local (srfi 226 thread-local) entries are not part of a
 * parameterization. */
static NplVal parameter_thread_cell_entries(NplVal cells)
{
    NplVal result = npl_nil();
    npl_gc_root(&result);
    for (NplVal rest = cells; !npl_is_nil(rest); rest = npl_cdr(rest)) {
        NplVal entry = npl_car(rest);
        if (!npl_is_ptr(entry) || npl_header(entry)->tag != BOX_PAIR)
            continue;
        NplVal key = npl_car(entry);
        if (npl_is_ptr(key) && npl_header(key)->tag == BOX_PARAMETER &&
            ((NplParameter *)npl_header(key))->kind == NPL_PARAMETER_THREAD) {
            result = npl_parameter_cells_push(result, key, npl_car(npl_cdr(entry)));
        }
    }
    npl_gc_unroot(&result);
    return result;
}

/* Only a capture (not a parameterize extent) represents a complete mapping.
 * Later first reads share the logical thread's default cell. Preserve a
 * caller override for leave, but never roll back writes to the default. */
NplVal npl_parameterization_restore_thread_cells(NplParameterization *snapshot,
                                                  int save)
{
    NplVal old = npl_nil();
    if (snapshot->owner != npl_binding_owner()) return old;
    npl_gc_root(&old);
    for (NplVal rest = CTX->thread_local_cells; !npl_is_nil(rest); rest = npl_cdr(rest)) {
        NplVal entry = npl_car(rest), key = npl_car(entry), slot = npl_cdr(entry);
        if (npl_header(key)->tag != BOX_PARAMETER) continue;
        NplVal target = parameter_cell_find(snapshot->thread_cells, key);
        if (npl_is_nil(target) && !npl_is_nil(snapshot->mapping)) target = npl_cdr(slot);
        if (npl_is_nil(target) || target == npl_car(slot)) continue;
        if (save) old = npl_parameter_cells_push(old, key, npl_car(slot));
        npl_set_car(slot, target);
    }
    npl_gc_unroot(&old);
    return old;
}

static int thread_key_inheritable(NplVal key)
{
    if (!npl_is_ptr(key)) return 0;
    if (npl_header(key)->tag == BOX_PARAMETER) {
        NplParameter *parameter = (NplParameter *)npl_header(key);
        return parameter->kind == NPL_PARAMETER_THREAD;
    }
    if (npl_header(key)->tag == BOX_THREAD_LOCAL)
        return ((NplThreadLocal *)npl_header(key))->inheritable != 0;
    return 0;
}

/* Clone the inheritable part of a logical thread's cell table for a new
 * thread. Non-inheritable locals are absent, so the child's first access
 * installs their initial value. */
NplVal npl_thread_cells_snapshot(NplVal cells)
{
    NplVal result = npl_nil();
    npl_gc_root(&result);
    for (NplVal rest = cells; !npl_is_nil(rest); rest = npl_cdr(rest)) {
        NplVal entry = npl_car(rest);
        if (!npl_is_ptr(entry) || npl_header(entry)->tag != BOX_PAIR) continue;
        NplVal key = npl_car(entry);
        if (!thread_key_inheritable(key)) continue;
        NplVal old_cell = npl_car(npl_cdr(entry));
        NplVal value = npl_parameter_cell_value(old_cell);
        NplVal cell = npl_parameter_cell_new(value);
        npl_gc_root(&cell);
        NplVal clone_entry = npl_cons(key, npl_cons(cell, cell));
        npl_gc_root(&clone_entry);
        result = npl_cons(clone_entry, result);
        npl_gc_unroot(&clone_entry);
        npl_gc_unroot(&cell);
    }
    npl_gc_unroot(&result);
    return result;
}

/* ---- parameter access ---- */

NplVal npl_parameter_ref(NplVal parameter_value)
{
    NplParameter *parameter = require_parameter(parameter_value, "parameter");
    if (parameter->kind == NPL_PARAMETER_ORDINARY) {
        NplVal cell = ordinary_parameter_cell(parameter_value,
                                              parameter->value, 1);
        return npl_parameter_cell_value(cell);
    }
    if (parameter->kind == NPL_PARAMETER_THREAD) {
        NplVal cell = npl_thread_cell_ref(parameter_value, parameter->value);
        return npl_parameter_cell_value(cell);
    }
    for (NplVal binding_value = CTX->current_parameters;
         !npl_is_nil(binding_value);) {
        if (!npl_is_ptr(binding_value) ||
            npl_header(binding_value)->tag != BOX_PARAMETER_BINDING) {
            fprintf(stderr, "parameter: invalid binding chain\n");
            exit(1);
        }
        NplParameterBinding *binding =
            (NplParameterBinding *)npl_header(binding_value);
        if (binding->parameter == parameter_value)
            return npl_parameter_cell_value(binding->cell);
        binding_value = binding->parent;
    }
    return parameter->value;
}

/* parameter copy-on-write. A binding created by this thread's
 * parameterize (owner == this logical thread) is mutated in place,
 * preserving continuation-reentry behaviour. A binding owned by another
 * thread is shadowed with a fresh thread-owned copy instead of being
 * written, and the shared default is never mutated. */
static NplVal new_parameter_binding(NplVal parameter, NplVal value)
{
    NplVal previous_head = CTX->current_parameters;
    NplVal cell = npl_parameter_cell_new(value);
    npl_gc_root(&cell);
    NplParameterBinding *binding = (NplParameterBinding *)
        npl_alloc_object(sizeof(NplParameterBinding));
    binding->header.tag = BOX_PARAMETER_BINDING;
    binding->header.flags = 0;
    binding->parent = previous_head;
    binding->parameter = parameter;
    binding->cell = cell;
    binding->owner = npl_binding_owner();
    NplVal boxed_binding = boxed(binding);
    CTX->current_parameters = boxed_binding;
    npl_gc_unroot(&cell);
    /* A set! at the top level of an installed parameterization must extend
 * that snapshot's legacy chain, not just the thread chain. The update is
 * a CAS so two continuations installing the same snapshot cannot publish
 * inconsistent heads. */
    NplVal snapshot = CTX->current_parameterization;
    if (npl_is_ptr(snapshot) &&
        npl_header(snapshot)->tag == BOX_PARAMETERIZATION) {
        NplParameterization *parameterization =
            (NplParameterization *)npl_header(snapshot);
        /* Foreign legacy shadows belong only to this installation. */
        if (parameterization->owner != npl_binding_owner())
            return boxed_binding;
        NplVal expected = (NplVal)__atomic_load_n(&parameterization->bindings,
                                                  __ATOMIC_ACQUIRE);
        while (expected == previous_head) {
            if (__atomic_compare_exchange_n(
                    &parameterization->bindings, &expected, boxed_binding, 0,
                    __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE)) {
                npl_gc_write_barrier_atomic(parameterization, boxed_binding);
                break;
            }
        }
    }
    return boxed_binding;
}

NplVal npl_parameter_set(NplVal parameter_value, NplVal value)
{
    NplParameter *parameter = require_parameter(parameter_value, "parameter");
    if (parameter->kind == NPL_PARAMETER_ORDINARY) {
        NplVal cell = ordinary_parameter_cell(parameter_value,
                                              parameter->value, 1);
        npl_parameter_cell_set(cell, value);
        return npl_nil();
    }
    if (parameter->kind == NPL_PARAMETER_THREAD) {
        NplVal cell = npl_thread_cell_ref(parameter_value, parameter->value);
        npl_parameter_cell_set(cell, value);
        return npl_nil();
    }
    for (NplVal binding_value = CTX->current_parameters;
         !npl_is_nil(binding_value);) {
        if (!npl_is_ptr(binding_value) ||
            npl_header(binding_value)->tag != BOX_PARAMETER_BINDING)
            npl_primitive_error("parameter", "invalid binding chain",
                                binding_value);
        NplParameterBinding *binding =
            (NplParameterBinding *)npl_header(binding_value);
        if (binding->parameter == parameter_value) {
            if (binding->owner == npl_binding_owner()) {
                npl_parameter_cell_set(binding->cell, value);
                return npl_nil();
            }
            /* Shared node: copy on write instead of mutating it. */
            (void)new_parameter_binding(parameter_value, value);
            return npl_nil();
        }
        binding_value = binding->parent;
    }
    /* No active binding: shadow the shared default with a thread-owned one. */
    (void)new_parameter_binding(parameter_value, value);
    return npl_nil();
}

NplVal npl_parameter_converter(NplVal parameter_value)
{
    NplVal converter =
        require_parameter(parameter_value, "parameterize")->converter;
    return npl_is_nil(converter) ? npl_false() : converter;
}

NplVal npl_parameter_p(NplVal value)
{
    return npl_is_ptr(value) && npl_header(value)->tag == BOX_PARAMETER
               ? npl_true()
               : npl_false();
}

/* ---- thread-local component ---- */

NplVal npl_make_thread_local(NplVal value, NplVal inheritable)
{
    NplThreadLocal *local = (NplThreadLocal *)
        npl_alloc_object(sizeof(NplThreadLocal));
    local->header.tag = BOX_THREAD_LOCAL;
    local->header.flags = 0;
    local->value = value;
    local->inheritable = npl_is_false(inheritable) ? 0u : 1u;
    local->reserved = 0;
    return boxed(local);
}

NplVal npl_thread_local_p(NplVal value)
{
    return npl_is_ptr(value) && npl_header(value)->tag == BOX_THREAD_LOCAL
               ? npl_true()
               : npl_false();
}

NplVal npl_thread_local_ref(NplVal value)
{
    if (!npl_is_ptr(value) || npl_header(value)->tag != BOX_THREAD_LOCAL)
        npl_primitive_error("tlref", "not a thread local", value);
    NplThreadLocal *local = (NplThreadLocal *)npl_header(value);
    NplVal cell = npl_thread_cell_ref(value, local->value);
    return npl_parameter_cell_value(cell);
}

NplVal npl_thread_local_set(NplVal value, NplVal object)
{
    if (!npl_is_ptr(value) || npl_header(value)->tag != BOX_THREAD_LOCAL)
        npl_primitive_error("tlset!", "not a thread local", value);
    NplThreadLocal *local = (NplThreadLocal *)npl_header(value);
    NplVal cell = npl_thread_cell_ref(value, local->value);
    npl_parameter_cell_set(cell, object);
    return npl_unspecified();
}

/* ---- procedure dispatch and converter callbacks ---- */

static NplVal parameter_converted(NplVal environment, int64_t argc,
                                  NplVal *argv)
{
    if (argc != 1 || !npl_is_ptr(environment) ||
        npl_header(environment)->tag != BOX_PARAMETER_CONTEXT) {
        fprintf(stderr, "parameter: invalid converter callback\n");
        exit(1);
    }
    NplParameterContext *context =
        (NplParameterContext *)npl_header(environment);
    if (context->update) (void)npl_parameter_set(context->parameter, argv[0]);
    NplVal result = context->update ? npl_unspecified() : argv[0];
    npl_tail_request_closure(context->continuation, 1, &result);
    return npl_nil();
}

static void parameter_convert(NplVal parameter_value, NplVal value,
                              NplVal continuation, uint32_t update)
{
    NplParameter *parameter =
        require_parameter(parameter_value, "parameter");
    if (npl_is_nil(parameter->converter)) {
        if (update) (void)npl_parameter_set(parameter_value, value);
        NplVal result = update ? npl_unspecified() : value;
        npl_tail_request_closure(continuation, 1, &result);
        return;
    }
    NplParameterContext *context =
        (NplParameterContext *)npl_alloc_object(sizeof(NplParameterContext));
    context->header.tag = BOX_PARAMETER_CONTEXT;
    context->header.flags = 0;
    context->parameter = parameter_value;
    context->continuation = continuation;
    context->update = update;
    context->reserved = 0;
    NplVal callback = npl_segment_ensure(npl_make_closure(
        parameter_converted, boxed(context), 1));
    NplVal arguments[2] = { value, callback };
    npl_tail_request_closure(parameter->converter, 2, arguments);
}

void npl_parameter_dispatch(NplVal parameter, int64_t argc, NplVal *argv)
{
    if (argc == 1) {
        NplVal result = npl_parameter_ref(parameter);
        npl_tail_request_closure(argv[0], 1, &result);
        return;
    }
    if (argc == 2) {
        parameter_convert(parameter, argv[0], argv[1], 1);
        return;
    }
    /* argc counts the trailing continuation. */
    npl_primitive_error("parameter", "expected zero or one argument",
                        npl_fixnum(argc - 1));
}
