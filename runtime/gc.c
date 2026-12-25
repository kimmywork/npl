/*
 * gc.c — stop-the-world conservative mark-sweep collector.
 *
 * Allocator metadata and the mark worklist live in alloc.c. This file owns
 * root discovery (registered roots, saved registers, the active stack) and
 * the object graph: the NplVal fields of each heap object type.
 */

#include "diag.h"
#include "fiber.h"
#include "npl.h"
#include <time.h>
#include "thread-sched.h"
#include <setjmp.h>
#include <sched.h>
#include <stdio.h>
#include <stdlib.h>
#include <errno.h>
#include <stdint.h>
#include <stddef.h>
#include <string.h>

void npl_gc_begin_internal(int minor);
void npl_gc_sweep_minor_internal(void);
void npl_gc_set_poison_internal(int enabled);
size_t npl_gc_verify_heap_internal(void);
void npl_gc_mark_candidate_internal(NplVal value);
void npl_gc_mark_roots_internal(void);
void npl_gc_drain_internal(void);
void npl_gc_sweep_internal(void);
uintptr_t npl_gc_stack_bottom_internal(void);
uintptr_t npl_gc_stack_high_internal(void);

#if defined(__clang__)
__attribute__((noinline, no_sanitize("address", "thread")))
#elif defined(__GNUC__)
__attribute__((noinline, no_sanitize_address))
#endif
static size_t mark_words_impl(uintptr_t begin, uintptr_t end, int check_exact_roots)
{
    if (begin > end) {
        uintptr_t tmp = begin;
        begin = end;
        end = tmp;
    }
    begin = (begin + sizeof(uintptr_t) - 1) & ~(sizeof(uintptr_t) - 1);
    size_t count = 0, exempt_count = 0, bytes = 0, exempt_skipped = 0;
    const uintptr_t *exact = check_exact_roots
        ? npl_gc_exact_root_slots_from_internal(begin, &count) : NULL;
    const uintptr_t *exempt = check_exact_roots
        ? npl_gc_exempt_ranges_from_internal(begin, &exempt_count) : NULL;
    for (uintptr_t address = begin; address + sizeof(uintptr_t) <= end; ) {
        while (exempt_count && exempt[1] <= address) {
            exempt += 2;
            --exempt_count;
        }
        if (exempt_count && address >= exempt[0] &&
            address + sizeof(uintptr_t) <= exempt[1]) {
            uintptr_t jump = exempt[1] & ~(sizeof(uintptr_t) - 1u);
            if (jump > end) jump = end & ~(sizeof(uintptr_t) - 1u);
            if (jump > address) {
                exempt_skipped += (size_t)(jump - address);
                address = jump;
                continue;
            }
        }
        while (count && *exact < address) {
            ++exact;
            --count;
        }
        /* Verified by the registered-slot visitor, not by a conservative
         * load. Do not exclude unproven words outside registered ranges. */
        if (count && *exact == address) {
            address += sizeof(uintptr_t);
            continue;
        }
        uintptr_t candidate;
        memcpy(&candidate, (const void *)address, sizeof(candidate));
        npl_gc_mark_candidate_internal((NplVal)candidate);
        bytes += sizeof(uintptr_t);
        address += sizeof(uintptr_t);
    }
    if (exempt_skipped > 0)
        NPL_DIAG_ADD(stack_exempt_bytes_skipped, exempt_skipped);
    return bytes;
}

static void mark_words(uintptr_t begin, uintptr_t end)
{
    mark_words_impl(begin, end, 1);
}

/* The T1.3 coordinator uses this to scan a parked mutator's C stack and
 * register snapshot with the collector's own conservative word scan. */
size_t npl_gc_mark_words_internal(uintptr_t begin, uintptr_t end)
{
    return mark_words_impl(begin, end, 1);
}

/* Scan heap-copied captured stacks without checking C-stack exact root slots. */
void npl_gc_mark_heap_words_internal(uintptr_t begin, uintptr_t end)
{
    mark_words_impl(begin, end, 0);
}

