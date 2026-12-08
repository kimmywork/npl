/*
 * parameter-localize.c — legacy parameter-chain cloning and localization
 * for thread creation and continuation transfer.
 *
 * D split this out of dynamic-context.c: the wind/context transfer keeps
 * the per-extent mapping and transfer state, while this file owns the
 * iterative clone and the (source . localized-copy) cache. The chain
 * direction is head = innermost binding; a continuation re-entry must reuse
 * the same destination nodes so a setter in a before/after thunk is visible
 * to the continuation body.
 */
#include "npl.h"
#include "thread.h"
#include "thread-sched.h"
#include "parameter-localize.h"
#include <stdlib.h>

#define CTX npl_ctx()

static NplVal boxed(void *header)
{
    return (NplVal)(uintptr_t)header | TAG_PTR;
}

/* A virtual thread keeps the SAME owner identity across carrier migration,
 * so migration itself needs no re-stamping. The owner is per logical
 * thread, not per carrier. */
uintptr_t npl_binding_owner(void)
{
    NplVirtualThread *logical = CTX->logical_thread;
    return logical ? logical->id : CTX->id;
}

/* Iterative, order-preserving clone: a deeply nested parameterize chain
 * lives on the heap, so a recursive C clone could overflow the stack. */
static NplVal clone_parameter_bindings(NplVal source)
{
    uint32_t length = 0;
    for (NplVal rest = source;
         npl_is_ptr(rest) &&
         npl_header(rest)->tag == BOX_PARAMETER_BINDING;
         rest = ((NplParameterBinding *)npl_header(rest))->parent)
        length++;
    if (length == 0) return npl_nil();
    NplVal *nodes = (NplVal *)malloc((size_t)length * sizeof(NplVal));
    if (!nodes) npl_runtime_oom_internal();
    /* The loop below allocates (and polls); a cancellation longjmp must not
 * leak this C buffer. Register it with the cleanup stack. */
    npl_cleanup_push(free, nodes);
    uint32_t index = 0;
    for (NplVal rest = source;
         npl_is_ptr(rest) &&
         npl_header(rest)->tag == BOX_PARAMETER_BINDING;
         rest = ((NplParameterBinding *)npl_header(rest))->parent)
        nodes[index++] = rest;

    NplVal parent = npl_nil();
    npl_gc_root(&parent);
    for (uint32_t i = length; i > 0; i--) {
        NplParameterBinding *src =
            (NplParameterBinding *)npl_header(nodes[i - 1]);
        NplVal cell = npl_parameter_cell_new(
            npl_parameter_cell_value(src->cell));
        npl_gc_root(&cell);
        NplParameterBinding *copy = (NplParameterBinding *)
            npl_alloc_object(sizeof(NplParameterBinding));
        copy->header.tag = BOX_PARAMETER_BINDING;
        copy->header.flags = 0;
        copy->parent = parent;
        copy->parameter = src->parameter;
        copy->cell = cell;
        copy->owner = npl_binding_owner();
        parent = boxed(copy);
        npl_gc_unroot(&cell);
    }
    npl_gc_unroot(&parent);
    npl_cleanup_pop();
    free(nodes);
    return parent;
}

NplVal npl_clone_parameter_bindings(NplVal chain)
{
    return clone_parameter_bindings(chain);
}

static uint32_t binding_chain_length(NplVal source)
{
    uint32_t length = 0;
    for (NplVal rest = source;
         npl_is_ptr(rest) &&
         npl_header(rest)->tag == BOX_PARAMETER_BINDING;
         rest = ((NplParameterBinding *)npl_header(rest))->parent)
        length++;
    return length;
}

int npl_parameter_chain_owned(NplVal source)
{
    uintptr_t owner = npl_binding_owner();
    for (NplVal rest = source;
         npl_is_ptr(rest) &&
         npl_header(rest)->tag == BOX_PARAMETER_BINDING;
         rest = ((NplParameterBinding *)npl_header(rest))->parent) {
        if (((NplParameterBinding *)npl_header(rest))->owner != owner)
            return 0;
    }
    return 1;
}

