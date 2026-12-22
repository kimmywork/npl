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

static int param_error(const char *who, const char *message,
                       NplVal irritant, NplVal *out)
{
    *out = npl_make_error_object_internal("error", who, message, irritant);
    return 1;
}

static NplVal boxed(void *header)
{
    return (NplVal)(uintptr_t)header | TAG_BOXED;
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

int npl_parameter_cell_value_status(NplVal cell, NplVal *out)
{
    if (!npl_is_boxed(cell) || npl_header(cell)->tag != BOX_PARAMETER_CELL)
        return param_error("parameter", "invalid parameter cell", cell, out);
    *out = npl_parameter_value_load(&((NplParameterCell *)npl_header(cell))->value);
    return 0;
}

NplVal npl_parameter_cell_value(NplVal cell)
{
    NplVal out = npl_nil();
    if (npl_parameter_cell_value_status(cell, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_parameter_cell_set_status(NplVal cell, NplVal value, NplVal *out)
{
    if (!npl_is_boxed(cell) || npl_header(cell)->tag != BOX_PARAMETER_CELL)
        return param_error("parameter", "invalid parameter cell", cell, out);
    NplParameterCell *record = (NplParameterCell *)npl_header(cell);
    npl_parameter_value_store(record, &record->value, value);
    *out = npl_unspecified();
    return 0;
}

void npl_parameter_cell_set(NplVal cell, NplVal value)
{
    NplVal out = npl_nil();
    if (npl_parameter_cell_set_status(cell, value, &out) != 0)
        npl_raise_record(out);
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
        if (npl_is_pair(entry) &&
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

static NplVal parameter_mapping(NplVal value)
{
    NplParameterization *record = (NplParameterization *)npl_header(value);
    return npl_is_nil(record->mapping) ? value : record->mapping;
}

NplVal npl_parameterization_cells(NplVal parameterization)
{
    if (!npl_is_boxed(parameterization) ||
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
    if (npl_is_boxed(current) &&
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
    return npl_parameterization_current();
}

static int require_parameterization_status(NplVal value, const char *who,
                                           NplParameterization **out_p,
                                           NplVal *err_out)
{
    if (!npl_is_boxed(value) ||
        npl_header(value)->tag != BOX_PARAMETERIZATION)
        return param_error(who, "not a parameterization", value, err_out);
    *out_p = (NplParameterization *)npl_header(value);
    return 0;
}

NplVal npl_parameterization_p(NplVal value)
{
    return npl_is_boxed(value) &&
                   npl_header(value)->tag == BOX_PARAMETERIZATION
               ? npl_true()
               : npl_false();
}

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

int npl_parameterization_enter_status(NplVal value, NplVal *out)
{
    NplParameterization *parameterization = NULL;
    if (require_parameterization_status(value, "call-with-parameterization",
                                        &parameterization, out) != 0)
        return 1;
    NplVal old = npl_parameterization_current();
    npl_gc_root(&old);
    npl_gc_root(&value);
    NplVal old_bindings = CTX->current_parameters;
    npl_gc_root(&old_bindings);
    NplVal old_thread_cells =
        npl_parameterization_restore_thread_cells(parameterization, 1);
    npl_gc_root(&old_thread_cells);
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
    *out = saved;
    return 0;
}

NplVal npl_parameterization_enter(NplVal value)
{
    NplVal out = npl_nil();
    if (npl_parameterization_enter_status(value, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_parameterization_leave_status(NplVal value, NplVal *out)
{
    NplParameterization *parameterization = NULL;
    if (require_parameterization_status(value, "call-with-parameterization",
                                        &parameterization, out) != 0)
        return 1;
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
    *out = npl_unspecified();
    return 0;
}

NplVal npl_parameterization_leave(NplVal value)
{
    NplVal out = npl_nil();
    if (npl_parameterization_leave_status(value, &out) != 0)
        npl_raise_record(out);
    return out;
}

/* ---- parameter objects ---- */

static int require_parameter_status(NplVal value, const char *who,
                                    NplParameter **param_out, NplVal *err_out)
{
    if (!npl_is_boxed(value) || npl_header(value)->tag != BOX_PARAMETER)
        return param_error(who, "not a parameter", value, err_out);
    *param_out = (NplParameter *)npl_header(value);
    return 0;
}

NplParameter *require_parameter(NplVal value, const char *who)
{
    NplParameter *param = NULL;
    NplVal err = npl_nil();
    if (require_parameter_status(value, who, &param, &err) != 0)
        npl_raise_record(err);
    return param;
}

int npl_make_parameter_kind_status(NplVal kind_value, NplVal converter,
                                   NplVal value, NplVal *out)
{
    if (!npl_is_fixnum(kind_value))
        return param_error("make-parameter", "invalid parameter kind",
                           kind_value, out);
    int64_t kind = npl_fixnum_value(kind_value);
    if (kind < NPL_PARAMETER_LEGACY || kind > NPL_PARAMETER_THREAD)
        return param_error("make-parameter", "invalid parameter kind",
                           kind_value, out);
    if (!npl_is_nil(converter) && npl_is_false(npl_procedure_p(converter)))
        return param_error("make-parameter", "expected a procedure",
                           converter, out);
    NplParameter *parameter =
        (NplParameter *)npl_alloc_object(sizeof(NplParameter));
    parameter->header.tag = BOX_PARAMETER;
    parameter->header.flags = 0;
    parameter->converter = converter;
    parameter->value = value;
    parameter->kind = (uint32_t)kind;
    parameter->reserved = 0;
    *out = boxed(parameter);
    return 0;
}

NplVal npl_make_parameter_kind(NplVal kind_value, NplVal converter,
                               NplVal value)
{
    NplVal out = npl_nil();
    if (npl_make_parameter_kind_status(kind_value, converter, value, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_make_parameter_status(NplVal converter, NplVal value, NplVal *out)
{
    return npl_make_parameter_kind_status(
        npl_fixnum(NPL_PARAMETER_LEGACY), converter, value, out);
}

NplVal npl_make_parameter(NplVal converter, NplVal value)
{
    NplVal out = npl_nil();
    if (npl_make_parameter_status(converter, value, &out) != 0)
        npl_raise_record(out);
    return out;
}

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
    }
}

/* ---- per-logical-thread cells ---- */

static NplVal thread_cell_find(NplVal key)
{
    for (NplVal rest = CTX->thread_local_cells; !npl_is_nil(rest);
         rest = npl_cdr(rest)) {
        NplVal entry = npl_car(rest);
        if (npl_is_pair(entry) &&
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
    NplVal entry = npl_cons(key, npl_cons(cell, cell));
    npl_gc_root(&entry);
    NplVal fresh = npl_cons(entry, CTX->thread_local_cells);
    npl_gc_root(&fresh);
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
        if (npl_is_pair(entry) &&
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

static NplVal parameter_thread_cell_entries(NplVal cells)
{
    NplVal result = npl_nil();
    npl_gc_root(&result);
    for (NplVal rest = cells; !npl_is_nil(rest); rest = npl_cdr(rest)) {
        NplVal entry = npl_car(rest);
        if (!npl_is_pair(entry))
            continue;
        NplVal key = npl_car(entry);
        if (npl_is_boxed(key) && npl_header(key)->tag == BOX_PARAMETER &&
            ((NplParameter *)npl_header(key))->kind == NPL_PARAMETER_THREAD) {
            result = npl_parameter_cells_push(result, key, npl_car(npl_cdr(entry)));
        }
    }
    npl_gc_unroot(&result);
    return result;
}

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
    if (!npl_is_boxed(key)) return 0;
    if (npl_header(key)->tag == BOX_PARAMETER) {
        NplParameter *parameter = (NplParameter *)npl_header(key);
        return parameter->kind == NPL_PARAMETER_THREAD;
    }
    if (npl_header(key)->tag == BOX_THREAD_LOCAL)
        return ((NplThreadLocal *)npl_header(key))->inheritable != 0;
    return 0;
}

NplVal npl_thread_cells_snapshot(NplVal cells)
{
    NplVal result = npl_nil();
    npl_gc_root(&result);
    for (NplVal rest = cells; !npl_is_nil(rest); rest = npl_cdr(rest)) {
        NplVal entry = npl_car(rest);
        if (!npl_is_pair(entry)) continue;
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

int npl_parameter_ref_status(NplVal parameter_value, NplVal *out)
{
    NplParameter *parameter = NULL;
    if (require_parameter_status(parameter_value, "parameter",
                                 &parameter, out) != 0)
        return 1;
    if (parameter->kind == NPL_PARAMETER_ORDINARY) {
        NplVal cell = ordinary_parameter_cell(parameter_value,
                                              parameter->value, 1);
        return npl_parameter_cell_value_status(cell, out);
    }
    if (parameter->kind == NPL_PARAMETER_THREAD) {
        NplVal cell = npl_thread_cell_ref(parameter_value, parameter->value);
        return npl_parameter_cell_value_status(cell, out);
    }
    for (NplVal binding_value = CTX->current_parameters;
         !npl_is_nil(binding_value);) {
        if (!npl_is_boxed(binding_value) ||
            npl_header(binding_value)->tag != BOX_PARAMETER_BINDING) {
            fprintf(stderr, "parameter: invalid binding chain\n");
            exit(1);
        }
        NplParameterBinding *binding =
            (NplParameterBinding *)npl_header(binding_value);
        if (binding->parameter == parameter_value)
            return npl_parameter_cell_value_status(binding->cell, out);
        binding_value = binding->parent;
    }
    *out = parameter->value;
    return 0;
}

NplVal npl_parameter_ref(NplVal parameter_value)
{
    NplVal out = npl_nil();
    if (npl_parameter_ref_status(parameter_value, &out) != 0)
        npl_raise_record(out);
    return out;
}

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
    NplVal snapshot = CTX->current_parameterization;
    if (npl_is_boxed(snapshot) &&
        npl_header(snapshot)->tag == BOX_PARAMETERIZATION) {
        NplParameterization *parameterization =
            (NplParameterization *)npl_header(snapshot);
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

int npl_parameter_set_status(NplVal parameter_value, NplVal value, NplVal *out)
{
    NplParameter *parameter = NULL;
    if (require_parameter_status(parameter_value, "parameter",
                                 &parameter, out) != 0)
        return 1;
    if (parameter->kind == NPL_PARAMETER_ORDINARY) {
        NplVal cell = ordinary_parameter_cell(parameter_value,
                                              parameter->value, 1);
        if (npl_parameter_cell_set_status(cell, value, out) != 0) return 1;
        *out = npl_nil();
        return 0;
    }
    if (parameter->kind == NPL_PARAMETER_THREAD) {
        NplVal cell = npl_thread_cell_ref(parameter_value, parameter->value);
        if (npl_parameter_cell_set_status(cell, value, out) != 0) return 1;
        *out = npl_nil();
        return 0;
    }
    for (NplVal binding_value = CTX->current_parameters;
         !npl_is_nil(binding_value);) {
        if (!npl_is_boxed(binding_value) ||
            npl_header(binding_value)->tag != BOX_PARAMETER_BINDING)
            return param_error("parameter", "invalid binding chain",
                               binding_value, out);
        NplParameterBinding *binding =
            (NplParameterBinding *)npl_header(binding_value);
        if (binding->parameter == parameter_value) {
            if (binding->owner == npl_binding_owner()) {
                if (npl_parameter_cell_set_status(binding->cell, value, out) != 0)
                    return 1;
                *out = npl_nil();
                return 0;
            }
            (void)new_parameter_binding(parameter_value, value);
            *out = npl_nil();
            return 0;
        }
        binding_value = binding->parent;
    }
    (void)new_parameter_binding(parameter_value, value);
    *out = npl_nil();
    return 0;
}

NplVal npl_parameter_set(NplVal parameter_value, NplVal value)
{
    NplVal out = npl_nil();
    if (npl_parameter_set_status(parameter_value, value, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_parameter_converter_status(NplVal parameter_value, NplVal *out)
{
    NplParameter *parameter = NULL;
    if (require_parameter_status(parameter_value, "parameterize",
                                 &parameter, out) != 0)
        return 1;
    NplVal converter = parameter->converter;
    *out = npl_is_nil(converter) ? npl_false() : converter;
    return 0;
}

NplVal npl_parameter_converter(NplVal parameter_value)
{
    NplVal out = npl_nil();
    if (npl_parameter_converter_status(parameter_value, &out) != 0)
        npl_raise_record(out);
    return out;
}

NplVal npl_parameter_p(NplVal value)
{
    return npl_is_boxed(value) && npl_header(value)->tag == BOX_PARAMETER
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
    return npl_is_boxed(value) && npl_header(value)->tag == BOX_THREAD_LOCAL
               ? npl_true()
               : npl_false();
}

int npl_thread_local_ref_status(NplVal value, NplVal *out)
{
    if (!npl_is_boxed(value) || npl_header(value)->tag != BOX_THREAD_LOCAL)
        return param_error("tlref", "not a thread local", value, out);
    NplThreadLocal *local = (NplThreadLocal *)npl_header(value);
    NplVal cell = npl_thread_cell_ref(value, local->value);
    return npl_parameter_cell_value_status(cell, out);
}

NplVal npl_thread_local_ref(NplVal value)
{
    NplVal out = npl_nil();
    if (npl_thread_local_ref_status(value, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_thread_local_set_status(NplVal value, NplVal object, NplVal *out)
{
    if (!npl_is_boxed(value) || npl_header(value)->tag != BOX_THREAD_LOCAL)
        return param_error("tlset!", "not a thread local", value, out);
    NplThreadLocal *local = (NplThreadLocal *)npl_header(value);
    NplVal cell = npl_thread_cell_ref(value, local->value);
    if (npl_parameter_cell_set_status(cell, object, out) != 0) return 1;
    *out = npl_unspecified();
    return 0;
}

NplVal npl_thread_local_set(NplVal value, NplVal object)
{
    NplVal out = npl_nil();
    if (npl_thread_local_set_status(value, object, &out) != 0)
        npl_raise_record(out);
    return out;
}

/* ---- procedure dispatch and converter callbacks ---- */

static NplVal parameter_converted(NplVal environment, int64_t argc,
                                  NplVal *argv)
{
    if (argc != 1 || !npl_is_boxed(environment) ||
        npl_header(environment)->tag != BOX_PARAMETER_CONTEXT) {
        fprintf(stderr, "parameter: invalid converter callback\n");
        exit(1);
    }
    NplParameterContext *context =
        (NplParameterContext *)npl_header(environment);
    if (context->update) {
        NplVal out = npl_nil();
        if (npl_parameter_set_status(context->parameter, argv[0], &out) != 0) {
            if (CTX->tail_context != NULL) {
                npl_raise(out, npl_nil(), 0);
                return npl_nil();
            }
            npl_raise_record(out);
            return npl_nil();
        }
    }
    NplVal result = context->update ? npl_unspecified() : argv[0];
    npl_tail_request_closure(context->continuation, 1, &result);
    return npl_nil();
}

static int parameter_convert_status(NplVal parameter_value, NplVal value,
                                    NplVal continuation, uint32_t update,
                                    NplVal *err_out)
{
    NplParameter *parameter = NULL;
    if (require_parameter_status(parameter_value, "parameter",
                                 &parameter, err_out) != 0)
        return 1;
    if (npl_is_nil(parameter->converter)) {
        if (update) {
            if (npl_parameter_set_status(parameter_value, value, err_out) != 0)
                return 1;
        }
        NplVal result = update ? npl_unspecified() : value;
        npl_tail_request_closure(continuation, 1, &result);
        return 0;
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
    return 0;
}

void npl_parameter_dispatch(NplVal parameter, int64_t argc, NplVal *argv)
{
    NplVal out = npl_nil();
    if (argc == 1) {
        if (npl_parameter_ref_status(parameter, &out) != 0) {
            if (CTX->tail_context != NULL) {
                npl_raise(out, npl_nil(), 0);
                return;
            }
            npl_raise_record(out);
            return;
        }
        npl_tail_request_closure(argv[0], 1, &out);
        return;
    }
    if (argc == 2) {
        if (parameter_convert_status(parameter, argv[0], argv[1], 1,
                                     &out) != 0) {
            if (CTX->tail_context != NULL) {
                npl_raise(out, npl_nil(), 0);
                return;
            }
            npl_raise_record(out);
            return;
        }
        return;
    }
    /* argc counts the trailing continuation. */
    (void)param_error("parameter", "expected zero or one argument",
                      npl_fixnum(argc - 1), &out);
    if (CTX->tail_context != NULL) {
        npl_raise(out, npl_nil(), 0);
        return;
    }
    npl_raise_record(out);
}
