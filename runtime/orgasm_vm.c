/*
 * orgasm_vm.c — ORGASM (Organized Assembly) register-based bytecode VM for
 * npli / (scheme internal evaluator).
 *
 * Design:
 * - 32-bit fixed-width register bytecode stored in immutable NplBytevector.
 * - Direct VM-to-VM call & O(1) tail-call dispatch inside one C99 loop.
 * - Direct CPS trampoline handoff for external calls (NO npl_apply_sync):
 *   VM state lives in a GC-managed 9-slot NplVector (vm_pack), so suspending
 *   across external calls (with-exception-handler, guard, dynamic-wind,
 *   virtual-thread yield, higher-order callbacks, C primitives) pins zero C
 *   stack and requires zero manual root preservation across suspension.
 * - Zero-overhead crash dump hook registered on CTX->vm_state / vm_dump_fn.
 */

#include "npl.h"
#include "thread.h"
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum OrgasmOp {
    OP_RET        = 0,
    OP_CONST      = 1,
    OP_MOV        = 2,
    OP_GET_GLOBAL = 3,
    OP_SET_GLOBAL = 4,
    OP_GET_UPVAL  = 5,
    OP_SET_UPVAL  = 6,
    OP_JMP        = 7,
    OP_JMP_FALSE  = 8,
    OP_NOT        = 9,
    OP_EQ         = 10,
    OP_EQV        = 11,
    OP_ADD        = 12,
    OP_SUB        = 13,
    OP_MUL        = 14,
    OP_LT         = 15,
    OP_LE         = 16,
    OP_GT         = 17,
    OP_GE         = 18,
    OP_NUM_EQ     = 19,
    OP_CONS       = 20,
    OP_CAR        = 21,
    OP_CDR        = 22,
    OP_NULLP      = 23,
    OP_PAIRP      = 24,
    OP_VEC_REF    = 25,
    OP_VEC_SET    = 26,
    OP_VEC_LEN    = 27,
    OP_CALL       = 28,
    OP_TAILCALL   = 29,
    OP_CLOSURE    = 30,
    OP_NEW_ENV    = 31,
    OP_SET_ENV    = 32,
    OP_BV_REF     = 33,
    OP_BV_SET     = 34,
    OP_BV_LEN     = 35,
    OP_STR_REF    = 36,
    OP_STR_LEN    = 37,
    OP_CHAR_INT   = 38
};

/* vm_pack NplVector layout (10 slots): */
#define VM_REG_VEC    0  /* NplVector of register slots */
#define VM_CHUNK_VEC  1  /* NplVector[MAX_FRAMES] of active chunks */
#define VM_ENV_VEC    2  /* NplVector[MAX_FRAMES] of active lexical envs */
#define VM_BP_VEC     3  /* NplVector[MAX_FRAMES] of fixnum base pointers */
#define VM_IP_VEC     4  /* NplVector[MAX_FRAMES] of fixnum instruction pointers */
#define VM_RET_VEC    5  /* NplVector[MAX_FRAMES] of fixnum ret_reg */
#define VM_DEPTH      6  /* fixnum active frame count */
#define VM_CONT       7  /* top-level CPS continuation */
#define VM_UNBOUND    8  /* EVAL-UNBOUND sentinel */
#define VM_SUSPEND_R  9  /* fixnum dest reg for suspended OP_CALL (-1 = tail) */
#define VM_PACK_LEN  10

#define ORGASM_MAX_FRAMES  512
#define ORGASM_INIT_FRAMES 4
#define ORGASM_INIT_REGS   16

static const char *orgasm_op_name(unsigned op)
{
    static const char *const names[] = {
        "RET", "CONST", "MOV", "GET_GLOBAL", "SET_GLOBAL",
        "GET_UPVAL", "SET_UPVAL", "JMP", "JMP_FALSE", "NOT",
        "EQ", "EQV", "ADD", "SUB", "MUL",
        "LT", "LE", "GT", "GE", "NUM_EQ",
        "CONS", "CAR", "CDR", "NULLP", "PAIRP",
        "VEC_REF", "VEC_SET", "VEC_LEN", "CALL", "TAILCALL",
        "CLOSURE", "NEW_ENV", "SET_ENV",
        "BV_REF", "BV_SET", "BV_LEN", "STR_REF", "STR_LEN", "CHAR_INT"
    };
    if (op < sizeof(names) / sizeof(names[0])) return names[op];
    return "UNKNOWN";
}

typedef struct OrgasmDumpGuard {
    NplVal *vm_pack_slot;
    void *prev_vm_state;
    void (*prev_vm_dump)(void *);
} OrgasmDumpGuard;

static void orgasm_dump_val_brief(FILE *out, NplVal v)
{
    if (npl_is_fixnum(v)) {
        fprintf(out, "%lld", (long long)npl_fixnum_value(v));
    } else if (npl_is_nil(v)) {
        fprintf(out, "()");
    } else if (npl_is_true(v)) {
        fprintf(out, "#t");
    } else if (npl_is_false(v)) {
        fprintf(out, "#f");
    } else if (npl_is_char(v)) {
        fprintf(out, "#\\U+%X", (unsigned)npl_char_value(v));
    } else if (npl_is_pair(v)) {
        fprintf(out, "<pair %p>", (void *)npl_pair_ptr(v));
    } else if (npl_is_boxed(v)) {
        fprintf(out, "<box tag=%u %p>", (unsigned)npl_header(v)->tag,
                (void *)npl_header(v));
    } else {
        fprintf(out, "<val 0x%llx>", (unsigned long long)v);
    }
}