void npl_parameter_cache_put(NplVal *cache, void *owner, NplVal src,
                             NplVal copy)
{
    NplVal entry = npl_cons(src, copy);
    NplVal pair = npl_cons(entry, *cache);
    *cache = pair;
    if (owner) npl_gc_write_barrier(owner, pair);
}

NplVal npl_parameter_cache_find(NplVal cache, NplVal src)
{
    for (NplVal rest = cache;
         npl_is_ptr(rest) && npl_header(rest)->tag == BOX_PAIR;
         rest = npl_pair_ptr(rest)->cdr) {
        NplVal entry = npl_pair_ptr(rest)->car;
        if (npl_pair_ptr(entry)->car == src)
            return npl_pair_ptr(entry)->cdr;
    }
    return npl_nil();
}

static NplVal make_local_binding(NplVal src, NplVal parent, int share_cell)
{
    NplParameterBinding *s = (NplParameterBinding *)npl_header(src);
    NplVal cell = share_cell ? s->cell :
        npl_parameter_cell_new(npl_parameter_cell_value(s->cell));
    npl_gc_root(&cell);
    NplParameterBinding *copy = (NplParameterBinding *)
        npl_alloc_object(sizeof(NplParameterBinding));
    copy->header.tag = BOX_PARAMETER_BINDING;
    copy->header.flags = 0;
    copy->parent = parent;
    copy->parameter = s->parameter;
    copy->cell = cell;
    copy->owner = npl_binding_owner();
    npl_gc_unroot(&cell);
    return boxed(copy);
}

NplVal npl_parameter_localize_chain(NplVal source, NplVal *cache,
                                    void *owner, int seed, int reuse_source,
                                    uint32_t binding_count,
                                    NplVal *baseline_out)
{
    uint32_t length = binding_chain_length(source);
    NplVal *nodes = (NplVal *)malloc(
        (size_t)(length ? length : 1) * sizeof(NplVal));
    if (!nodes) npl_runtime_oom_internal();
    npl_cleanup_push(free, nodes);
    uint32_t index = 0;
    for (NplVal rest = source;
         npl_is_ptr(rest) &&
         npl_header(rest)->tag == BOX_PARAMETER_BINDING;
         rest = ((NplParameterBinding *)npl_header(rest))->parent)
        nodes[index++] = rest;

    NplVal parent_copy = npl_nil();
    NplVal head_copy = npl_nil();
    for (uint32_t i = length; i > 0; i--) {
        NplVal src = nodes[i - 1];
        NplVal copy = seed ? npl_nil() : npl_parameter_cache_find(*cache, src);
        if (npl_is_nil(copy)) {
            copy = reuse_source ? src : make_local_binding(src, parent_copy, 0);
            if (((NplParameterBinding *)npl_header(copy))->parent != parent_copy)
                copy = make_local_binding(copy, parent_copy, 1);
            npl_parameter_cache_put(cache, owner, src, copy);
        } else if (((NplParameterBinding *)npl_header(copy))->parent != parent_copy) {
            /* Preserve local mutations without altering another captured chain. */
            copy = make_local_binding(copy, parent_copy, 1);
            npl_parameter_cache_put(cache, owner, src, copy);
        }
        parent_copy = copy;
        head_copy = copy;
    }
    npl_cleanup_pop();
    free(nodes);

    NplVal baseline = head_copy;
    for (uint32_t i = 0; i < binding_count &&
         npl_is_ptr(baseline) &&
         npl_header(baseline)->tag == BOX_PARAMETER_BINDING; i++)
        baseline = ((NplParameterBinding *)npl_header(baseline))->parent;
    *baseline_out = baseline;
    return head_copy;
}
