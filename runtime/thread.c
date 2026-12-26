/*
 * thread.c — native TLS current context and the process-wide registry.
 *
 * T1 foundation: one NplThreadContext per native thread, one native TLS slot
 * pointing at it, and an explicit registry that the conservative collector can
 * enumerate. TLS itself is not a GC root; the NplVal fields of a context are
 * registered as roots on the thread that owns them.
 *
 * Runtime C stays C99. The one-time init and the registry use GCC/Clang
 * __sync builtins, so no libpthread link flag is required for this increment;
 * pthread_self() is in libc on Darwin and on glibc >= 2.34 (the CI hosts).
 * T1.3 replaces the spinlock with the stop-the-world coordinator's mutex.
 */

#define _POSIX_C_SOURCE 200809L

#include "diag.h"
#include "thread.h"
#include "heap.h"
#ifdef _WIN32
#include "os-win32.h"
#endif
#include <pthread.h>
#include <stdlib.h>
#include <string.h>

#define CTX npl_ctx()

#define NPL_THREAD_SA(name, cond) typedef char npl_tsa_##name[(cond) ? 1 : -1]
NPL_THREAD_SA(ctx_roots, offsetof(NplThreadContext, roots) == 104);
NPL_THREAD_SA(ctx_root_count, offsetof(NplThreadContext, root_count) == 112);
NPL_THREAD_SA(ctx_root_capacity, offsetof(NplThreadContext, root_capacity) == 116);
/* Compiled programs register one root per global slot; start with room. */
#define NPL_ROOTS_INITIAL 256

/* One current context per OS thread. */
NPL_TLS NplThreadContext *npl_tls_current_context = NULL;

/* Process-wide registry, guarded by a spinlock .
 * No `volatile`: every access goes through __sync_ and __atomic_ builtins, which
 * supply the ordering. volatile would add no synchronisation. */
static NplThreadContext *g_registry = NULL;
static int g_registry_lock = 0;
static int g_thread_count = 0;

int npl_thread_diag_attached(void)
{
    return __sync_fetch_and_add(&g_thread_count, 0);
}
static uint64_t g_next_thread_id = 1;

uint64_t npl_allocate_thread_id(void)
{
    return __sync_fetch_and_add(&g_next_thread_id, 1);
}

static void lock_registry(void)
{
    while (__sync_lock_test_and_set(&g_registry_lock, 1)) {
        /* spin: registry operations are short and never allocate */
    }
}

static void unlock_registry(void)
{
    __sync_lock_release(&g_registry_lock);
}

static void init_context(NplThreadContext *context, uintptr_t stack_bottom)
{
    memset(context, 0, sizeof(*context));
    context->native_handle = (uintptr_t)pthread_self();
    context->id = npl_allocate_thread_id();
    context->attached = 1;
#ifdef _WIN32
    npl_win32_stack_bounds(&context->stack_low, &context->stack_high);
    if (context->stack_high && stack_bottom > context->stack_high)
        stack_bottom = context->stack_high;
#endif
    context->stack_bottom = stack_bottom;
    /* Dynamic chains start empty; each thread owns its own bindings. */
    context->current_wind = npl_nil();
    context->current_handler = npl_nil();
    context->current_parameters = npl_nil();
    context->pending_extent_key = npl_nil();
    context->initial_handler = npl_nil();
    context->parameter_cells = npl_nil();
    context->thread_local_cells = npl_nil();
    context->current_prompts = npl_nil();
    context->prompt_overrides = npl_nil();
    context->prompt_splices = npl_nil();
    context->current_parameterization = npl_nil();
    context->default_prompt = npl_nil();
    context->current_segment = npl_nil();
    context->marks = npl_nil();
    context->program_jump = NULL;
    context->program_result = npl_nil();
    context->mount_jump = NULL;
    context->current_thread_object = npl_nil();
    context->cleanup = NULL;
    context->cleanup_depth = 0;
    context->held_locks = context->held_locks_inline;
    context->held_locks_capacity = 32;
    context->tlab_cursor = NULL;
    context->tlab_limit = NULL;
    context->tlab_chunk = NULL;
    context->tlab_region = NPL_TLAB_NONE;
    context->tlab_bytes = 0;
    context->tlab_objects = 0;
    context->next_segment_id = 1;
    context->next_wind_id = 1;
    context->next_escape_id = 1;
    context->next_sync_id = 1;
}