void npl_orgasm_dump_state(void *ptr)
{
    OrgasmDumpGuard *guard = (OrgasmDumpGuard *)ptr;
    if (!guard || !guard->vm_pack_slot) return;
    NplVal pack_val = *guard->vm_pack_slot;
    if (!npl_is_boxed(pack_val) || npl_header(pack_val)->tag != BOX_VECTOR) return;
    NplVector *vp = (NplVector *)npl_header(pack_val);
    if (vp->length < VM_PACK_LEN) return;
    int64_t depth = npl_fixnum_value(vp->data[VM_DEPTH]);
    if (depth <= 0) return;

    FILE *out = stderr;
    fprintf(out, "  === ORGASM VM state (depth=%lld) ===\n", (long long)depth);
    NplVector *chunks = (NplVector *)npl_header(vp->data[VM_CHUNK_VEC]);
    NplVector *regs = (NplVector *)npl_header(vp->data[VM_REG_VEC]);
    NplVector *bps = (NplVector *)npl_header(vp->data[VM_BP_VEC]);
    NplVector *ips = (NplVector *)npl_header(vp->data[VM_IP_VEC]);
    size_t show = (size_t)depth < 16u ? (size_t)depth : 16u;
    for (size_t i = 0; i < show; i++) {
        size_t idx = (size_t)depth - 1u - i;
        size_t bp = (size_t)npl_fixnum_value(bps->data[idx]);
        size_t ip = (size_t)npl_fixnum_value(ips->data[idx]);
        NplVal chunk_val = chunks->data[idx];
        const char *cname = "<anonymous>";
        if (npl_is_boxed(chunk_val) && npl_header(chunk_val)->tag == BOX_VECTOR) {
            NplVector *cv = (NplVector *)npl_header(chunk_val);
            if (cv->length >= 3 && npl_is_boxed(cv->data[2]) &&
                npl_header(cv->data[2])->tag == BOX_STRING) {
                cname = (const char *)((NplString *)npl_header(cv->data[2]))->data;
            }
        }
        fprintf(out, "    #%zu %s (ip=%zu bp=%zu)\n", i, cname, ip, bp);
        if (i == 0 && npl_is_boxed(chunk_val) && npl_header(chunk_val)->tag == BOX_VECTOR) {
            NplVector *cv = (NplVector *)npl_header(chunk_val);
            if (cv->length >= 1 && npl_is_boxed(cv->data[0]) &&
                npl_header(cv->data[0])->tag == BOX_BYTEVECTOR) {
                NplBytevector *bv = (NplBytevector *)npl_header(cv->data[0]);
                size_t nins = (size_t)bv->length / 4u;
                size_t cur_ip = (ip > 0 && ip <= nins) ? ip - 1u : ip;
                if (cur_ip < nins) {
                    uint32_t ins = 0;
                    memcpy(&ins, bv->data + cur_ip * 4u, 4u);
                    fprintf(out, "      ins[%zu]: %s a=%u b=%u c=%u\n",
                            cur_ip, orgasm_op_name(ins & 0xFFu),
                            (ins >> 8) & 0xFFu, (ins >> 16) & 0xFFu,
                            (ins >> 24) & 0xFFu);
                }
            }
            fprintf(out, "      regs[0..7]:");
            for (size_t r = 0; r < 8u && bp + r < (size_t)regs->length; r++) {
                fprintf(out, " r%zu=", r);
                orgasm_dump_val_brief(out, regs->data[bp + r]);
            }
            fprintf(out, "\n");
        }
    }
    fflush(out);
}

static void orgasm_cleanup_guard(void *arg)
{
    OrgasmDumpGuard *g = (OrgasmDumpGuard *)arg;
    NplThreadContext *ctx = npl_ctx();
    ctx->vm_state = g->prev_vm_state;
    ctx->vm_dump_fn = g->prev_vm_dump;
}

static NplVal orgasm_alloc_vector(size_t len, NplVal fill)
{
    NplVector *vector = (NplVector *)npl_alloc_object_uninit(
        sizeof(NplVector) + len * sizeof(NplVal));
    vector->header.tag = BOX_VECTOR;
    vector->header.flags = 0;
    vector->length = (uint32_t)len;
    vector->capacity = (uint32_t)len;
    for (size_t i = 0; i < len; i++) vector->data[i] = fill;
    return (NplVal)(uintptr_t)vector | TAG_BOXED;
}

static void orgasm_vec_set(NplVal vec_val, size_t idx, NplVal val)
{
    NplVector *v = (NplVector *)npl_header(vec_val);
    v->data[idx] = val;
    npl_gc_write_barrier(&v->header, val);
}

static void orgasm_ensure_regs(NplVal vm_pack, size_t need)
{
    NplVal reg_vec = ((NplVector *)npl_header(vm_pack))->data[VM_REG_VEC];
    NplVector *rv = (NplVector *)npl_header(reg_vec);
    if ((size_t)rv->length >= need) return;
    size_t cap = (size_t)rv->length;
    while (cap < need) cap *= 2u;
    npl_gc_root(&vm_pack);
    NplVal grown = orgasm_alloc_vector(cap, npl_false());
    NplVal cur_reg = ((NplVector *)npl_header(vm_pack))->data[VM_REG_VEC];
    NplVector *old_rv = (NplVector *)npl_header(cur_reg);
    NplVector *new_rv = (NplVector *)npl_header(grown);
    memcpy(new_rv->data, old_rv->data, (size_t)old_rv->length * sizeof(NplVal));
    orgasm_vec_set(vm_pack, VM_REG_VEC, grown);
    npl_gc_unroot(&vm_pack);
}

static NplVal orgasm_frame_up(NplVal env, unsigned depth)
{
    while (depth > 0) {
        NplVector *v = (NplVector *)npl_header(env);
        env = v->data[0];
        depth--;
    }
    return env;
}

static NplVal orgasm_cps_entry(NplVal closure_env, int64_t argc, NplVal *argv);
static NplVal orgasm_resume_entry(NplVal vm_pack, int64_t argc, NplVal *argv);

static int orgasm_is_vm_closure(NplVal proc)
{
    if (!npl_is_boxed(proc) || npl_header(proc)->tag != BOX_CLOSURE) return 0;
    NplClosure *cl = (NplClosure *)npl_header(proc);
    return cl->function == orgasm_cps_entry;
}

