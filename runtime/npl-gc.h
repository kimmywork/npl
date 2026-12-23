/*
 * npl-gc.h — Garbage collector, stop-the-world coordinator, safepoints,
 * shared locks, and GC root/stats API (split from npl.h).
 */
#ifndef NPL_GC_H
#define NPL_GC_H

#include "npl-value.h"

/* Garbage collection */
void npl_gc_collect(void);
void npl_gc_maybe_collect(void);

/* ---- T1.3 stop-the-world coordinator (runtime/coordinator.c) ----
 * The coordinator lock is separate from the heap mutex: a collector never
 * waits for mutators to park while holding a mutex a mutator needs to reach
 * a safepoint. Generated polls call npl_safepoint_poll(); the collector
 * brackets mark/sweep with npl_gc_stop_world / npl_gc_start_world. */
void npl_safepoint_poll(void);
/* Live counts for the diagnostic snapshot. Read without the locks a hung
 * process may be holding. */
int npl_thread_diag_attached(void);
int npl_coordinator_diag_blocked(void);
int npl_vthread_diag_parked(void);
size_t npl_io_poller_diag_waiters(void);
/* Install whatever the NPL_STATS / NPL_PROFILE / NPL_CRASH_BACKTRACE
 * environment asks for. See runtime/diag.h. */
void npl_diag_init(void);
void npl_gc_stop_world(void);
void npl_gc_start_world(void);
void npl_gc_mark_parked_stacks(void);
void npl_heap_lock(void);
void npl_heap_unlock(void);
/* An unwrapped C call keeps GC excluded; a wrapped blocking call publishes
 * its snapshot and parks before it releases exclusion. */
void npl_gc_exclude(void);
void npl_gc_include(void);
void npl_gc_block_begin(void);
void npl_gc_block_end(void);
int npl_try_collect_lock(void);
void npl_collect_unlock(void);
size_t npl_gc_mark_words_internal(uintptr_t begin, uintptr_t end);
void npl_gc_mark_heap_words_internal(uintptr_t begin, uintptr_t end);
/* Subsystem and per-port locks (runtime/shared-lock.c, P1a/P1b).
 * Ports use striped per-port locks; symbol interning and FFI/directory
 * lifetimes each use their own domain lock. Every acquisition pushes onto
 * the thread's LIFO lock stack so npl_shared_release_to / release_all
 * unwinds all held locks cleanly on longjmp. */
void npl_shared_lock(void);
void npl_shared_unlock(void);
void npl_symbol_lock(void);
void npl_symbol_unlock(void);
void npl_ffi_lock(void);
void npl_ffi_unlock(void);
void npl_port_lock(NplVal port);
void npl_port_unlock(NplVal port);
int npl_port_unlock_all(NplVal port);
int npl_shared_depth(void);
void npl_shared_release_to(int depth);
void npl_shared_release_all(void);

/* Scoped lock guards: one guard per function scope. A cleanup attribute
 * unlocks on every normal return; a primitive error's longjmp is covered by
 * npl_shared_release_all / npl_shared_release_to at the landing pad. */
static inline void npl_shared_unlock_guard(int *unused)
{
    (void)unused;
    npl_shared_unlock();
}
#define NPL_SHARED_GUARD()                                                    \
    npl_shared_lock();                                                        \
    __attribute__((cleanup(npl_shared_unlock_guard))) int npl_shared_guard_ = 0
#define NPL_FFI_GUARD()                                                       \
    npl_ffi_lock();                                                           \
    __attribute__((cleanup(npl_shared_unlock_guard))) int npl_ffi_guard_ = 0
#define NPL_PORT_GUARD(port_val)                                              \
    npl_port_lock(port_val);                                                  \
    __attribute__((cleanup(npl_shared_unlock_guard))) int npl_port_guard_ = 0

/* Cooperative cancellation, observed at the same polls. */
void npl_thread_request_cancel(void *context);
void npl_cancel_consumed(void);
int npl_thread_cancel_pending(void);

/* Register a GC root (global variable, stack slot, etc.) */
void npl_gc_root(NplVal *root);

/* Register a process-lifetime table of process-lifetime global slot addresses.
 * The table is not copied and cannot be unregistered or backed by a stack. */
void npl_gc_register_roots_slice(NplVal *const *roots, int64_t count);
void npl_gc_visit_global_roots_internal(void (*visit)(NplVal *));

/* Unregister a GC root */
void npl_gc_unroot(NplVal *root);

/* Get memory stats */
size_t npl_gc_allocated(void);
size_t npl_gc_threshold(void);
size_t npl_gc_live_objects(void);
size_t npl_gc_collections(void);
size_t npl_gc_minor_collections(void);
/* The young-bytes budget the next minor collection aims at. It follows the
 * survival rate of the previous one (see gc-sweep.c). */
size_t npl_gc_nursery_bytes(void);
size_t npl_gc_promoted_since_full(void);
size_t npl_gc_reclaimed_bytes(void);
void npl_gc_hint_idle(void);
/* Hand a detaching thread's remembered set to the collector. Heap lock held. */
void npl_gc_take_remembered_internal(NplHeader **entries, size_t count);
/* Old objects holding a young pointer outside the remembered set (a missed
 * write barrier); NPL_GC_VERIFY=1 checks this before every collection. */
size_t npl_gc_verify_barriers(int report);



/* ---- P2.4 Scoped Handle Arena (NplHandleScope) & Object Pinning ---- */
typedef struct NplHandle {
    NplVal value;
} NplHandle;

typedef struct NplHandleScope {
    int saved_handle_count;
    struct NplHandleScope *previous;
} NplHandleScope;

void npl_handle_scope_enter(NplHandleScope *scope);
void npl_handle_scope_leave(NplHandleScope *scope);
NplHandle *npl_handle_new(NplVal value);
static inline NplVal npl_handle_get(const NplHandle *h)
{
    return h ? h->value : npl_nil();
}
static inline void npl_handle_set(NplHandle *h, NplVal v)
{
    if (h) h->value = v;
}
static inline void npl_handle_scope_cleanup(NplHandleScope *scope)
{
    npl_handle_scope_leave(scope);
}
#define NPL_HANDLE_SCOPE(name)                                                    __attribute__((cleanup(npl_handle_scope_cleanup))) NplHandleScope name;       npl_handle_scope_enter(&(name))

int npl_gc_pin(NplVal value);
void npl_gc_unpin(NplVal value);
int npl_gc_is_pinned(NplVal value);
int npl_handle_count_internal(void);
void npl_handle_restore_internal(int count, NplHandleScope *scope);
void npl_gc_mark_handles_and_pins_internal(void);

#endif /* NPL_GC_H */
