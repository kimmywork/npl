/* Focused parameter localization and extent lifetime regressions. */
#include "npl.h"
#include "thread.h"
#include "thread-sched.h"
#include <string.h>
#include "parameter-localize.h"
#include <stdio.h>
#include <stdlib.h>

static void check(int condition, const char *message)
{
    if (!condition) {
        fprintf(stderr, "parameter_integrity_test: %s\n", message);
        exit(1);
    }
}

static NplVal binding(NplVal parent, NplVal parameter, int value)
{
    NplVal cell = npl_parameter_cell_new(npl_fixnum(value));
    npl_gc_root(&cell);
    NplParameterBinding *record = npl_alloc_object(sizeof(*record));
    record->header.tag = BOX_PARAMETER_BINDING;
    record->header.flags = 0;
    record->parent = parent;
    record->parameter = parameter;
    record->cell = cell;
    record->owner = npl_binding_owner();
    npl_gc_unroot(&cell);
    return (NplVal)(uintptr_t)record | TAG_BOXED;
}

static void cache_parent_consistency(void)
{
    NplVal p = npl_make_parameter(npl_nil(), npl_fixnum(0));
    NplVal q = npl_make_parameter(npl_nil(), npl_fixnum(0));
    NplVal outer = binding(npl_nil(), p, 10);
    NplVal inner = binding(outer, q, 20);
    NplVal old_outer = binding(npl_nil(), p, 99);
    NplVal old_inner = binding(old_outer, q, 77);
    NplVal cache = npl_nil();
    npl_gc_root(&cache);
    npl_parameter_cache_put(&cache, NULL, inner, old_inner);
    NplVal baseline;
    NplVal result = npl_parameter_localize_chain(
        inner, &cache, NULL, 0, 0, 1, &baseline);
    NplParameterBinding *local = (NplParameterBinding *)npl_header(result);
    NplParameterBinding *cached = (NplParameterBinding *)npl_header(old_inner);
    check(local->parent == npl_parameter_cache_find(cache, outer),
          "cache hit retained a stale parent");
    check(cached->parent == old_outer, "reparenting mutated a captured chain");
    check(npl_parameter_cell_value(local->cell) == npl_fixnum(77),
          "reparenting lost a previous local mutation");
    npl_parameter_cell_set(local->cell, npl_fixnum(78));
    check(npl_parameter_cell_value(cached->cell) == npl_fixnum(78),
          "reparented aliases lost their mutable cell identity");
    check(npl_parameter_cell_value(
              ((NplParameterBinding *)npl_header(baseline))->cell) == npl_fixnum(10),
          "wrong outer binding selected");
    npl_gc_unroot(&cache);

    /* A source owned by this thread can still need a new topology when an
     * outer node has already been selected from the destination cache. */
    cache = npl_nil();
    npl_gc_root(&cache);
    npl_parameter_cache_put(&cache, NULL, outer, old_outer);
    result = npl_parameter_localize_chain(
        inner, &cache, NULL, 0, 1, 1, &baseline);
    local = (NplParameterBinding *)npl_header(result);
    check(local->parent == old_outer, "source reuse ignored selected parent");
    check(((NplParameterBinding *)npl_header(inner))->parent == outer,
          "source reuse changed a captured chain");
    npl_gc_unroot(&cache);
}

/* The nested frame deliberately keeps only the current iteration's key on
 * its stack. Older iterations must not survive through a context root. */
static void completed_extents(int count)
{
    NplVal p = npl_make_parameter(npl_nil(), npl_fixnum(0));
    NplVal value = npl_fixnum(1);
    NplVal parameters = npl_make_vector(1, &p);
    NplVal values = npl_make_vector(1, &value);
    npl_gc_root(&parameters);
    npl_gc_root(&values);
    for (int i = 0; i < count; i++) {
        NplVal empty = npl_false();
        NplVal key = npl_make_vector(1, &empty);
        npl_gc_root(&key);
        npl_parameters_enter(parameters, values, key);
        npl_parameters_leave(key);
        npl_ctx()->pending_extent_key = npl_nil();
        npl_gc_unroot(&key);
    }
    npl_gc_unroot(&values);
    npl_gc_unroot(&parameters);
}

/* Retain one continuation key while successive logical owners terminate.
 * The key must preserve live entries and discard dead ones on full GC. */
static void retired_extent_owners(void)
{
    NplVal p = npl_make_parameter_kind(npl_fixnum(NPL_PARAMETER_ORDINARY),
                                       npl_nil(), npl_fixnum(0));
    NplVal value = npl_fixnum(1), empty = npl_false();
    NplVal parameters = npl_make_vector(1, &p);
    NplVal values = npl_make_vector(1, &value);
    NplVal key = npl_make_vector(1, &empty);
    npl_gc_root(&parameters);
    npl_gc_root(&values);
    npl_gc_root(&key);
    npl_parameters_enter(parameters, values, key);
    npl_parameters_leave(key);
    NplVal live = ((NplVector *)npl_header(key))->data[0];
    for (int i = 0; i < 200; i++) {
        NplVirtualThread *owner = npl_alloc_object(sizeof(*owner));
        memset(owner, 0, sizeof(*owner));
        owner->header.tag = BOX_VIRTUAL_THREAD;
        owner->id = npl_allocate_thread_id();
        owner->state = NPL_VTHREAD_RUNNING;
        npl_ctx()->logical_thread = owner;
        npl_parameters_enter(parameters, values, key);
        npl_parameters_leave(key);
        owner->state = NPL_VTHREAD_TERMINATED;
        npl_ctx()->logical_thread = NULL;
        npl_gc_collect();
        check(((NplVector *)npl_header(key))->data[0] == live,
              "retained extent kept a terminated owner's entry");
    }
    npl_ctx()->pending_extent_key = npl_nil();
    npl_gc_unroot(&key);
    npl_gc_unroot(&values);
    npl_gc_unroot(&parameters);
}

/* Simulate the allocator giving a later virtual thread the same address. */
static void reused_owner_address(void)
{
    NplVirtualThread owner = {0};
    owner.id = npl_allocate_thread_id();
    npl_ctx()->logical_thread = &owner;
    NplVal p = npl_make_parameter_kind(npl_fixnum(NPL_PARAMETER_THREAD),
                                       npl_nil(), npl_fixnum(10));
    (void)npl_parameter_ref(p);
    NplVal snapshot = npl_parameterization_capture();
    npl_gc_root(&snapshot);
    owner.id = npl_allocate_thread_id();
    npl_ctx()->thread_local_cells = npl_nil();
    (void)npl_thread_cell_install(p, npl_parameter_cell_new(npl_fixnum(20)));
    NplVal saved = npl_parameterization_enter(snapshot);
    check(npl_parameter_ref(p) == npl_fixnum(20), "reused address adopted a foreign cell");
    npl_parameterization_leave(saved);
    npl_ctx()->logical_thread = NULL;
    npl_gc_unroot(&snapshot);
}

int main(void)
{
    npl_runtime_init();
    cache_parent_consistency();
    retired_extent_owners();
    reused_owner_address();
    completed_extents(100);
    npl_gc_collect();
    size_t before = npl_gc_live_objects();
    completed_extents(2000);
    npl_gc_collect();
    check(npl_gc_live_objects() < before + 100,
          "completed uncaptured extents remain reachable");
    puts("parameter_integrity_test: PASS");
    return 0;
}