static void orgasm_check_arity(NplVal chunk_val, int64_t user_argc)
{
    NplVector *cv = (NplVector *)npl_header(chunk_val);
    int64_t fixed = npl_fixnum_value(cv->data[3]);
    int rest = !npl_is_false(cv->data[4]);
    int ok = rest ? (user_argc >= fixed) : (user_argc == fixed);
    if (!ok) {
        const char *name = "procedure";
        if (npl_is_boxed(cv->data[2]) &&
            npl_header(cv->data[2])->tag == BOX_STRING) {
            name = (const char *)((NplString *)npl_header(cv->data[2]))->data;
        }
        char msg[128];
        if (rest) {
            snprintf(msg, sizeof(msg),
                     "wrong number of arguments (expected at least %lld, got %lld)",
                     (long long)fixed, (long long)user_argc);
        } else {
            snprintf(msg, sizeof(msg),
                     "wrong number of arguments (expected %lld, got %lld)",
                     (long long)fixed, (long long)user_argc);
        }
        npl_primitive_error(name, msg, npl_fixnum(user_argc));
    }
}

static void orgasm_bind_args_from_regs(NplVal vm_pack, size_t dst_bp,
                                       NplVal chunk_val, int64_t user_argc,
                                       size_t src_base)
{
    NplVector *cv = (NplVector *)npl_header(chunk_val);
    int64_t fixed = npl_fixnum_value(cv->data[3]);
    int rest = !npl_is_false(cv->data[4]);
    NplVal reg_vec = ((NplVector *)npl_header(vm_pack))->data[VM_REG_VEC];
    NplVal *rv = ((NplVector *)npl_header(reg_vec))->data;
    for (int64_t i = 0; i < fixed; i++) {
        orgasm_vec_set(reg_vec, dst_bp + (size_t)i, rv[src_base + (size_t)i]);
    }
    if (rest) {
        NplVal rlist = npl_nil();
        npl_gc_root(&vm_pack);
        npl_gc_root(&rlist);
        for (int64_t i = user_argc - 1; i >= fixed; i--) {
            if ((i & 1023) == 0) npl_safepoint_poll_inline();
            NplVal cur_rv = ((NplVector *)npl_header(vm_pack))->data[VM_REG_VEC];
            NplVal elem = ((NplVector *)npl_header(cur_rv))->data[src_base + (size_t)i];
            rlist = npl_cons(elem, rlist);
        }
        NplVal cur_rv = ((NplVector *)npl_header(vm_pack))->data[VM_REG_VEC];
        orgasm_vec_set(cur_rv, dst_bp + (size_t)fixed, rlist);
        npl_gc_unroot(&rlist);
        npl_gc_unroot(&vm_pack);
    }
}

static void orgasm_bind_init_args(NplVal vm_pack, NplVal chunk_val,
                                  int64_t user_argc, NplVal *args)
{
    NplVector *cv = (NplVector *)npl_header(chunk_val);
    int64_t fixed = npl_fixnum_value(cv->data[3]);
    int rest = !npl_is_false(cv->data[4]);
    NplVal reg_vec = ((NplVector *)npl_header(vm_pack))->data[VM_REG_VEC];
    for (int64_t i = 0; i < fixed; i++) {
        orgasm_vec_set(reg_vec, (size_t)i, args[i]);
    }
    if (rest) {
        size_t stage = (size_t)fixed + 1u;
        npl_gc_root(&vm_pack);
        orgasm_ensure_regs(vm_pack, stage + (size_t)(user_argc - fixed) + 4u);
        NplVal cur_rv = ((NplVector *)npl_header(vm_pack))->data[VM_REG_VEC];
        for (int64_t i = fixed; i < user_argc; i++) {
            orgasm_vec_set(cur_rv, stage + (size_t)(i - fixed), args[i]);
        }
        NplVal rlist = npl_nil();
        npl_gc_root(&rlist);
        for (int64_t i = user_argc - 1; i >= fixed; i--) {
            if ((i & 1023) == 0) npl_safepoint_poll_inline();
            cur_rv = ((NplVector *)npl_header(vm_pack))->data[VM_REG_VEC];
            NplVal elem = ((NplVector *)npl_header(cur_rv))->data[stage + (size_t)(i - fixed)];
            rlist = npl_cons(elem, rlist);
        }
        cur_rv = ((NplVector *)npl_header(vm_pack))->data[VM_REG_VEC];
        orgasm_vec_set(cur_rv, (size_t)fixed, rlist);
        npl_gc_unroot(&rlist);
        npl_gc_unroot(&vm_pack);
    }
}

NplVal npl_orgasm_make_closure(NplVal chunk, NplVal env, NplVal unbound)
{
    if (!npl_is_boxed(chunk) || npl_header(chunk)->tag != BOX_VECTOR)
        npl_primitive_error("orgasm-make-closure", "expected chunk vector", chunk);
    NplVector *cv = (NplVector *)npl_header(chunk);
    int64_t fixed = npl_fixnum_value(cv->data[3]);
    int rest = !npl_is_false(cv->data[4]);
    int64_t cps_arity = rest ? -(fixed + 1) - 1 : (fixed + 1);
    npl_gc_root(&chunk);
    npl_gc_root(&env);
    npl_gc_root(&unbound);
    NplVal pack = orgasm_alloc_vector(3, npl_false());
    orgasm_vec_set(pack, 0, chunk);
    orgasm_vec_set(pack, 1, env);
    orgasm_vec_set(pack, 2, unbound);
    NplVal cl = npl_make_closure(orgasm_cps_entry, pack, cps_arity);
    if (cv->length >= 3 && npl_is_boxed(cv->data[2]) &&
        npl_header(cv->data[2])->tag == BOX_STRING) {
        npl_closure_set_name(cl, cv->data[2]);
    }
    npl_gc_unroot(&unbound);
    npl_gc_unroot(&env);
    npl_gc_unroot(&chunk);
    return cl;
}