typedef void (*NplSlotVisitor)(NplVal *slot);
typedef void (*NplSlotVisitorCtx)(NplVal *slot, void *ctx);
typedef void (*NplChildVisitorCtx)(NplVal value, void *ctx);

/* The I/O poller may publish an immediate value while mutators are parked.
 * Visit a snapshot and only forward if that snapshot is still current. */
static void visit_atomic_slot_ctx(NplVal *slot, NplSlotVisitorCtx visit, void *ctx)
{
    NplVal original = __atomic_load_n(slot, __ATOMIC_ACQUIRE);
    NplVal value = original;
    visit(&value, ctx);
    if (value != original)
        __atomic_compare_exchange_n(slot, &original, value, 0,
                                    __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE);
}

/* Every mutable NplVal slot of a boxed object, for forwarding and marking. */
void npl_gc_visit_slots_ctx_internal(NplHeader *header,
                                     NplSlotVisitorCtx visit_slot,
                                     void *ctx)
{
    NplSlotVisitorCtx _vs = visit_slot;
#define visit_slot(s) _vs((s), ctx)
#define visit_atomic_slot(s, fn) visit_atomic_slot_ctx((s), _vs, ctx)
        switch (header->tag) {
        case BOX_BIGNUM:
        case BOX_STRING:
        case BOX_SYMBOL:
        case BOX_KEYWORD:
            break;
        case BOX_RATIONAL: {
            NplRational *rational = (NplRational *)header;
            visit_slot(&(rational->numerator));
            visit_slot(&(rational->denominator));
            break;
        }
        case BOX_COMPLEX: {
            NplComplex *complex = (NplComplex *)header;
            visit_slot(&(complex->real));
            visit_slot(&(complex->imag));
            break;
        }
        case BOX_RECORD:
        case BOX_VECTOR: {
            NplVector *vector = (NplVector *)header;
            for (uint32_t i = 0; i < vector->length; i++)
                visit_slot(&(vector->data[i]));
            break;
        }
        case BOX_CLOSURE: {
            NplClosure *closure = (NplClosure *)header;
            visit_slot(&(closure->environment));
            for (int64_t i = 0; i < closure->capture_count; i++)
                visit_slot(&(closure->captures[i]));
            /* Trailing display-name slot (npl_closure_set_name). */
            visit_slot(&(closure->captures[closure->capture_count]));
            break;
        }
        case BOX_VALUES: {
            NplValues *values = (NplValues *)header;
            for (uint32_t i = 0; i < values->count; i++)
                visit_slot(&(values->data[i]));
            break;
        }
        case BOX_WIND_FRAME: {
            NplWindFrame *frame = (NplWindFrame *)header;
            visit_slot(&(frame->parent));
            visit_slot(&(frame->before));
            visit_slot(&(frame->after));
            visit_slot(&(frame->handler));
            visit_slot(&(frame->parameters));
            visit_slot(&(frame->prompts));
            visit_slot(&(frame->prompt_splices));
            visit_slot(&(frame->parameterization));
            visit_slot(&(frame->segment));
            visit_slot(&(frame->marks));
            visit_slot(&(frame->extent_key));
            break;
        }
        case BOX_DYNAMIC_CONTEXT: {
            NplDynamicContext *context = (NplDynamicContext *)header;
            visit_slot(&(context->wind));
            visit_slot(&(context->handler));
            visit_slot(&(context->parameters));
            visit_slot(&(context->parameter_cells));
            visit_slot(&(context->prompts));
            visit_slot(&(context->prompt_overrides));
            visit_slot(&(context->prompt_splices));
            visit_slot(&(context->parameterization));
            visit_slot(&(context->segment));
            visit_slot(&(context->marks));
            visit_slot(&(context->source_initial_handler));
            break;
        }
        case BOX_PROMPT_FRAME: {
            NplPromptFrame *frame = (NplPromptFrame *)header;
            visit_slot(&(frame->tag));
            visit_slot(&(frame->handler));
            visit_slot(&(frame->escape));
            visit_slot(&(frame->return_));
            visit_slot(&(frame->parent));
            visit_slot(&(frame->origin));
            visit_slot(&(frame->root_context));
            visit_slot(&(frame->root_target));
            break;
        }
        case BOX_CONTINUATION_SEGMENT: {
            NplContinuationSegment *segment =
                (NplContinuationSegment *)header;
            visit_slot(&(segment->closure));
            visit_slot(&(segment->parent));
            visit_slot(&(segment->origin_prompt));
            visit_slot(&(segment->marks));
            uint32_t mc = segment->mark_count;
            if (mc > NPL_SEGMENT_INLINE_MARKS) mc = NPL_SEGMENT_INLINE_MARKS;
            for (uint32_t i = 0; i < mc; i++) {
                visit_slot(&(segment->mark_keys[i]));
                visit_slot(&(segment->mark_vals[i]));
            }
            break;
        }
        case BOX_CONTINUATION_GRAFT: {
            NplContinuationGraft *graft = (NplContinuationGraft *)header;
            visit_slot(&(graft->procedure));
            visit_slot(&(graft->arguments));
            visit_slot(&(graft->prompt));
            visit_slot(&(graft->target));
            visit_slot(&(graft->splice));
            break;
        }
        case BOX_ROOT_ABORT: {
            NplRootAbort *abort = (NplRootAbort *)header;
            visit_slot(&(abort->prompt));
            visit_slot(&(abort->handler));
            visit_slot(&(abort->arguments));
            break;
        }
        case BOX_CONTINUATION: {
            NplContinuation *continuation = (NplContinuation *)header;
            visit_slot(&(continuation->procedure));
            visit_slot(&(continuation->kind));
            visit_slot(&(continuation->origin));
            visit_slot(&(continuation->tag));
            visit_slot(&(continuation->prompts));
            visit_slot(&(continuation->graft));
            visit_slot(&(continuation->segment));
            visit_slot(&(continuation->prompt_splices));
            break;
        }
        case BOX_VIRTUAL_THREAD: {
            NplVirtualThread *vt = (NplVirtualThread *)header;
            visit_slot(&(vt->name));
            visit_slot(&(vt->end_result));
            visit_slot(&(vt->end_exception));
            visit_slot(&(vt->thunk));
            visit_slot(&(vt->root));
            visit_slot(&(vt->continuation));
            visit_slot(&(vt->work));
            visit_atomic_slot(&vt->resume_value, visit_slot);
            visit_slot(&(vt->wind));
            visit_slot(&(vt->handler));
            visit_slot(&(vt->parameters));
            visit_slot(&(vt->pending_extent_key));
            visit_slot(&(vt->initial_handler));
            visit_slot(&(vt->prompts));
            visit_slot(&(vt->prompt_overrides));
            visit_slot(&(vt->prompt_splices));
            visit_slot(&(vt->parameterization));
            visit_slot(&(vt->parameter_cells));
            visit_slot(&(vt->thread_cells));
            visit_slot(&(vt->default_prompt));
            visit_slot(&(vt->segment));
            visit_slot(&(vt->marks));
            break;
        }
        case BOX_WIND_TRANSITION: {
            NplWindTransition *transition = (NplWindTransition *)header;
            visit_slot(&(transition->target));
            visit_slot(&(transition->target_handler));
            visit_slot(&(transition->continuation));
            visit_slot(&(transition->value));
            visit_slot(&(transition->entering));
            visit_slot(&(transition->context));
            visit_slot(&(transition->target_parameters));
            visit_slot(&(transition->target_prompts));
            visit_slot(&(transition->target_prompt_overrides));
            visit_slot(&(transition->target_prompt_splices));
            visit_slot(&(transition->target_parameterization));
            visit_slot(&(transition->target_segment));
            visit_slot(&(transition->target_marks));
            visit_slot(&(transition->cache));
            uint32_t count = transition->exit_count + transition->entry_count;
            for (uint32_t i = 0; i < count; i++)
                visit_slot(&(transition->frames[i]));
            break;
        }
        case BOX_HANDLER_FRAME: {
            NplHandlerFrame *frame = (NplHandlerFrame *)header;
            visit_slot(&(frame->parent));
            visit_slot(&(frame->procedure));
            break;
        }
        case BOX_RAISE_CONTEXT: {
            NplRaiseContext *context = (NplRaiseContext *)header;
            visit_slot(&(context->frame));
            visit_slot(&(context->continuation));
            visit_slot(&(context->value));
            break;
        }
        case BOX_PARAMETER: {
            NplParameter *parameter = (NplParameter *)header;
            visit_slot(&(parameter->converter));
            visit_slot(&(parameter->value));
            break;
        }
        case BOX_PARAMETER_CELL: {
            NplParameterCell *cell = (NplParameterCell *)header;
            visit_slot(&(cell->value));
            break;
        }
        case BOX_THREAD_LOCAL: {
            NplThreadLocal *local = (NplThreadLocal *)header;
            visit_slot(&(local->value));
            break;
        }
        case BOX_CAPTURED_STACK: {
            NplCapturedStack *cap = (NplCapturedStack *)header;
            visit_slot(&(cap->stack_bv));
            visit_slot(&(cap->handles));
            visit_slot(&(cap->wind));
            visit_slot(&(cap->handler));
            visit_slot(&(cap->parameters));
            visit_slot(&(cap->prompts));
            visit_slot(&(cap->prompt_overrides));
            visit_slot(&(cap->prompt_splices));
            visit_slot(&(cap->parameterization));
            visit_slot(&(cap->parameter_cells));
            visit_slot(&(cap->thread_cells));
            visit_slot(&(cap->default_prompt));
            visit_slot(&(cap->marks));
            break;
        }
        case BOX_PARAMETER_BINDING: {
            NplParameterBinding *binding = (NplParameterBinding *)header;
            visit_slot(&(binding->parent));
            visit_slot(&(binding->parameter));
            visit_slot(&(binding->cell));
            break;
        }
        case BOX_PARAMETER_CONTEXT: {
            NplParameterContext *context = (NplParameterContext *)header;
            visit_slot(&(context->parameter));
            visit_slot(&(context->continuation));
            break;
        }
        case BOX_PARAMETERIZATION: {
            NplParameterization *parameterization =
                (NplParameterization *)header;
            visit_slot(&(parameterization->bindings));
            visit_slot(&(parameterization->cells));
            visit_slot(&(parameterization->mapping));
            visit_slot(&(parameterization->thread_parameters));
            visit_slot(&(parameterization->thread_cells));
            visit_slot(&(parameterization->previous));
            break;
        }
        case BOX_PROMISE: {
            NplPromise *promise = (NplPromise *)header;
            visit_slot(&(promise->value));
            break;
        }
        case BOX_PROMISE_CONTEXT: {
            NplPromiseContext *context = (NplPromiseContext *)header;
            visit_slot(&(context->root));
            visit_slot(&(context->current));
            visit_slot(&(context->continuation));
            break;
        }
        case BOX_HASHTABLE: {
            NplHashTable *table = (NplHashTable *)header;
            visit_slot(&(table->entries));
            visit_slot(&(table->equivalence));
            visit_slot(&(table->hash));
            break;
        }
        case BOX_POINTER: {
            NplPointer *pointer = (NplPointer *)header;
            visit_slot(&(pointer->block));
            break;
        }
        case BOX_PORT: {
            NplPort *port = (NplPort *)header;
            visit_slot(&(port->buffer));
            visit_slot(&(port->reader_state));
            break;
        }
        case BOX_THREAD: {
            NplThread *thread = (NplThread *)header;
            visit_slot(&(thread->name));
            visit_slot(&(thread->specific));
            visit_slot(&(thread->end_result));
            visit_slot(&(thread->end_exception));
            visit_slot(&(thread->owned_mutexes));
            visit_slot(&(thread->thunk));
            visit_slot(&(thread->parameters));
            visit_slot(&(thread->parameterization));
            visit_slot(&(thread->thread_cells));
            break;
        }
        case BOX_MUTEX: {
            NplMutex *mutex = (NplMutex *)header;
            visit_slot(&(mutex->name));
            visit_slot(&(mutex->specific));
            visit_slot(&(mutex->owner));
            visit_slot(&(mutex->waiters));
            break;
        }
        case BOX_CONDVAR: {
            NplCondvar *cv = (NplCondvar *)header;
            visit_slot(&(cv->name));
            visit_slot(&(cv->specific));
            visit_slot(&(cv->waiters));
            break;
        }
        case BOX_THREAD_EXCEPTION: {
            NplThreadException *exc = (NplThreadException *)header;
            visit_slot(&(exc->reason));
            break;
        }
        case BOX_TIME:
            break;
        case BOX_ATOMIC_FLAG:
        case BOX_ATOMIC_FXBOX:
            break;
        case BOX_ATOMIC_BOX: {
            NplAtomicBox *box = (NplAtomicBox *)header;
            visit_slot(&(box->value));
            break;
        }
        case BOX_ATOMIC_PAIR: {
            NplAtomicPair *pair = (NplAtomicPair *)header;
            visit_slot(&(pair->first));
            visit_slot(&(pair->second));
            break;
        }
        default:
            break;
        }
}