static NplThreadContext *attach_context(uintptr_t stack_bottom)
{
    NplThreadContext *context =
        (NplThreadContext *)calloc(1, sizeof(*context));
    if (!context) npl_runtime_oom_internal();
    init_context(context, stack_bottom);

    /* Publish the TLS pointer before registering roots: npl_gc_root resolves
 * the current context through it. */
    npl_tls_current_context = context;
    NPL_EXEC_CTX_SET((uintptr_t)context);
    npl_stack_init_internal(stack_bottom);
    npl_gc_root(&context->current_wind);
    npl_gc_root(&context->current_handler);
    npl_gc_root(&context->current_parameters);
    npl_gc_root(&context->pending_extent_key);
    npl_gc_root(&context->initial_handler);
    npl_gc_root(&context->parameter_cells);
    npl_gc_root(&context->thread_local_cells);
    npl_gc_root(&context->current_prompts);
    npl_gc_root(&context->prompt_overrides);
    npl_gc_root(&context->prompt_splices);
    npl_gc_root(&context->current_parameterization);
    npl_gc_root(&context->default_prompt);
    npl_gc_root(&context->current_segment);
    npl_gc_root(&context->marks);
    npl_gc_root(&context->program_result);
    npl_gc_root(&context->current_thread_object);

    lock_registry();
    context->next = g_registry;
    g_registry = context;
    __sync_fetch_and_add(&g_thread_count, 1);
    unlock_registry();
    /* Coordinator lock is separate from the registry spinlock; take it
 * outside the registry walk to avoid a lock-order inversion. */
    npl_coordinator_attach_internal(context);
    return context;
}

NplThreadContext *npl_current_context(void)
{
    NplThreadContext *context = npl_tls_current_context;
    if (context) return context;
    /* Implicit attach for C paths that reach the runtime before an explicit
 * npl_thread_attach. The bound is an approximation of this thread's
 * oldest active frame; T1.3 records exact bounds at safepoints. */
    uintptr_t marker = 0;
    return attach_context((uintptr_t)(void *)&marker + sizeof(marker));
}

NplThreadContext *npl_thread_attach(void)
{
    /* An implicit attach (npl_current_context) may already have registered a
 * context for this thread. Reuse it instead of replacing the TLS pointer
 * and inserting a second registry entry that detach would leave behind. */
    if (npl_tls_current_context) return npl_tls_current_context;
    uintptr_t marker = 0;
    return attach_context((uintptr_t)(void *)&marker + sizeof(marker));
}

NplThreadContext *npl_thread_init_internal(uintptr_t stack_bottom)
{
    /* A lazy attach may already have created the primordial thread's context;
 * reuse it, but publish the authoritative stack bound from main. */
    if (npl_tls_current_context) {
        npl_tls_current_context->stack_bottom = stack_bottom;
        return npl_tls_current_context;
    }
    return attach_context(stack_bottom);
}

/* a created thread knows the top of its own C stack (thread_entry's
 * frame), which is the correct conservative-scan bound for that pthread. */
NplThreadContext *npl_thread_attach_exact(uintptr_t stack_bottom)
{
    if (npl_tls_current_context) {
        npl_tls_current_context->stack_bottom = stack_bottom;
        return npl_tls_current_context;
    }
    return attach_context(stack_bottom);
}

