/*
 * thread.h — per-thread runtime context .
 *
 * Each native thread that enters NPL owns one NplThreadContext. The current
 * context lives in native TLS (NPL_TLS, a checked C99 compiler extension);
 * an explicit process-wide registry lets the collector enumerate every
 * context. TLS storage is not automatically a GC root: the NplVal fields
 * below are registered as roots on their owning thread at attach time.
 *
 * The QBE-generated executable owns the `npl_stack_limit` TLS slot
 * (program.scm emits `export thread data`), and the runtime reaches that one
 * slot through the extern declaration in npl.h. Native packages and the
 * shared runtime never define an independent copy.
 *
 * Runtime C stays C99: NPL_TLS is __thread, not C11 _Thread_local.
 */
#ifndef NPL_THREAD_H
#define NPL_THREAD_H

#include "npl.h"
#include <setjmp.h>

#define NPL_MAX_ESCAPE_DEPTH 64

/* A longjmp (cooperative cancellation or primitive error) skips C frames
 * holding malloc'd scratch buffers. Frames are heap allocated so they stay
 * valid across the unwind; npl_shared_release_all runs them at every landing. */
typedef struct NplCleanupFrame {
    struct NplCleanupFrame *previous;
    void (*function)(void *);
    void *argument;
} NplCleanupFrame;

/* ---- Trampoline / escape / synchronous-call frames ----
 * These used to be file-static in trampoline.c. They are per-thread because
 * they point at C stack frames and describe one thread's control state. */

typedef struct NplTailContext {
    struct NplTailContext *previous;
    NplGenericFunction function;
    NplVal environment;
    int64_t argc;
    NplVal *arguments;
    size_t argument_capacity;
    NplVal fiber_arguments; /* managed argv backing for copyable fiber stacks */
    int pending;
    /* Primitive-error unwind target (error.c): state restored on longjmp. */
    jmp_buf unwind;
    int root_count;
    int handle_count;
    NplHandleScope *handle_scope;
    uintptr_t stack_bottom;
    int escape_depth;
    /* npl_stack_limit (stack.c) when the trampoline started. */
    uintptr_t stack_limit;
    /* the caller's current segment, restored when the trampoline
 * returns or a primitive error unwinds to it. */
    NplVal saved_segment;
} NplTailContext;

/* Heap-owned argument buffers for active trampolines. Unlike
 * NplTailContext, these records remain valid after a longjmp unwinds the C
 * stack, so thread-entry cleanup can release every abandoned buffer safely. */
typedef struct NplTailBuffer {
    struct NplTailBuffer *previous;
    NplVal *arguments;
    int64_t argc;
} NplTailBuffer;

typedef struct NplEscapeFrame {
    jmp_buf jump;
    uint64_t id;
    NplVal value;
    NplTailContext *saved_tail_context;
    NplTailBuffer *saved_tail_buffers;
    uintptr_t saved_stack_limit;
} NplEscapeFrame;

typedef struct NplSyncFrame {
    struct NplSyncFrame *previous;
    uint64_t id;
    int did_raise;
    NplVal raised;
    int saved_root_count;
    int saved_handle_count;
    NplHandleScope *saved_handle_scope;
} NplSyncFrame;

/* ---- Per-thread context ----
 * Classification of the remaining runtime statics is recorded in
 * the runtime threading design ("Mutable-global audit"). This struct holds the
 * thread-local class; heap metadata, symbol interning, ports, command line,
 * and the EOF singleton stay process-wide. */

typedef struct NplGcExemptRange {
    uintptr_t low;
    uintptr_t high;
    int root_watermark;
} NplGcExemptRange;

