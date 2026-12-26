#ifndef NPL_FIBER_H
#define NPL_FIBER_H

#include "npl.h"

#define NPL_FIBER_STACK_SIZE ((size_t)2 << 20) /* 2 MiB usable stack */
#define NPL_FIBER_GUARD_BYTES ((size_t)65536)  /* 64 KiB margin above guard page */

typedef struct NplFiber {
    NplFiberRegs regs;
    NplFiberRegs parent_regs;
    NplFiberRegs restore_regs;
    uint8_t *restore_addresses;
    void *mmap_base;
    size_t mmap_size;
    uintptr_t stack_base;
    uintptr_t stack_top;
    uintptr_t prev_fiber_stack_top;
    uintptr_t prev_stack_limit;
    struct NplFiber *prev_fiber;
    struct NplTailContext *parent_tail;
    struct NplTailBuffer *parent_buffers;
    struct NplSyncFrame *parent_sync;
    NplHandleScope *parent_scope;
    int parent_root_count, parent_handle_count, handle_base;
    NplVal displaced_handles;
    NplVal entry_proc;
    NplVal result;
    int restored_entry;
    NplGenericFunction fallback_fn;
    NplVal fallback_env;
    int64_t fallback_argc;
    NplVal *fallback_argv;
    int fallback_status;
} NplFiber;

struct NplThreadContext;

void npl_fiber_save_regs_asm(NplFiberRegs *regs);
#if defined(__GNUC__) || defined(__clang__)
__attribute__((returns_twice))
#endif
int npl_fiber_save_regs_ret(NplFiberRegs *regs);
void npl_fiber_swap(NplFiberRegs *from, const NplFiberRegs *to);
void npl_fiber_restore_stack_and_jump(void *dst_sp, const void *src,
                                      size_t bytes, const NplFiberRegs *regs);
void npl_fiber_trampoline_entry(void);

NplVal npl_fiber_run(NplVal proc);
NplVal npl_fiber_run_direct_fallback(NplGenericFunction fn, NplVal env,
                                     int64_t argc, NplVal *argv);
void npl_gc_mark_suspended_fiber_parents_internal(struct NplThreadContext *ctx);
NplVal npl_fiber_call_cc(NplVal proc);
NplVal npl_fiber_active_p(void);

#endif /* NPL_FIBER_H */