#undef visit_slot
#undef visit_atomic_slot

static void slot_noctx_adapter(NplVal *slot, void *ctx)
{
    ((NplSlotVisitor)(uintptr_t)ctx)(slot);
}

void npl_gc_visit_slots_internal(NplHeader *header, NplSlotVisitor visit_slot)
{
    npl_gc_visit_slots_ctx_internal(header, slot_noctx_adapter,
                                    (void *)(uintptr_t)visit_slot);
}

typedef struct {
    NplChildVisitorCtx visit;
    void *ctx;
} ChildCtxAdapter;

static void slot_to_child_ctx_adapter(NplVal *slot, void *raw)
{
    ChildCtxAdapter *a = (ChildCtxAdapter *)raw;
    a->visit(*slot, a->ctx);
}

void npl_gc_visit_children_ctx_internal(NplHeader *header,
                                        NplChildVisitorCtx visit,
                                        void *ctx)
{
    if (header->tag == BOX_STRING || header->tag == BOX_SYMBOL ||
        header->tag == BOX_KEYWORD) {
        visit(npl_string_owned_buffer_internal((const NplString *)header), ctx);
        return;
    }
    ChildCtxAdapter adapter = { visit, ctx };
    npl_gc_visit_slots_ctx_internal(header, slot_to_child_ctx_adapter, &adapter);
}