typedef struct NplThreadContext {
    /* Hot inline-allocation state (offsets 0..48, identical on all 64-bit targets). */
    unsigned char *tlab_cursor;
    unsigned char *tlab_limit;
    void *tlab_chunk;              /* NplChunk *, opaque here */
    size_t tlab_bytes;             /* bytes handed out, not yet flushed */
    size_t tlab_objects;           /* blocks handed out, not yet flushed */
    void *bibop_page;              /* current young NplBibopPage * (+40) */
    size_t tlab_region;            /* index into the young-region log (+48) */
    void *boxed_pages[6];          /* BIBOP boxed size-class pages (+56..+103) */
    /* Per-thread GC root stack (fixed offsets +104..+119 for inline QBE push). */
    NplVal **roots;
    int root_count;
    int root_capacity;

    struct NplThreadContext *next;   /* process-wide registry linkage */
    uintptr_t native_handle;         /* pthread_self() at registration */
    uint64_t id;                     /* stable runtime-assigned id */
    int attached;                    /* 1 while registered */

    /* Conservative stack bounds and direct-frame windows (carrier-owned). */
    uintptr_t stack_bottom;
    uintptr_t stack_low;
    uintptr_t stack_high;
    uintptr_t stack_floor;
    uintptr_t window_bytes;
    /* The top of this thread's stack as reported by the OS (Win32
     * GetCurrentThreadStackLimits, Darwin pthread_get_stackaddr_np, Linux
     * pthread_attr_getstack), or 0 when the platform provides no such
     * bound. Distinct from stack_high on purpose: stack_high falls back to
     * the attach-time marker, which is NOT a scan bound. */
    uintptr_t stack_os_top;

    /* Per-thread GC handle stack & exempt frame ranges. */
    int handle_count;
    void *handle_blocks;
    NplHandleScope *handle_scope;
    NplGcExemptRange *exempt_frames;
    int exempt_count;
    int exempt_capacity;

    /* This thread's remembered set: old objects it stored a young pointer
     * into. A store already holds the heap lock, so the common barrier is a
     * push into this thread's own array instead of a contention point that
     * every other mutator also writes. The collector merges them while the
     * world is stopped. */
    NplHeader **remembered;
    size_t remembered_count;
    size_t remembered_capacity;

    /* Dynamic state: one independent chain per thread. */
    NplVal current_wind;
    NplVal current_handler;
    NplVal current_parameters;
    /* Frames key published by parameters_enter for the next wind_push,
 * and the thread's initial uncaught handler; both are GC roots. */
    NplVal pending_extent_key;
    NplVal initial_handler;
    /* current ordinary SRFI 226 parameter-to-cell mapping (mirrors the
 * installed parameterization) and this logical thread's inheritable
 * thread-local cells (thread parameters and (srfi 226 thread-local)). */
    NplVal parameter_cells;
    NplVal thread_local_cells;
    /* runtime prompt frame chain, same-thread one-shot overrides and
 * the current compiler-emitted continuation segment. */
    NplVal current_prompts;
    NplVal prompt_overrides;
    /* activation-local prompt splices and the installed
 * parameterization snapshot. */
    NplVal prompt_splices;
    NplVal current_parameterization;
    NplVal default_prompt;
    NplVal current_segment;
    /* effective mark-scope frame while an evaluated body carries
 * marks (nil outside the evaluator adapter). */
    NplVal marks;
    uint64_t next_segment_id;
    uint64_t next_wind_id;

    /* Root completion protocol. program_jump is non-NULL while generated
 * main runs the program body through npl_program_run; mount_jump is the
 * carrier landing pad for a virtual-thread root abort. */
    jmp_buf *program_jump;
    NplVal program_result;
    jmp_buf *mount_jump;

    /* Trampoline / escape / synchronous-call context. */
    NplTailContext *tail_context;
    NplTailBuffer *tail_buffers;
    int escape_depth;
    NplEscapeFrame escape_frames[NPL_MAX_ESCAPE_DEPTH];
    uint64_t next_escape_id;
    NplSyncFrame *sync_frame;
    uint64_t next_sync_id;

    /* Safepoint / stop-the-world state . At a poll a mutator publishes
 * a callee-saved register snapshot and the low end of its scanable C
 * stack, then parks. The collector scans [saved_stack_pointer,
 * stack_bottom) and the jmp_buf of every parked context. */
    jmp_buf registers;
    uintptr_t saved_stack_pointer;
    int snapshot_valid;
    int parked;
    /* A thread in arbitrary C code is not safe to scan: an unwrapped call
 * keeps GC excluded (not counted as an active mutator). A wrapped
 * blocking call publishes its snapshot first and stays parked. */
    int gc_excluded;
    int blocked;
    int blocked_depth;
    /* Only blocked contexts that are still counted in g_active_mutators
 * contribute to g_blocked_mutators; an excluded mutator must not reduce
 * the stop-world expectation twice. */
    int blocked_counted;
    int cancellation_requested;
    int cancel_observed;            /* latched at a safepoint; T2 raises */
    int cancel_owed;                /* this context owns one g_cancel_pending contribution */
    uint64_t cancel_req_micros;     /* when this context's pending request was first raised */
    int shared_depth;               /* recursive lock stack depth */
    void *held_locks_inline[32];    /* inline LIFO storage for common depths */
    void **held_locks;              /* LIFO pthread_mutex_t* for longjmp unwind */
    int held_locks_capacity;        /* capacity of held_locks (>= 32) */
    uint64_t parked_epoch;          /* world-stop generation this park is for */

    /* the current thread object, registered as a GC root at attach. */
    NplVal current_thread_object;
    /* logical thread currently mounted on this carrier. */
    void *logical_thread;



    /* C-side scratch buffers that must be freed when a cancellation or
 * primitive-error longjmp skips their function. Frames are heap allocated
 * so they survive the unwind; npl_shared_release_all releases them. */
    struct NplCleanupFrame *cleanup;
    int cleanup_depth;

    /* DAP debugger per-thread pause & stepping state. */
    uintptr_t dap_saved_fp;
    uintptr_t dap_saved_pc;
    int dap_step_mode;          /* 0=none, 1=in, 2=over, 3=out */
    uintptr_t dap_step_fp;
    uintptr_t dap_step_pc;
    const char *dap_step_loc;
    uintptr_t dap_last_bp_fp;
    const char *dap_last_bp_loc;
    int dap_parked;
    /* Fiber stack-switching & zero-trampoline call/cc state. */
    struct NplFiber *current_fiber;
    uintptr_t fiber_stack_top;
    NplVal fiber_resume_val;
    NplVal fiber_restored_cap;
    intptr_t fiber_reloc_delta;
    /* Optional ORGASM VM crash-dump hook (zero overhead on hot path). */
    void *vm_state;
    void (*vm_dump_fn)(void *vm_state);
} NplThreadContext;