void npl_thread_detach(void)
{
    NplThreadContext *context = npl_tls_current_context;
    if (!context) return;

    /* Seal the buffer and hand the remembered set over while this thread is
     * still in the registry and still counted as a mutator. Doing it after
     * the registry removal opens a collection window in which the collector
     * neither scans this context nor sees its entries in the orphan list, so
     * a minor collection could miss a young object reachable only from one of
     * them, and a full collection could sweep a dead old object and then
     * receive its address through the orphan list. */
    npl_heap_retire_current();
    if (context->remembered_count > 0) {
        npl_heap_lock();
        npl_gc_take_remembered_internal(context->remembered,
                                        context->remembered_count);
        npl_heap_unlock();
    }
    free(context->remembered);
    context->remembered = NULL;
    context->remembered_count = 0;
    context->remembered_capacity = 0;

    lock_registry();
    NplThreadContext **link = &g_registry;
    while (*link && *link != context) link = &(*link)->next;
    if (*link) {
        *link = context->next;
        __sync_fetch_and_sub(&g_thread_count, 1);
    }
    unlock_registry();
    npl_coordinator_detach_internal(context);

    /* A detached foreign thread must not retain NPL values. Clear the
 * dynamic chains and release the per-thread root array. */
    context->attached = 0;
    context->current_wind = npl_nil();
    context->current_handler = npl_nil();
    context->current_parameters = npl_nil();
    context->pending_extent_key = npl_nil();
    context->initial_handler = npl_nil();
    context->parameter_cells = npl_nil();
    context->thread_local_cells = npl_nil();
    context->current_prompts = npl_nil();
    context->prompt_overrides = npl_nil();
    context->prompt_splices = npl_nil();
    context->current_parameterization = npl_nil();
    context->default_prompt = npl_nil();
    context->current_segment = npl_nil();
    context->marks = npl_nil();
    context->program_jump = NULL;
    context->program_result = npl_nil();
    context->mount_jump = NULL;
    /* A detached foreign thread must not leave scratch buffers behind. */
    npl_cleanup_release_all();
    context->tail_context = NULL;
    context->sync_frame = NULL;
    npl_handle_free_thread_blocks_internal(context);
    free(context->roots);
    context->roots = NULL;
    context->root_count = 0;
    context->root_capacity = 0;
    free(context->exempt_frames);
    context->exempt_frames = NULL;
    context->exempt_count = 0;
    context->exempt_capacity = 0;
    if (context->held_locks && context->held_locks != context->held_locks_inline)
        free(context->held_locks);
    context->held_locks = NULL;
    context->held_locks_capacity = 0;
    npl_tls_current_context = NULL;
    NPL_EXEC_CTX_SET(0);
    free(context);
}

void npl_thread_foreach(NplThreadVisitor visit, void *data)
{
    if (!visit) return;
    /* The visitor marks GC candidates; it must not attach or detach threads.
 * Concurrent attach/detach is serialized by the same lock, so the list is
 * stable for the duration of the walk. */
    lock_registry();
    for (NplThreadContext *context = g_registry; context;
         context = context->next)
        visit(context, data);
    unlock_registry();
}

int npl_thread_count(void)
{
    return __atomic_load_n(&g_thread_count, __ATOMIC_RELAXED);
}

/* ---- Conservative scan bound ----
 * These are context accessors, not allocator state: the collector scans
 * [saved_stack_pointer, stack_bottom) and a longjmp landing restores the
 * bound it saved. */

uintptr_t npl_gc_swap_stack_bottom(uintptr_t stack_bottom)
{
    NplThreadContext *context = CTX;
    uintptr_t previous = context->stack_bottom;
#ifdef _WIN32
    /* On Windows, stack_high is the authoritative OS stack limit from
     * GetCurrentThreadStackLimits. On Unix, stack_high is only the init
     * marker and older host frames (e.g. trampoline re-entry) may lie above. */
    if (context->stack_high && stack_bottom > context->stack_high)
        stack_bottom = context->stack_high;
#endif
    context->stack_bottom = stack_bottom;
    return previous;
}

uintptr_t npl_gc_stack_bottom_internal(void)
{
    return CTX->stack_bottom;
}