static void child_noctx_adapter(NplVal value, void *ctx)
{
    ((NplChildVisitor)(uintptr_t)ctx)(value);
}

void npl_gc_visit_children_internal(NplHeader *header, NplChildVisitor visit)
{
    npl_gc_visit_children_ctx_internal(header, child_noctx_adapter,
                                       (void *)(uintptr_t)visit);
}

/* NPL_GC_VERIFY=N (N >= 1): at every Nth collection, check before it that
 * each old object holding a young pointer is in the remembered set (a miss
 * is a store that skipped npl_gc_write_barrier), and after it that no live
 * object holds a freed one. Freed young objects are poisoned at every
 * collection, so a dangling reference also fails between checks. Exit 70
 * on a failure. Each check scans the whole heap. */
static int verify_due(void)
{
    static long interval = -1;
    static long count = 0;
    if (interval < 0) {
        const char *text = getenv("NPL_GC_VERIFY");
        char *end = NULL;
        /* strtol reports overflow only through errno; without this check an
 * out-of-range NPL_GC_VERIFY clamps to LONG_MAX/LONG_MIN instead of
 * being rejected. */
        errno = 0;
        interval = text && *text ? strtol(text, &end, 10) : 0;
        if (errno != 0 || interval < 0 || (end && *end != '\0')) interval = 0;
        npl_gc_set_poison_internal(interval > 0);
    }
    return interval > 0 && ++count % interval == 0;
}