static void orgasm_ensure_frames(NplVal vm_pack, size_t need)
{
    NplVector *vp = (NplVector *)npl_header(vm_pack);
    size_t cap = (size_t)((NplVector *)npl_header(vp->data[VM_CHUNK_VEC]))->length;
    if (cap >= need) return;
    size_t new_cap = cap * 2u;
    while (new_cap < need) new_cap *= 2u;
    if (new_cap > ORGASM_MAX_FRAMES) new_cap = ORGASM_MAX_FRAMES;
    npl_gc_root(&vm_pack);
    static const size_t fslots[5] = {
        VM_CHUNK_VEC, VM_ENV_VEC, VM_BP_VEC, VM_IP_VEC, VM_RET_VEC
    };
    for (int s = 0; s < 5; s++) {
        NplVal fill = (s < 2) ? npl_false() : npl_fixnum(0);
        NplVal grown = orgasm_alloc_vector(new_cap, fill);
        NplVal old_v = ((NplVector *)npl_header(vm_pack))->data[fslots[s]];
        NplVector *ov = (NplVector *)npl_header(old_v);
        NplVector *nv = (NplVector *)npl_header(grown);
        memcpy(nv->data, ov->data, (size_t)ov->length * sizeof(NplVal));
        orgasm_vec_set(vm_pack, fslots[s], grown);
    }
    npl_gc_unroot(&vm_pack);
}

static NplVal orgasm_make_vm_pack(NplVal init_chunk, NplVal init_env,
                                  NplVal cont, NplVal unbound)
{
    npl_gc_root(&init_chunk);
    npl_gc_root(&init_env);
    npl_gc_root(&cont);
    npl_gc_root(&unbound);
    NplVal vm_pack = orgasm_alloc_vector(VM_PACK_LEN, npl_false());
    npl_gc_root(&vm_pack);
    size_t init_max = (size_t)npl_fixnum_value(
        ((NplVector *)npl_header(init_chunk))->data[5]);
    size_t rcap = init_max + 4u;
    if (rcap < 8u) rcap = 8u;
    orgasm_vec_set(vm_pack, VM_REG_VEC, orgasm_alloc_vector(rcap, npl_false()));
    orgasm_vec_set(vm_pack, VM_CHUNK_VEC, orgasm_alloc_vector(ORGASM_INIT_FRAMES, npl_false()));
    orgasm_vec_set(vm_pack, VM_ENV_VEC, orgasm_alloc_vector(ORGASM_INIT_FRAMES, npl_false()));
    orgasm_vec_set(vm_pack, VM_BP_VEC, orgasm_alloc_vector(ORGASM_INIT_FRAMES, npl_fixnum(0)));
    orgasm_vec_set(vm_pack, VM_IP_VEC, orgasm_alloc_vector(ORGASM_INIT_FRAMES, npl_fixnum(0)));
    orgasm_vec_set(vm_pack, VM_RET_VEC, orgasm_alloc_vector(ORGASM_INIT_FRAMES, npl_fixnum(0)));
    orgasm_vec_set(vm_pack, VM_DEPTH, npl_fixnum(1));
    orgasm_vec_set(vm_pack, VM_CONT, cont);
    orgasm_vec_set(vm_pack, VM_UNBOUND, unbound);
    orgasm_vec_set(vm_pack, VM_SUSPEND_R, npl_fixnum(0));
    NplVector *vp = (NplVector *)npl_header(vm_pack);
    orgasm_vec_set(vp->data[VM_CHUNK_VEC], 0, init_chunk);
    orgasm_vec_set(vp->data[VM_ENV_VEC], 0, init_env);
    npl_gc_unroot(&vm_pack);
    npl_gc_unroot(&unbound);
    npl_gc_unroot(&cont);
    npl_gc_unroot(&init_env);
    npl_gc_unroot(&init_chunk);
    return vm_pack;
}

static void orgasm_tail_to_external(NplVal proc, NplVal cont,
                                    NplVal *arg_src, unsigned argc)
{
    NplVal tmp[65];
    NplVal *argv = (argc < 64u) ? tmp : (NplVal *)malloc(((size_t)argc + 1u) * sizeof(NplVal));
    if (!argv) npl_primitive_error("orgasm-vm", "out of memory", npl_false());
    for (unsigned i = 0; i < argc; i++) argv[i] = arg_src[i];
    argv[argc] = cont;
    if (argv != tmp) npl_cleanup_push(free, argv);
    npl_tail_request_closure(proc, (int64_t)argc + 1, argv);
    if (argv != tmp) {
        npl_cleanup_pop();
        free(argv);
    }
}

/* Main ORGASM bytecode dispatch loop. Always exits by scheduling a CPS tail
 * request on the main trampoline (either returning to VM_CONT or calling an
 * external closure with orgasm_resume_entry as its continuation). */
