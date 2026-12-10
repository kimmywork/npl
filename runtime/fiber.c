#ifdef _WIN32
#include "fiber.h"
#include "thread.h"
void npl_fiber_entry_c(void) {}
NplVal npl_fiber_run(NplVal proc) { return npl_apply_sync(proc, 0, NULL); }
NplVal npl_fiber_call_cc(NplVal proc)
{
    (void)proc;
    npl_primitive_error("fiber-call/cc", "not supported on Windows yet", npl_nil());
    return npl_nil();
}
NplVal npl_fiber_active_p(void) { return npl_false(); }
#else
#ifndef _DEFAULT_SOURCE
#define _DEFAULT_SOURCE
#endif
#include "fiber.h"
#include "thread.h"
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#else
#include <sys/mman.h>
#include <unistd.h>
#endif

#define CTX npl_ctx()
#define FIBER_POOL_MAX 8

static pthread_mutex_t g_fiber_pool_lock = PTHREAD_MUTEX_INITIALIZER;
static NplFiber *g_fiber_pool[FIBER_POOL_MAX];
static int g_fiber_pool_count = 0;

static NplFiber *fiber_alloc(void)
{
    pthread_mutex_lock(&g_fiber_pool_lock);
    if (g_fiber_pool_count > 0) {
        NplFiber *f = g_fiber_pool[--g_fiber_pool_count];
        pthread_mutex_unlock(&g_fiber_pool_lock);
        memset(&f->regs, 0, sizeof(f->regs));
        memset(&f->parent_regs, 0, sizeof(f->parent_regs));
        f->prev_fiber = NULL;
        f->prev_fiber_stack_top = 0;
        f->prev_stack_limit = 0;
        f->entry_proc = npl_nil();
        f->result = npl_nil();
        f->restored_entry = 0;
        return f;
    }
    pthread_mutex_unlock(&g_fiber_pool_lock);

#ifdef _WIN32
    SYSTEM_INFO si;
    GetSystemInfo(&si);
    size_t psize = si.dwPageSize ? (size_t)si.dwPageSize : 4096;
    size_t total = psize + NPL_FIBER_STACK_SIZE;
    void *base = VirtualAlloc(NULL, total, MEM_COMMIT | MEM_RESERVE,
                              PAGE_READWRITE);
    if (!base) {
        fprintf(stderr, "npl_fiber: VirtualAlloc failed\n");
        exit(1);
    }
    DWORD old_prot = 0;
    if (!VirtualProtect(base, psize, PAGE_NOACCESS, &old_prot)) {
        VirtualFree(base, 0, MEM_RELEASE);
        fprintf(stderr, "npl_fiber: VirtualProtect guard failed\n");
        exit(1);
    }
#else
    long page = sysconf(_SC_PAGESIZE);
    size_t psize = page > 0 ? (size_t)page : 4096;
    size_t total = psize + NPL_FIBER_STACK_SIZE;
    void *base = mmap(NULL, total, PROT_READ | PROT_WRITE,
                      MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (base == MAP_FAILED) {
        fprintf(stderr, "npl_fiber: mmap failed\n");
        exit(1);
    }
    if (mprotect(base, psize, PROT_NONE) != 0) {
        munmap(base, total);
        fprintf(stderr, "npl_fiber: mprotect guard failed\n");
        exit(1);
    }
#endif
    NplFiber *f = (NplFiber *)calloc(1, sizeof(NplFiber));
    if (!f) npl_runtime_oom_internal();
    f->mmap_base = base;
    f->mmap_size = total;
    f->stack_base = (uintptr_t)base + psize;
    f->stack_top = ((uintptr_t)base + total) & ~(uintptr_t)15;
    f->entry_proc = npl_nil();
    f->result = npl_nil();
    return f;
}

static void fiber_free(NplFiber *f)
{
    if (!f) return;
    f->entry_proc = npl_nil();
    f->result = npl_nil();
    pthread_mutex_lock(&g_fiber_pool_lock);
    if (g_fiber_pool_count < FIBER_POOL_MAX) {
        g_fiber_pool[g_fiber_pool_count++] = f;
        pthread_mutex_unlock(&g_fiber_pool_lock);
        return;
    }
    pthread_mutex_unlock(&g_fiber_pool_lock);
#ifdef _WIN32
    if (f->mmap_base) VirtualFree(f->mmap_base, 0, MEM_RELEASE);
#else
    if (f->mmap_base) munmap(f->mmap_base, f->mmap_size);
#endif
    free(f);
}

typedef NplVal (*NplDirect0)(NplVal);
typedef NplVal (*NplDirect1)(NplVal, NplVal);

typedef union {
    NplGenericFunction gen;
    NplDirect0 d0;
    NplDirect1 d1;
} NplDirectCast;

static NplVal call_direct_or_apply(NplVal proc, int64_t argc, NplVal *argv)
{
    if (npl_is_boxed(proc) && npl_header(proc)->tag == BOX_CLOSURE) {
        NplClosure *cl = (NplClosure *)npl_header(proc);
        if (cl->direct != NULL && cl->arity == argc + 1) {
            NplDirectCast dc;
            dc.gen = cl->direct;
            if (argc == 0) return dc.d0(proc);
            if (argc == 1) return dc.d1(proc, argv[0]);
        }
    }
    return npl_apply_sync(proc, argc, argv);
}

void npl_fiber_entry_c(void)
{
    NplFiber *f = CTX->current_fiber;
    if (f->restored_entry == 2) {
        f->result = npl_fiber_call_cc(f->entry_proc);
    } else {
        f->result = call_direct_or_apply(f->entry_proc, 0, NULL);
    }
    npl_fiber_swap(&f->regs, &f->parent_regs);
}

static NplVal run_on_fresh_fiber(NplVal proc, int mode)
{
    npl_gc_root(&proc);
    NplFiber *f = fiber_alloc();
    f->prev_fiber = CTX->current_fiber;
    f->prev_fiber_stack_top = CTX->fiber_stack_top;
    f->prev_stack_limit = NPL_STACK_LIMIT_GET();
    f->entry_proc = proc;
    f->result = npl_nil();
    f->restored_entry = mode;

#if defined(__aarch64__)
    f->regs.regs[11] = (uint64_t)(f->stack_top - 16); /* sp */
    f->regs.regs[12] = (uint64_t)(uintptr_t)npl_fiber_trampoline_entry; /* x30 */
    f->regs.regs[10] = 0; /* x29 */
#else
    f->regs.rsp = (uint64_t)(f->stack_top - 16);
    f->regs.rip = (uint64_t)(uintptr_t)npl_fiber_trampoline_entry;
    f->regs.rbp = 0;
#endif

    CTX->current_fiber = f;
    CTX->fiber_stack_top = f->stack_top;
    NPL_STACK_LIMIT_SET(f->stack_base + NPL_FIBER_GUARD_BYTES);

    npl_fiber_swap(&f->parent_regs, &f->regs);

    CTX->current_fiber = f->prev_fiber;
    CTX->fiber_stack_top = f->prev_fiber_stack_top;
    NPL_STACK_LIMIT_SET(f->prev_stack_limit);
    NplVal res = f->result;
    fiber_free(f);
    npl_gc_unroot(&proc);
    return res;
}

NplVal npl_fiber_run(NplVal proc)
{
    return run_on_fresh_fiber(proc, 0);
}

NplVal npl_fiber_active_p(void)
{
    return CTX->current_fiber != NULL ? npl_true() : npl_false();
}

static void relocate_fp_chain(uintptr_t bp, uintptr_t old_sp, uintptr_t old_top,
                              uintptr_t new_sp, uintptr_t new_top,
                              intptr_t delta)
{
    while (bp >= new_sp && bp + sizeof(uintptr_t) <= new_top && (bp & 7u) == 0) {
        uintptr_t *slot = (uintptr_t *)bp;
        uintptr_t next = *slot;
        if (next >= old_sp && next < old_top) {
            uintptr_t reloc = (uintptr_t)((intptr_t)next + delta);
            *slot = reloc;
            bp = reloc;
        } else {
            break;
        }
    }
}

static void restore_captured_onto_fiber(NplCapturedStack *cap, NplFiber *target,
                                        NplVal val)
{
    intptr_t delta = (intptr_t)target->stack_top - (intptr_t)cap->orig_stack_top;
    uintptr_t dst_sp = target->stack_top - cap->used_bytes;
    target->restore_regs = cap->regs;

#if defined(__aarch64__)
    target->restore_regs.regs[11] = (uint64_t)((intptr_t)cap->regs.regs[11] + delta);
    target->restore_regs.regs[10] = (uint64_t)((intptr_t)cap->regs.regs[10] + delta);
#else
    target->restore_regs.rsp = (uint64_t)((intptr_t)cap->regs.rsp + delta);
    target->restore_regs.rbp = (uint64_t)((intptr_t)cap->regs.rbp + delta);
#endif

    CTX->fiber_resume_val = val;
    CTX->fiber_restored_cap = (NplVal)(uintptr_t)cap | TAG_BOXED;
    CTX->fiber_reloc_delta = delta;
    CTX->current_fiber = target;
    CTX->fiber_stack_top = target->stack_top;
    NPL_STACK_LIMIT_SET(target->stack_base + NPL_FIBER_GUARD_BYTES);

    NplBytevector *bv = (NplBytevector *)npl_header(cap->stack_bv);
    npl_fiber_restore_stack_and_jump((void *)dst_sp, bv->data, cap->used_bytes,
                                     &target->restore_regs);
}

static NplVal fiber_k_invoke(NplVal env, NplVal val)
{
    if (!npl_is_boxed(env) || npl_header(env)->tag != BOX_CAPTURED_STACK) {
        fprintf(stderr, "fiber-call/cc: invalid continuation\n");
        exit(1);
    }
    NplCapturedStack *cap = (NplCapturedStack *)npl_header(env);
    NplFiber *target = CTX->current_fiber;

    if (target != NULL) {
        restore_captured_onto_fiber(cap, target, val);
    }

    /* Invoked from outside any active fiber (e.g. multi-shot re-entry after
     * fiber-run returned): enter a fresh fiber and restore onto it. */
    int outer_rc = npl_gc_root_count_internal();
    int outer_hc = npl_handle_count_internal();
    npl_gc_root(&env);
    npl_gc_root(&val);
    NplFiber *f = fiber_alloc();
    f->prev_fiber = NULL;
    f->prev_fiber_stack_top = CTX->fiber_stack_top;
    f->prev_stack_limit = NPL_STACK_LIMIT_GET();
    f->result = npl_nil();
    NplTailContext *outer_tc = CTX->tail_context;
    NplTailBuffer *outer_tb = CTX->tail_buffers;
    NplSyncFrame *outer_sf = CTX->sync_frame;
    int outer_ed = CTX->escape_depth;

    if (npl_fiber_save_regs_ret(&f->parent_regs) == 0) {
        cap = (NplCapturedStack *)npl_header(env);
        npl_gc_unroot(&val);
        npl_gc_unroot(&env);
        restore_captured_onto_fiber(cap, f, val);
    }

    CTX->tail_context = outer_tc;
    CTX->tail_buffers = outer_tb;
    CTX->sync_frame = outer_sf;
    CTX->escape_depth = outer_ed;
    npl_gc_restore_root_count_internal(outer_rc);
    npl_handle_restore_count_internal(outer_hc);
    CTX->current_fiber = NULL;
    CTX->fiber_stack_top = f->prev_fiber_stack_top;
    NPL_STACK_LIMIT_SET(f->prev_stack_limit);
    NplVal res = f->result;
    fiber_free(f);
    return res;
}

static NplVal fiber_k_direct(NplVal closure_val, NplVal val)
{
    NplClosure *cl = (NplClosure *)npl_header(closure_val);
    return fiber_k_invoke(cl->environment, val);
}

static NplVal fiber_k_cps(NplVal env, int64_t argc, NplVal *argv)
{
    if (argc != 2) {
        fprintf(stderr, "fiber-call/cc: expected value and continuation\n");
        exit(1);
    }
    NplVal cont = argv[1];
    npl_gc_root(&cont);
    NplVal res = fiber_k_invoke(env, argv[0]);
    npl_gc_unroot(&cont);
    npl_tail_request_closure(cont, 1, &res);
    return npl_nil();
}

static void save_dynamic_state(NplCapturedStack *cap)
{
    cap->wind = CTX->current_wind;
    cap->handler = CTX->current_handler;
    cap->parameters = CTX->current_parameters;
    cap->prompts = CTX->current_prompts;
    cap->prompt_overrides = CTX->prompt_overrides;
    cap->prompt_splices = CTX->prompt_splices;
    cap->parameterization = CTX->current_parameterization;
    cap->parameter_cells = CTX->parameter_cells;
    cap->thread_cells = CTX->thread_local_cells;
    cap->default_prompt = CTX->default_prompt;
    cap->marks = CTX->marks;
    cap->saved_stack_limit = NPL_STACK_LIMIT_GET();
    cap->saved_tail_context = CTX->tail_context;
    cap->saved_tail_buffers = CTX->tail_buffers;
    cap->saved_sync_frame = CTX->sync_frame;
    cap->saved_escape_depth = CTX->escape_depth;
    cap->saved_root_count = npl_gc_root_count_internal();
    cap->saved_handle_count = npl_handle_count_internal();
    npl_gc_write_barrier(cap, cap->wind);
    npl_gc_write_barrier(cap, cap->handler);
    npl_gc_write_barrier(cap, cap->parameters);
    npl_gc_write_barrier(cap, cap->prompts);
    npl_gc_write_barrier(cap, cap->prompt_overrides);
    npl_gc_write_barrier(cap, cap->prompt_splices);
    npl_gc_write_barrier(cap, cap->parameterization);
    npl_gc_write_barrier(cap, cap->parameter_cells);
    npl_gc_write_barrier(cap, cap->thread_cells);
    npl_gc_write_barrier(cap, cap->default_prompt);
    npl_gc_write_barrier(cap, cap->marks);
}

static uintptr_t reloc_ptr(uintptr_t addr, uintptr_t old_sp,
                           uintptr_t old_top, intptr_t delta)
{
    if (addr != 0 && delta != 0 && addr >= old_sp && addr < old_top)
        return (uintptr_t)((intptr_t)addr + delta);
    return addr;
}

static void restore_dynamic_state(const NplCapturedStack *cap, intptr_t delta)
{
    uintptr_t old_top = cap->orig_stack_top;
    uintptr_t old_sp = old_top - cap->used_bytes;
    uintptr_t tc_addr = reloc_ptr((uintptr_t)cap->saved_tail_context,
                                  old_sp, old_top, delta);
    CTX->tail_context = (NplTailContext *)tc_addr;
    if (delta != 0) {
        for (NplTailContext *tc = CTX->tail_context; tc != NULL; ) {
            uintptr_t prev = reloc_ptr((uintptr_t)tc->previous,
                                       old_sp, old_top, delta);
            tc->previous = (NplTailContext *)prev;
            tc = tc->previous;
        }
    }
    CTX->tail_buffers = (NplTailBuffer *)cap->saved_tail_buffers;
    uintptr_t sf_addr = reloc_ptr((uintptr_t)cap->saved_sync_frame,
                                  old_sp, old_top, delta);
    CTX->sync_frame = (NplSyncFrame *)sf_addr;
    if (delta != 0) {
        for (NplSyncFrame *sf = CTX->sync_frame; sf != NULL; sf = sf->previous) {
            sf->previous = (NplSyncFrame *)reloc_ptr(
                (uintptr_t)sf->previous, old_sp, old_top, delta);
            sf->saved_tail_context = (NplTailContext *)reloc_ptr(
                (uintptr_t)sf->saved_tail_context, old_sp, old_top, delta);
        }
    }
    CTX->escape_depth = cap->saved_escape_depth;
    npl_gc_restore_root_count_internal(cap->saved_root_count);
    if (delta != 0) {
        for (int i = 0; i < CTX->root_count; i++) {
            CTX->roots[i] = (NplVal *)reloc_ptr(
                (uintptr_t)CTX->roots[i], old_sp, old_top, delta);
        }
    }
    npl_handle_restore_count_internal(cap->saved_handle_count);
    CTX->current_wind = cap->wind;
    CTX->current_handler = cap->handler;
    CTX->current_parameters = cap->parameters;
    CTX->current_prompts = cap->prompts;
    CTX->prompt_overrides = cap->prompt_overrides;
    CTX->prompt_splices = cap->prompt_splices;
    CTX->current_parameterization = cap->parameterization;
    CTX->parameter_cells = cap->parameter_cells;
    CTX->thread_local_cells = cap->thread_cells;
    CTX->default_prompt = cap->default_prompt;
    CTX->marks = cap->marks;
}

NplVal npl_fiber_call_cc(NplVal proc)
{
    if (CTX->current_fiber == NULL) {
        return run_on_fresh_fiber(proc, 2);
    }
    NplFiber *f = CTX->current_fiber;

    npl_gc_root(&proc);
    NplCapturedStack *cap =
        (NplCapturedStack *)npl_alloc_object(sizeof(NplCapturedStack));
    cap->header.tag = BOX_CAPTURED_STACK;
    cap->header.flags = 0;
    cap->orig_stack_top = f->stack_top;
    cap->used_bytes = 0;
    cap->stack_bv = npl_nil();
    save_dynamic_state(cap);
    cap->saved_root_count -= 1; /* exclude &proc rooted above */
    NplVal cap_val = (NplVal)(uintptr_t)cap | TAG_BOXED;
    npl_gc_root(&cap_val);

    if (npl_fiber_save_regs_ret(&cap->regs) == 0) {
        cap = (NplCapturedStack *)npl_header(cap_val);
#if defined(__aarch64__)
        uintptr_t sp = (uintptr_t)cap->regs.regs[11];
#else
        uintptr_t sp = (uintptr_t)cap->regs.rsp;
#endif
        size_t used = f->stack_top - sp;
        cap->used_bytes = used;
        NplBytevector *bv_obj = (NplBytevector *)npl_alloc_object(
            sizeof(NplBytevector) + used);
        bv_obj->header.tag = BOX_BYTEVECTOR;
        bv_obj->header.flags = 0;
        bv_obj->length = (uint32_t)used;
        bv_obj->capacity = (uint32_t)used;
        NplVal bv = (NplVal)(uintptr_t)bv_obj | TAG_BOXED;
        cap = (NplCapturedStack *)npl_header(cap_val);
        memcpy(bv_obj->data, (const void *)sp, used);
        cap->stack_bv = bv;
        npl_gc_write_barrier(cap, bv);

        /* Ensure cap is in the remembered set if any captured stack word is
         * a young boxed/pair pointer, so minor GC visits cap->stack_bv. */
        const uintptr_t *words = (const uintptr_t *)(const void *)bv_obj->data;
        size_t nwords = used / sizeof(uintptr_t);
        for (size_t i = 0; i < nwords; i++) {
            NplVal cand = (NplVal)words[i];
            if ((cand & 3u) == TAG_PTR) npl_gc_write_barrier(cap, cand);
        }

        NplVal k = npl_make_closure(fiber_k_cps, cap_val, 2);
        NplDirectCast kc; kc.d1 = fiber_k_direct; ((NplClosure *)npl_header(k))->direct = kc.gen;
        npl_gc_unroot(&cap_val);
        npl_gc_unroot(&proc);
        return call_direct_or_apply(proc, 1, &k);
    }

    /* Restored here via fiber_k_direct / npl_fiber_restore_stack_and_jump. */
    NplCapturedStack *restored =
        (NplCapturedStack *)npl_header(CTX->fiber_restored_cap);
    if (CTX->fiber_reloc_delta != 0) {
        NplFiber *cur = CTX->current_fiber;
        intptr_t d = CTX->fiber_reloc_delta;
#if defined(__aarch64__)
        uintptr_t old_sp = (uintptr_t)restored->regs.regs[11];
        uintptr_t bp = (uintptr_t)((intptr_t)restored->regs.regs[10] + d);
#else
        uintptr_t old_sp = (uintptr_t)restored->regs.rsp;
        uintptr_t bp = (uintptr_t)((intptr_t)restored->regs.rbp + d);
#endif
        relocate_fp_chain(bp, old_sp, restored->orig_stack_top,
                          cur->stack_top - restored->used_bytes,
                          cur->stack_top, d);
    }
    intptr_t saved_delta = CTX->fiber_reloc_delta;
    CTX->fiber_reloc_delta = 0;
    restore_dynamic_state(restored, saved_delta);
    NplVal res = CTX->fiber_resume_val;
    CTX->fiber_resume_val = npl_nil();
    CTX->fiber_restored_cap = npl_nil();
    return res;
}

#endif /* !_WIN32 */