/* The current context lives in one native TLS slot. npl_ctx() is the hot
 * path: one TLS read and a branch, with no cross-translation-unit call, so
 * the trampoline and control loops keep their old direct-access cost. The
 * slow path attaches the calling thread on first use; foreign threads should
 * prefer the explicit npl_thread_attach/npl_thread_detach pair. */
extern NPL_TLS NplThreadContext *npl_tls_current_context;
NplThreadContext *npl_current_context(void);
static inline NplThreadContext *npl_ctx(void)
{
#if defined(_WIN32) && !defined(NPL_RUNTIME_INTERNAL)
    return npl_current_context();
#else
    NplThreadContext *context = npl_tls_current_context;
    return context ? context : npl_current_context();
#endif
}
/* Attach a foreign thread. The default stack bound covers this function's
 * own frame only: a caller holding an unrooted NplVal across a safepoint must
 * either root it (npl_gc_root) or publish its own bound with
 * npl_gc_swap_stack_bottom / npl_thread_attach_exact. A thread that already
 * has a TLS context (e.g. an implicit attach) reuses it. */
NplThreadContext *npl_thread_attach(void);
uint64_t npl_allocate_thread_id(void);
void npl_thread_detach(void);

/* Registry enumeration for the collector. */
typedef void (*NplThreadVisitor)(NplThreadContext *context, void *data);
void npl_thread_foreach(NplThreadVisitor visit, void *data);
int npl_thread_count(void);

/* Register the primordial thread during one-time runtime initialization.
 * Registers the dynamic-state roots and publishes the GC stack bound. */
NplThreadContext *npl_thread_init_internal(uintptr_t stack_bottom);

/* Attach a thread whose C stack top is known . */
NplThreadContext *npl_thread_attach_exact(uintptr_t stack_bottom);

/* coordinator.c hooks, called by thread.c on attach/detach. */
void npl_coordinator_attach_internal(NplThreadContext *context);
void npl_coordinator_detach_internal(NplThreadContext *context);

/* shared-lock.c acceptance hook: bounded retry iterations entered. */
uint64_t npl_shared_lock_retries(void);

/* coordinator.c acceptance hook: transitions into the GC-blocked parked state,
 * so a test can wait for a thread to actually reach a blocking call. */
uint64_t npl_gc_block_parks(void);

/* Capture registers and stack marker in the caller's live frame so a
 * concurrent GC never scans a popped npl_gc_block_begin() frame. */
void npl_gc_block_begin_at(uintptr_t marker);
/* The blocking-call entry point. It is noinline so its marker comes from a
 * frame strictly BELOW the caller's: the collector scans
 * [saved_stack_pointer, stack_end), and a marker taken inside the caller's
 * own frame — as the previous macro did — skipped the caller's locals that
 * the compiler placed below it, including any unrooted NplVal the caller
 * holds across the wait. */
void npl_gc_block_begin_frame(void);
#define npl_gc_block_begin() npl_gc_block_begin_frame()


/* Safepoint fast path. A world stop and a cancellation request are both rare,
 * so one relaxed load of each decides the common case; only when one is set
 * does the out-of-line poll take the coordinator lock. Generated code already
 * guards its own polls with a load of npl_gc_stop_requested, but the runtime
 * calls npl_safepoint_poll from every allocation, and that call is not free.
 * This is compiled into the caller, so the fast path is two loads and a
 * branch. */
static inline void npl_safepoint_poll_inline(void)
{
    NplThreadContext *context = npl_ctx();
    if (__builtin_expect(
            __atomic_load_n(&context->cancellation_requested, __ATOMIC_RELAXED) == 0 &&
            __atomic_load_n(NPL_GC_STOP_PTR(), __ATOMIC_RELAXED) == 0, 1))
        return;
    npl_safepoint_poll();
}
NplVal npl_handle_snapshot_internal(int start, int end);
void npl_handle_install_internal(int start, NplVal snapshot);
void npl_handle_free_thread_blocks_internal(NplThreadContext *ctx);
#endif /* NPL_THREAD_H */