static NplVal orgasm_loop(NplVal vm_pack)
{
    npl_gc_root(&vm_pack);

    OrgasmDumpGuard guard;
    NplThreadContext *ctx = npl_ctx();
    guard.vm_pack_slot = &vm_pack;
    guard.prev_vm_state = ctx->vm_state;
    guard.prev_vm_dump = ctx->vm_dump_fn;
    ctx->vm_state = &guard;
    ctx->vm_dump_fn = npl_orgasm_dump_state;
    npl_cleanup_push(orgasm_cleanup_guard, &guard);

    for (;;) {
        NplVector *vp = (NplVector *)npl_header(vm_pack);
        size_t depth = (size_t)npl_fixnum_value(vp->data[VM_DEPTH]);
        size_t fi = depth - 1u;
        NplVal reg_vec = vp->data[VM_REG_VEC];
        NplVal chunk_vec = vp->data[VM_CHUNK_VEC];
        NplVal env_vec = vp->data[VM_ENV_VEC];
        NplVal bp_vec = vp->data[VM_BP_VEC];
        NplVal ip_vec = vp->data[VM_IP_VEC];
        NplVal ret_vec = vp->data[VM_RET_VEC];

        size_t bp = (size_t)npl_fixnum_value(((NplVector *)npl_header(bp_vec))->data[fi]);
        size_t ip = (size_t)npl_fixnum_value(((NplVector *)npl_header(ip_vec))->data[fi]);
        NplVector *chunk_v = (NplVector *)npl_header(((NplVector *)npl_header(chunk_vec))->data[fi]);
        NplBytevector *code_bv = (NplBytevector *)npl_header(chunk_v->data[0]);
        NplVector *consts_v = (NplVector *)npl_header(chunk_v->data[1]);
        NplVal *regs = ((NplVector *)npl_header(reg_vec))->data + bp;

        uint32_t ins = 0;
        memcpy(&ins, code_bv->data + ip * 4u, 4u);
        ip++;
        ((NplVector *)npl_header(ip_vec))->data[fi] = npl_fixnum((int64_t)ip);

        unsigned op = ins & 0xFFu;
        unsigned a = (ins >> 8) & 0xFFu;
        unsigned b = (ins >> 16) & 0xFFu;
        unsigned c = (ins >> 24) & 0xFFu;
        unsigned bx = (ins >> 16) & 0xFFFFu;
        int16_t sbx = (int16_t)bx;

        switch (op) {
        case OP_RET: {
            NplVal ret = regs[a];
            orgasm_vec_set(chunk_vec, fi, npl_false());
            orgasm_vec_set(env_vec, fi, npl_false());
            depth--;
            vp->data[VM_DEPTH] = npl_fixnum((int64_t)depth);
            if (depth == 0) {
                NplVal cont = vp->data[VM_CONT];
                NplVal rargv[1];
                rargv[0] = ret;
                orgasm_cleanup_guard(&guard);
                npl_cleanup_pop();
                npl_gc_unroot(&vm_pack);
                npl_tail_request_closure(cont, 1, rargv);
                return npl_nil();
            }
            size_t caller_bp = (size_t)npl_fixnum_value(
                ((NplVector *)npl_header(bp_vec))->data[depth - 1u]);
            size_t ret_reg = (size_t)npl_fixnum_value(
                ((NplVector *)npl_header(ret_vec))->data[fi]);
            orgasm_vec_set(reg_vec, caller_bp + ret_reg, ret);
            break;
        }
        case OP_CONST:
            orgasm_vec_set(reg_vec, bp + a, consts_v->data[bx]);
            break;
        case OP_MOV:
            orgasm_vec_set(reg_vec, bp + a, regs[b]);
            break;
        case OP_GET_GLOBAL: {
            NplVal cell = consts_v->data[bx];
            NplVal val = npl_car(cell);
            if (val == vp->data[VM_UNBOUND]) {
                npl_primitive_error("eval", "unbound identifier", npl_cdr(cell));
            }
            orgasm_vec_set(reg_vec, bp + a, val);
            break;
        }
        case OP_SET_GLOBAL: {
            NplVal cell = consts_v->data[bx];
            NplPair *p = npl_pair_ptr(cell);
            p->car = regs[a];
            npl_gc_pair_write_barrier(p, regs[a]);
            break;
        }
        case OP_GET_UPVAL: {
            NplVal cur_env = ((NplVector *)npl_header(env_vec))->data[fi];
            NplVal target = orgasm_frame_up(cur_env, b);
            NplVal val = ((NplVector *)npl_header(target))->data[c];
            orgasm_vec_set(reg_vec, bp + a, val);
            break;
        }
        case OP_SET_UPVAL: {
            NplVal cur_env = ((NplVector *)npl_header(env_vec))->data[fi];
            NplVal target = orgasm_frame_up(cur_env, b);
            orgasm_vec_set(target, c, regs[a]);
            break;
        }
        case OP_JMP:
            ip = (size_t)((intptr_t)ip + sbx);
            ((NplVector *)npl_header(ip_vec))->data[fi] = npl_fixnum((int64_t)ip);
            if (sbx < 0) npl_safepoint_poll_inline();
            break;
        case OP_JMP_FALSE:
            if (npl_is_false(regs[a])) {
                ip = (size_t)((intptr_t)ip + sbx);
                ((NplVector *)npl_header(ip_vec))->data[fi] = npl_fixnum((int64_t)ip);
                if (sbx < 0) npl_safepoint_poll_inline();
            }
            break;
        case OP_NOT:
            orgasm_vec_set(reg_vec, bp + a,
                           npl_is_false(regs[b]) ? npl_true() : npl_false());
            break;
        case OP_EQ:
            orgasm_vec_set(reg_vec, bp + a,
                           (regs[b] == regs[c]) ? npl_true() : npl_false());
            break;
        case OP_EQV: {
            NplVal r = npl_eqv(regs[b], regs[c]);
            orgasm_vec_set(((NplVector *)npl_header(vm_pack))->data[VM_REG_VEC], bp + a, r);
            break;
        }
        case OP_ADD: {
            NplVal vb = regs[b], vc = regs[c], res;
            if (npl_is_fixnum(vb) && npl_is_fixnum(vc)) {
                int64_t x = npl_fixnum_value(vb), y = npl_fixnum_value(vc);
                int64_t s = x + y;
                if (s >= NPL_FIXNUM_MIN && s <= NPL_FIXNUM_MAX) {
                    orgasm_vec_set(reg_vec, bp + a, npl_fixnum(s));
                    break;
                }
            }
            res = npl_number_add(vb, vc);
            orgasm_vec_set(((NplVector *)npl_header(vm_pack))->data[VM_REG_VEC], bp + a, res);
            break;
        }
        case OP_SUB: {
            NplVal vb = regs[b], vc = regs[c], res;
            if (npl_is_fixnum(vb) && npl_is_fixnum(vc)) {
                int64_t x = npl_fixnum_value(vb), y = npl_fixnum_value(vc);
                int64_t s = x - y;
                if (s >= NPL_FIXNUM_MIN && s <= NPL_FIXNUM_MAX) {
                    orgasm_vec_set(reg_vec, bp + a, npl_fixnum(s));
                    break;
                }
            }
            res = npl_number_sub(vb, vc);
            orgasm_vec_set(((NplVector *)npl_header(vm_pack))->data[VM_REG_VEC], bp + a, res);
            break;
        }
        case OP_MUL: {
            NplVal vb = regs[b], vc = regs[c], res;
            if (npl_is_fixnum(vb) && npl_is_fixnum(vc)) {
                int64_t x = npl_fixnum_value(vb), y = npl_fixnum_value(vc);
                if (x >= -1073741824LL && x <= 1073741824LL &&
                    y >= -1073741824LL && y <= 1073741824LL) {
                    orgasm_vec_set(reg_vec, bp + a, npl_fixnum(x * y));
                    break;
                }
            }
            res = npl_number_mul(vb, vc);
            orgasm_vec_set(((NplVector *)npl_header(vm_pack))->data[VM_REG_VEC], bp + a, res);
            break;
        }
        case OP_LT:
        case OP_LE:
        case OP_GT:
        case OP_GE:
        case OP_NUM_EQ: {
            NplVal vb = regs[b], vc = regs[c];
            int cmp;
            if (npl_is_fixnum(vb) && npl_is_fixnum(vc)) {
                int64_t x = npl_fixnum_value(vb), y = npl_fixnum_value(vc);
                cmp = (x < y) ? -1 : (x > y ? 1 : 0);
            } else {
                cmp = npl_number_compare(vb, vc);
            }
            int truth = 0;
            if (op == OP_LT) truth = (cmp < 0);
            else if (op == OP_LE) truth = (cmp <= 0);
            else if (op == OP_GT) truth = (cmp > 0);
            else if (op == OP_GE) truth = (cmp >= 0);
            else truth = (cmp == 0);
            orgasm_vec_set(((NplVector *)npl_header(vm_pack))->data[VM_REG_VEC],
                           bp + a, truth ? npl_true() : npl_false());
            break;
        }
        case OP_CONS: {
            NplVal r = npl_cons(regs[b], regs[c]);
            orgasm_vec_set(((NplVector *)npl_header(vm_pack))->data[VM_REG_VEC], bp + a, r);
            break;
        }
        case OP_CAR: {
            NplVal r = npl_car(regs[b]);
            orgasm_vec_set(((NplVector *)npl_header(vm_pack))->data[VM_REG_VEC], bp + a, r);
            break;
        }
        case OP_CDR: {
            NplVal r = npl_cdr(regs[b]);
            orgasm_vec_set(((NplVector *)npl_header(vm_pack))->data[VM_REG_VEC], bp + a, r);
            break;
        }
        case OP_NULLP:
            orgasm_vec_set(reg_vec, bp + a,
                           npl_is_nil(regs[b]) ? npl_true() : npl_false());
            break;
        case OP_PAIRP:
            orgasm_vec_set(reg_vec, bp + a,
                           npl_is_pair(regs[b]) ? npl_true() : npl_false());
            break;
        case OP_VEC_REF: {
            NplVal r = npl_vector_ref(regs[b], regs[c]);
            orgasm_vec_set(((NplVector *)npl_header(vm_pack))->data[VM_REG_VEC], bp + a, r);
            break;
        }
        case OP_VEC_SET:
            (void)npl_vector_set(regs[a], regs[b], regs[c]);
            break;
        case OP_VEC_LEN: {
            NplVal r = npl_vector_length(regs[b]);
            orgasm_vec_set(((NplVector *)npl_header(vm_pack))->data[VM_REG_VEC], bp + a, r);
            break;
        }
        case OP_CALL: {
            NplVal proc = regs[b];
            if (orgasm_is_vm_closure(proc) && depth < ORGASM_MAX_FRAMES) {
                NplClosure *cl = (NplClosure *)npl_header(proc);
                NplVector *pack = (NplVector *)npl_header(cl->environment);
                NplVal callee_chunk = pack->data[0];
                NplVal callee_env = pack->data[1];
                orgasm_check_arity(callee_chunk, (int64_t)c);
                size_t cur_max = (size_t)npl_fixnum_value(chunk_v->data[5]);
                size_t next_bp = bp + cur_max;
                size_t callee_max = (size_t)npl_fixnum_value(
                    ((NplVector *)npl_header(callee_chunk))->data[5]);
                npl_gc_root(&callee_chunk);
                npl_gc_root(&callee_env);
                orgasm_ensure_frames(vm_pack, depth + 1u);
                orgasm_ensure_regs(vm_pack, next_bp + callee_max + 8u);
                orgasm_bind_args_from_regs(vm_pack, next_bp, callee_chunk,
                                           (int64_t)c, bp + b + 1u);
                vp = (NplVector *)npl_header(vm_pack);
                ((NplVector *)npl_header(vp->data[VM_BP_VEC]))->data[depth] = npl_fixnum((int64_t)next_bp);
                ((NplVector *)npl_header(vp->data[VM_IP_VEC]))->data[depth] = npl_fixnum(0);
                ((NplVector *)npl_header(vp->data[VM_RET_VEC]))->data[depth] = npl_fixnum((int64_t)a);
                orgasm_vec_set(vp->data[VM_CHUNK_VEC], depth, callee_chunk);
                orgasm_vec_set(vp->data[VM_ENV_VEC], depth, callee_env);
                vp->data[VM_DEPTH] = npl_fixnum((int64_t)(depth + 1u));
                npl_gc_unroot(&callee_env);
                npl_gc_unroot(&callee_chunk);
            } else {
                /* Direct CPS trampoline handoff: suspend VM and resume on return. */
                vp->data[VM_SUSPEND_R] = npl_fixnum((int64_t)a);
                npl_gc_root(&proc);
                NplVal k_resume = npl_make_closure(orgasm_resume_entry, vm_pack, -1);
                npl_gc_root(&k_resume);
                NplVal cur_rv = ((NplVector *)npl_header(vm_pack))->data[VM_REG_VEC];
                NplVal *arg_src = ((NplVector *)npl_header(cur_rv))->data + bp + b + 1u;
                orgasm_cleanup_guard(&guard);
                npl_cleanup_pop();
                orgasm_tail_to_external(proc, k_resume, arg_src, c);
                npl_gc_unroot(&k_resume);
                npl_gc_unroot(&proc);
                npl_gc_unroot(&vm_pack);
                return npl_nil();
            }
            break;
        }
        case OP_TAILCALL: {
            npl_safepoint_poll_inline();
            NplVal proc = regs[b];
            if (orgasm_is_vm_closure(proc)) {
                NplClosure *cl = (NplClosure *)npl_header(proc);
                NplVector *pack = (NplVector *)npl_header(cl->environment);
                NplVal callee_chunk = pack->data[0];
                NplVal callee_env = pack->data[1];
                orgasm_check_arity(callee_chunk, (int64_t)c);
                size_t callee_max = (size_t)npl_fixnum_value(
                    ((NplVector *)npl_header(callee_chunk))->data[5]);
                npl_gc_root(&callee_chunk);
                npl_gc_root(&callee_env);
                size_t stage = bp + b + 1u;
                orgasm_ensure_regs(vm_pack, bp + callee_max + (size_t)c + 8u);
                orgasm_bind_args_from_regs(vm_pack, bp, callee_chunk, (int64_t)c, stage);
                vp = (NplVector *)npl_header(vm_pack);
                ((NplVector *)npl_header(vp->data[VM_IP_VEC]))->data[fi] = npl_fixnum(0);
                orgasm_vec_set(vp->data[VM_CHUNK_VEC], fi, callee_chunk);
                orgasm_vec_set(vp->data[VM_ENV_VEC], fi, callee_env);
                npl_gc_unroot(&callee_env);
                npl_gc_unroot(&callee_chunk);
            } else if (depth == 1u) {
                /* True O(1) tail handoff directly to top-level CPS continuation! */
                NplVal cont = vp->data[VM_CONT];
                orgasm_cleanup_guard(&guard);
                npl_cleanup_pop();
                orgasm_tail_to_external(proc, cont, regs + b + 1u, c);
                npl_gc_unroot(&vm_pack);
                return npl_nil();
            } else {
                /* Tail call from nested VM frame to external proc: pop frame and resume caller. */
                size_t ret_reg = (size_t)npl_fixnum_value(
                    ((NplVector *)npl_header(ret_vec))->data[fi]);
                orgasm_vec_set(chunk_vec, fi, npl_false());
                orgasm_vec_set(env_vec, fi, npl_false());
                vp->data[VM_DEPTH] = npl_fixnum((int64_t)(depth - 1u));
                vp->data[VM_SUSPEND_R] = npl_fixnum((int64_t)ret_reg);
                npl_gc_root(&proc);
                NplVal k_resume = npl_make_closure(orgasm_resume_entry, vm_pack, -1);
                npl_gc_root(&k_resume);
                NplVal cur_rv = ((NplVector *)npl_header(vm_pack))->data[VM_REG_VEC];
                NplVal *arg_src = ((NplVector *)npl_header(cur_rv))->data + bp + b + 1u;
                orgasm_cleanup_guard(&guard);
                npl_cleanup_pop();
                orgasm_tail_to_external(proc, k_resume, arg_src, c);
                npl_gc_unroot(&k_resume);
                npl_gc_unroot(&proc);
                npl_gc_unroot(&vm_pack);
                return npl_nil();
            }
            break;
        }
        case OP_CLOSURE: {
            NplVal sub_chunk = consts_v->data[bx];
            NplVal cur_env = ((NplVector *)npl_header(env_vec))->data[fi];
            NplVal cl = npl_orgasm_make_closure(sub_chunk, cur_env, vp->data[VM_UNBOUND]);
            orgasm_vec_set(((NplVector *)npl_header(vm_pack))->data[VM_REG_VEC], bp + a, cl);
            break;
        }
        case OP_NEW_ENV: {
            NplVal cur_env = ((NplVector *)npl_header(env_vec))->data[fi];
            npl_gc_root(&cur_env);
            orgasm_vec_set(reg_vec, bp + a, cur_env);
            NplVal env_v = orgasm_alloc_vector((size_t)b + 1u, npl_false());
            orgasm_vec_set(env_v, 0, cur_env);
            vp = (NplVector *)npl_header(vm_pack);
            NplVal *cur_regs = ((NplVector *)npl_header(vp->data[VM_REG_VEC]))->data + bp;
            for (unsigned i = 0; i < b; i++) {
                orgasm_vec_set(env_v, (size_t)i + 1u, cur_regs[c + i]);
            }
            orgasm_vec_set(vp->data[VM_ENV_VEC], fi, env_v);
            npl_gc_unroot(&cur_env);
            break;
        }
        case OP_SET_ENV:
            orgasm_vec_set(env_vec, fi, regs[a]);
            break;
        case OP_BV_REF: {
            NplVal r = npl_bytevector_ref(regs[b], regs[c]);
            orgasm_vec_set(((NplVector *)npl_header(vm_pack))->data[VM_REG_VEC], bp + a, r);
            break;
        }
        case OP_BV_SET:
            (void)npl_bytevector_set(regs[a], regs[b], regs[c]);
            break;
        case OP_BV_LEN: {
            NplVal r = npl_bytevector_length(regs[b]);
            orgasm_vec_set(((NplVector *)npl_header(vm_pack))->data[VM_REG_VEC], bp + a, r);
            break;
        }
        case OP_STR_REF: {
            NplVal r = npl_string_char_ref(regs[b], regs[c]);
            orgasm_vec_set(((NplVector *)npl_header(vm_pack))->data[VM_REG_VEC], bp + a, r);
            break;
        }
        case OP_STR_LEN: {
            NplVal r = npl_fixnum(npl_string_length(regs[b]));
            orgasm_vec_set(reg_vec, bp + a, r);
            break;
        }
        case OP_CHAR_INT: {
            NplVal v = regs[b];
            if (!npl_is_char(v))
                npl_primitive_error("char->integer", "expected a character", v);
            orgasm_vec_set(reg_vec, bp + a, npl_fixnum((int64_t)npl_char_value(v)));
            break;
        }
        default:
            npl_primitive_error("orgasm-vm", "unknown opcode", npl_fixnum((int64_t)op));
        }
    }
}