/* The top of the calling thread's stack, from the OS stack bounds
 * (stack.c). A collector scanning its own stack must reach this, not the
 * attach-time marker: npl_thread_attach and runtime_init_once both take
 * their marker from a frame BELOW the caller's, so scanning only up to
 * stack_bottom would miss the caller's locals — including any unrooted
 * NplVal it holds across the collection. */
uintptr_t npl_gc_stack_high_internal(void)
{
    NplThreadContext *context = CTX;
    if (context->fiber_stack_top) return context->fiber_stack_top;
    if (context->stack_os_top > context->stack_bottom)
        return context->stack_os_top;
    return context->stack_bottom;
}

/* ---- Per-thread GC root stack ----
 * These used to be process-global in alloc.c. The root stack is owned by the
 * calling thread's context, so register/unregister and the longjmp
 * save/restore protocol all act on that one stack. */

/* ---- longjmp-safe C scratch buffers ---- */

void npl_cleanup_push(void (*function)(void *), void *argument)
{
    NplCleanupFrame *frame = (NplCleanupFrame *)malloc(sizeof(*frame));
    if (!frame) npl_runtime_oom_internal();
    frame->function = function;
    frame->argument = argument;
    frame->previous = CTX->cleanup;
    CTX->cleanup = frame;
    CTX->cleanup_depth++;
}

void npl_cleanup_pop(void)
{
    NplCleanupFrame *frame = CTX->cleanup;
    if (!frame) return;
    CTX->cleanup = frame->previous;
    CTX->cleanup_depth--;
    free(frame);
}

int npl_cleanup_depth(void)
{
    return CTX->cleanup_depth;
}

/* Unwind only the frames registered since `depth` was captured. A caught
 * reader error must not free scratch buffers owned by surviving callers. */
void npl_cleanup_release_to(int depth)
{
    NplThreadContext *context = CTX;
    while (context->cleanup && context->cleanup_depth > depth) {
        NplCleanupFrame *frame = context->cleanup;
        context->cleanup = frame->previous;
        context->cleanup_depth--;
        frame->function(frame->argument);
        free(frame);
    }
}

void npl_cleanup_release_all(void)
{
    npl_cleanup_release_to(0);
}

void npl_gc_root(NplVal *root)
{
    NplThreadContext *context = CTX;
    if (context->root_count == context->root_capacity) {
        int capacity = context->root_capacity ? context->root_capacity * 2
                                              : NPL_ROOTS_INITIAL;
        NplVal **roots = (NplVal **)realloc(
            context->roots, (size_t)capacity * sizeof(NplVal *));
        if (!roots) npl_runtime_oom_internal();
        context->roots = roots;
        context->root_capacity = capacity;
    }
    context->roots[context->root_count++] = root;
}

/* Compiler-emitted tables and their slots are static. They belong to the
 * program, not the thread that happens to run a module initializer. */
typedef struct NplGlobalRootSlice {
    struct NplGlobalRootSlice *next;
    NplVal *const *slots;
    int64_t count;
} NplGlobalRootSlice;

static NplGlobalRootSlice *g_global_root_slices;

void npl_gc_register_roots_slice(NplVal *const *roots, int64_t count)
{
    if (!roots || count <= 0) return;
    NplGlobalRootSlice *slice = malloc(sizeof(*slice));
    if (!slice) npl_runtime_oom_internal();
    slice->slots = roots;
    slice->count = count;
    npl_heap_lock();
    slice->next = g_global_root_slices;
    g_global_root_slices = slice;
    npl_heap_unlock();
}

/* GC holds the heap lock. These non-stack slots need marking and forwarding,
 * but do not participate in the sorted conservative-stack exclusion list. */
void npl_gc_visit_global_roots_internal(void (*visit)(NplVal *))
{
    for (NplGlobalRootSlice *slice = g_global_root_slices; slice; slice = slice->next)
        for (int64_t i = 0; i < slice->count; i++)
            if (slice->slots[i]) visit(slice->slots[i]);
}