static void verify_failed(size_t count, const char *what)
{
    fprintf(stderr, "npl gc verify: %zu %s\n", count, what);
    exit(70);
}

static void collect(int minor)
{
    uintptr_t stack_marker = 0;
    /* Scan to the real stack top, not the attach-time marker: the marker
     * sits below this thread's caller frames, so scanning only to it would
     * miss the very locals holding unrooted values across the collection. */
    uintptr_t stack_bottom = npl_gc_stack_high_internal();
    jmp_buf registers;
    int verify;

    /* Only one collector at a time. A losing collector retries at a
 * safepoint, so it parks instead of blocking unparked on the mutex while
 * the winner waits for all mutators to park. Request the world stop
 * BEFORE the heap lock: a mutator polls before it ever needs the heap
 * lock, so that wait can never deadlock on the heap mutex. */
    while (!npl_try_collect_lock()) {
        npl_safepoint_poll();
        sched_yield();
    }
    if (minor && !npl_gc_minor_due_internal()) {
        npl_collect_unlock();
        return;
    }
    struct timespec stw_begin;
    clock_gettime(CLOCK_MONOTONIC, &stw_begin);
    npl_gc_stop_world();
    npl_heap_lock();

    verify = verify_due();
    if (verify) {
        size_t missed = npl_gc_verify_barriers(1);
        if (missed != 0) verify_failed(missed, "missed write barriers");
    }
    npl_gc_begin_internal(minor);
    npl_gc_prepare_exact_root_slots_internal();
    npl_gc_mark_roots_internal();
    /* Every other mutator is parked with a published stack pointer and
 * callee-saved register snapshot; scan those before draining. */
    npl_gc_mark_parked_stacks();

    /* The collector's own callee-saved registers and C stack. */
    if (setjmp(registers) == 0) {
        uintptr_t reg_begin = (uintptr_t)(const void *)&registers;
        uintptr_t reg_end = reg_begin + sizeof(registers);
        mark_words(reg_begin, reg_end);
    }

    if (stack_bottom)
        mark_words((uintptr_t)(void *)&stack_marker, stack_bottom);
    npl_gc_mark_suspended_fiber_parents_internal(npl_ctx());
    npl_gc_drain_internal();
    if (minor) npl_gc_sweep_minor_internal();
    else npl_gc_sweep_internal();
    if (verify) {
        size_t dangling = npl_gc_verify_heap_internal();
        if (dangling != 0) verify_failed(dangling, "references to freed objects");
    }

    npl_heap_unlock();
    if (npl_diag_stats) {
        struct timespec stw_end;
        clock_gettime(CLOCK_MONOTONIC, &stw_end);
        uint64_t micros =
            (uint64_t)(stw_end.tv_sec - stw_begin.tv_sec) * 1000000u +
            (uint64_t)((stw_end.tv_nsec - stw_begin.tv_nsec) / 1000);
        NPL_DIAG_ADD(stw_micros_total, micros);
        NPL_DIAG_MAX(stw_micros_max, micros);
    }
    npl_gc_start_world();
    npl_collect_unlock();
}

void npl_gc_collect(void) { collect(0); }

/* The nursery is full: collect young objects only (alloc.c). */
void npl_gc_collect_minor_internal(void) { collect(1); }

void npl_gc_maybe_collect(void)
{
    if (npl_gc_allocated() >= npl_gc_threshold()) npl_gc_collect();
}