static NplVal orgasm_clone_pack(NplVal src)
{
    npl_gc_root(&src);
    NplVector *svp = (NplVector *)npl_header(src);
    size_t depth = (size_t)npl_fixnum_value(svp->data[VM_DEPTH]);
    NplVector *s_rv = (NplVector *)npl_header(svp->data[VM_REG_VEC]);
    size_t rlen = (size_t)s_rv->length;
    size_t active_regs = rlen;
    if (depth > 0) {
        size_t fi = depth - 1u;
        size_t bp = (size_t)npl_fixnum_value(((NplVector *)npl_header(svp->data[VM_BP_VEC]))->data[fi]);
        NplVector *cv = (NplVector *)npl_header(((NplVector *)npl_header(svp->data[VM_CHUNK_VEC]))->data[fi]);
        size_t cur_max = (size_t)npl_fixnum_value(cv->data[5]);
        size_t need = bp + cur_max + 16u;
        if (need < active_regs) active_regs = need;
    }
    size_t fcap = depth < ORGASM_INIT_FRAMES ? ORGASM_INIT_FRAMES : depth;
    NplVal dst = orgasm_alloc_vector(VM_PACK_LEN, npl_false());
    npl_gc_root(&dst);
    NplVal d_reg = orgasm_alloc_vector(active_regs < 8u ? 8u : active_regs, npl_false());
    orgasm_vec_set(dst, VM_REG_VEC, d_reg);
    orgasm_vec_set(dst, VM_CHUNK_VEC, orgasm_alloc_vector(fcap, npl_false()));
    orgasm_vec_set(dst, VM_ENV_VEC, orgasm_alloc_vector(fcap, npl_false()));
    orgasm_vec_set(dst, VM_BP_VEC, orgasm_alloc_vector(fcap, npl_fixnum(0)));
    orgasm_vec_set(dst, VM_IP_VEC, orgasm_alloc_vector(fcap, npl_fixnum(0)));
    orgasm_vec_set(dst, VM_RET_VEC, orgasm_alloc_vector(fcap, npl_fixnum(0)));
    svp = (NplVector *)npl_header(src);
    NplVector *dvp = (NplVector *)npl_header(dst);
    dvp->data[VM_DEPTH] = svp->data[VM_DEPTH];
    orgasm_vec_set(dst, VM_CONT, svp->data[VM_CONT]);
    orgasm_vec_set(dst, VM_UNBOUND, svp->data[VM_UNBOUND]);
    dvp->data[VM_SUSPEND_R] = svp->data[VM_SUSPEND_R];
    s_rv = (NplVector *)npl_header(svp->data[VM_REG_VEC]);
    NplVector *d_rv = (NplVector *)npl_header(dvp->data[VM_REG_VEC]);
    size_t copy_r = active_regs <= (size_t)s_rv->length ? active_regs : (size_t)s_rv->length;
    memcpy(d_rv->data, s_rv->data, copy_r * sizeof(NplVal));
    for (size_t i = 0; i < depth; i++) {
        orgasm_vec_set(dvp->data[VM_CHUNK_VEC], i, ((NplVector *)npl_header(svp->data[VM_CHUNK_VEC]))->data[i]);
        orgasm_vec_set(dvp->data[VM_ENV_VEC], i, ((NplVector *)npl_header(svp->data[VM_ENV_VEC]))->data[i]);
        ((NplVector *)npl_header(dvp->data[VM_BP_VEC]))->data[i] = ((NplVector *)npl_header(svp->data[VM_BP_VEC]))->data[i];
        ((NplVector *)npl_header(dvp->data[VM_IP_VEC]))->data[i] = ((NplVector *)npl_header(svp->data[VM_IP_VEC]))->data[i];
        ((NplVector *)npl_header(dvp->data[VM_RET_VEC]))->data[i] = ((NplVector *)npl_header(svp->data[VM_RET_VEC]))->data[i];
    }
    npl_gc_unroot(&dst);
    npl_gc_unroot(&src);
    return dst;
}