/* Primitive-error unwinding (trampoline.c) drops roots registered by the C
 * frames it discards; roots are registered and released in LIFO order. */
int npl_gc_root_count_internal(void) { return CTX->root_count; }

void npl_gc_exempt_range_internal(uintptr_t low, uintptr_t high, int root_watermark)
{
    if (low >= high) return;
    NplThreadContext *context = CTX;
    if (context->exempt_count == context->exempt_capacity) {
        int cap = context->exempt_capacity ? context->exempt_capacity * 2 : 32;
        NplGcExemptRange *grown = (NplGcExemptRange *)realloc(
            context->exempt_frames, (size_t)cap * sizeof(NplGcExemptRange));
        if (!grown) npl_runtime_oom_internal();
        context->exempt_frames = grown;
        context->exempt_capacity = cap;
    }
    NplGcExemptRange *r = &context->exempt_frames[context->exempt_count++];
    r->low = low;
    r->high = high;
    r->root_watermark = root_watermark;
}

int npl_gc_exempt_count_internal(void) { return CTX->exempt_count; }

void npl_gc_restore_root_count_internal(int count)
{
    NplThreadContext *context = CTX;
    if (count >= 0 && count <= context->root_count) {
        context->root_count = count;
        while (context->exempt_count > 0 &&
               context->exempt_frames[context->exempt_count - 1].root_watermark >= count) {
            context->exempt_count--;
        }
    }
}

/* Search from the top (roots are normally released LIFO) and keep the
 * order of the rest, so a saved root count still marks the same prefix. */
void npl_gc_unroot(NplVal *root)
{
    NplThreadContext *context = CTX;
    for (int i = context->root_count - 1; i >= 0; i--) {
        if (context->roots[i] == root) {
            memmove(&context->roots[i], &context->roots[i + 1],
                    (size_t)(context->root_count - 1 - i) * sizeof(NplVal *));
            context->root_count--;
            return;
        }
    }
}

/* Sorted snapshot of registered exact root slot addresses built once per
 * STW collection. The conservative scanner merges with this list instead
 * of searching it separately for every potential pointer. */
static uintptr_t *g_exact_root_slots = NULL;
static size_t g_exact_root_slot_count = 0;
static size_t g_exact_root_slot_capacity = 0;

static void collect_thread_root_slots(NplThreadContext *context, void *data)
{
    (void)data;
    if (!context->attached || context->root_count <= 0) return;
    size_t needed = g_exact_root_slot_count + (size_t)context->root_count;
    if (needed > g_exact_root_slot_capacity) {
        size_t cap = g_exact_root_slot_capacity ? g_exact_root_slot_capacity * 2 : 256;
        while (cap < needed) cap *= 2;
        uintptr_t *grown = (uintptr_t *)realloc(g_exact_root_slots, cap * sizeof(uintptr_t));
        if (!grown) npl_runtime_oom_internal();
        g_exact_root_slots = grown;
        g_exact_root_slot_capacity = cap;
    }
    for (int i = 0; i < context->root_count; i++) {
        g_exact_root_slots[g_exact_root_slot_count++] = (uintptr_t)context->roots[i];
    }
}

static int compare_uintptr(const void *a, const void *b)
{
    uintptr_t ua = *(const uintptr_t *)a;
    uintptr_t ub = *(const uintptr_t *)b;
    return (ua > ub) - (ua < ub);
}

/* Sorted, merged [low, high) exempt stack ranges built once per STW collection.
 * Stored as flat pairs [low0, high0, low1, high1, ...] for compact binary search. */
static uintptr_t *g_exempt_ranges = NULL;
static size_t g_exempt_range_count = 0;
static size_t g_exempt_range_capacity = 0;