static NplVal orgasm_resume_entry(NplVal snap_pack, int64_t argc, NplVal *argv)
{
    if (argc != 1) {
        npl_primitive_error("value context", "expected 1 value", npl_fixnum(argc));
    }
    NplVal ret = argv[0];
    if (npl_is_boxed(ret) && npl_header(ret)->tag == BOX_VALUES) {
        NplValues *values = (NplValues *)npl_header(ret);
        npl_primitive_error("value context", "expected 1 value",
                            npl_fixnum((int64_t)values->count));
    }
    npl_gc_root(&ret);
    NplVal vm_pack = orgasm_clone_pack(snap_pack);
    NplVector *vp = (NplVector *)npl_header(vm_pack);
    size_t depth = (size_t)npl_fixnum_value(vp->data[VM_DEPTH]);
    size_t fi = depth - 1u;
    size_t bp = (size_t)npl_fixnum_value(((NplVector *)npl_header(vp->data[VM_BP_VEC]))->data[fi]);
    size_t dst_reg = (size_t)npl_fixnum_value(vp->data[VM_SUSPEND_R]);
    orgasm_vec_set(vp->data[VM_REG_VEC], bp + dst_reg, ret);
    npl_gc_unroot(&ret);
    return orgasm_loop(vm_pack);
}

static NplVal orgasm_cps_entry(NplVal closure_env, int64_t argc, NplVal *argv)
{
    NplVector *pack = (NplVector *)npl_header(closure_env);
    NplVal chunk = pack->data[0];
    NplVal env = pack->data[1];
    NplVal unbound = pack->data[2];
    NplVal cont = argv[argc - 1];
    orgasm_check_arity(chunk, argc - 1);
    npl_gc_root(&chunk);
    NplVal vm_pack = orgasm_make_vm_pack(chunk, env, cont, unbound);
    npl_gc_root(&vm_pack);
    orgasm_bind_init_args(vm_pack, chunk, argc - 1, argv);
    npl_gc_unroot(&vm_pack);
    npl_gc_unroot(&chunk);
    return orgasm_loop(vm_pack);
}

NplVal npl_orgasm_run_chunk(NplVal chunk, NplVal env, NplVal unbound)
{
    NplVal cl = npl_orgasm_make_closure(chunk, env, unbound);
    return npl_apply_sync(cl, 0, NULL);
}

NplVal npl_orgasm_closure_p(NplVal val)
{
    return orgasm_is_vm_closure(val) ? npl_true() : npl_false();
}