static void collect_thread_exempt_ranges(NplThreadContext *context, void *data)
{
    (void)data;
    if (!context->attached || context->exempt_count <= 0) return;
    size_t needed = g_exempt_range_count + (size_t)context->exempt_count;
    if (needed > g_exempt_range_capacity) {
        size_t cap = g_exempt_range_capacity ? g_exempt_range_capacity * 2 : 64;
        while (cap < needed) cap *= 2;
        uintptr_t *grown = (uintptr_t *)realloc(
            g_exempt_ranges, cap * 2u * sizeof(uintptr_t));
        if (!grown) npl_runtime_oom_internal();
        g_exempt_ranges = grown;
        g_exempt_range_capacity = cap;
    }
    for (int i = 0; i < context->exempt_count; i++) {
        uintptr_t low = context->exempt_frames[i].low;
        uintptr_t high = context->exempt_frames[i].high;
        if (low < high) {
            g_exempt_ranges[g_exempt_range_count * 2u] = low;
            g_exempt_ranges[g_exempt_range_count * 2u + 1u] = high;
            g_exempt_range_count++;
        }
    }
}

static int compare_range_pair(const void *a, const void *b)
{
    const uintptr_t *ra = (const uintptr_t *)a;
    const uintptr_t *rb = (const uintptr_t *)b;
    if (ra[0] != rb[0]) return (ra[0] > rb[0]) - (ra[0] < rb[0]);
    return (ra[1] > rb[1]) - (ra[1] < rb[1]);
}

void npl_gc_prepare_exact_root_slots_internal(void)
{
    g_exact_root_slot_count = 0;
    g_exempt_range_count = 0;
    npl_thread_foreach(collect_thread_root_slots, NULL);
    npl_thread_foreach(collect_thread_exempt_ranges, NULL);
    if (g_exact_root_slot_count > 1) {
        qsort(g_exact_root_slots, g_exact_root_slot_count,
              sizeof(uintptr_t), compare_uintptr);
    }
    if (g_exempt_range_count > 1) {
        qsort(g_exempt_ranges, g_exempt_range_count,
              2u * sizeof(uintptr_t), compare_range_pair);
        size_t out = 0;
        for (size_t i = 0; i < g_exempt_range_count; i++) {
            uintptr_t low = g_exempt_ranges[i * 2u];
            uintptr_t high = g_exempt_ranges[i * 2u + 1u];
            if (out > 0 && low <= g_exempt_ranges[(out - 1u) * 2u + 1u]) {
                if (high > g_exempt_ranges[(out - 1u) * 2u + 1u])
                    g_exempt_ranges[(out - 1u) * 2u + 1u] = high;
            } else {
                g_exempt_ranges[out * 2u] = low;
                g_exempt_ranges[out * 2u + 1u] = high;
                out++;
            }
        }
        g_exempt_range_count = out;
    }
    if (g_exempt_range_count > 0)
        NPL_DIAG_ADD(stack_exempt_frames, g_exempt_range_count);
}

const uintptr_t *npl_gc_exempt_ranges_from_internal(uintptr_t address, size_t *pair_count)
{
    size_t n = g_exempt_range_count;
    *pair_count = 0;
    if (n == 0 || address >= g_exempt_ranges[(n - 1u) * 2u + 1u])
        return NULL;
    size_t lo = 0;
    size_t hi = n;
    while (lo < hi) {
        size_t mid = lo + (hi - lo) / 2u;
        if (g_exempt_ranges[mid * 2u + 1u] <= address) lo = mid + 1u;
        else hi = mid;
    }
    *pair_count = n - lo;
    return g_exempt_ranges + lo * 2u;
}

const uintptr_t *npl_gc_exact_root_slots_from_internal(uintptr_t address, size_t *count)
{
    size_t n = g_exact_root_slot_count;
    *count = 0;
    if (n == 0 || address > g_exact_root_slots[n - 1])
        return NULL;
    size_t lo = 0;
    size_t hi = n;
    while (lo < hi) {
        size_t mid = lo + (hi - lo) / 2;
        uintptr_t v = g_exact_root_slots[mid];
        if (v < address) lo = mid + 1;
        else hi = mid;
    }
    *count = n - lo;
    return g_exact_root_slots + lo;
}
