/*
 * orgasm_vm.c — ORGASM (Organized Assembly) register-based bytecode VM for
 * npli / (scheme internal evaluator).
 *
 * Design:
 * - 32-bit fixed-width register bytecode stored in immutable NplBytevector.
 * - Direct VM-to-VM call & O(1) tail-call dispatch inside one C99 loop.
 * - Full interop with compiled Scheme/C code: every ORGASM closure is a
 *   standard NplClosure backed by npl_orgasm_cps_entry.
 * - GC-safe: register bank and call-frame chunk/env tables live in rooted
 *   NplVectors; cleanup handler restores CTX->vm_state and unroots on unwind.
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
    OP_SET_ENV    = 32
};

static const char *orgasm_op_name(unsigned op)
{
    static const char *const names[] = {
        "RET", "CONST", "MOV", "GET_GLOBAL", "SET_GLOBAL",
        "GET_UPVAL", "SET_UPVAL", "JMP", "JMP_FALSE", "NOT",
        "EQ", "EQV", "ADD", "SUB", "MUL",
        "LT", "LE", "GT", "GE", "NUM_EQ",
        "CONS", "CAR", "CDR", "NULLP", "PAIRP",
        "VEC_REF", "VEC_SET", "VEC_LEN", "CALL", "TAILCALL",
        "CLOSURE", "NEW_ENV", "SET_ENV"
    };
    if (op < sizeof(names) / sizeof(names[0])) return names[op];
    return "UNKNOWN";
}

#define ORGASM_MAX_FRAMES 512
#define ORGASM_INIT_REGS  4096

typedef struct OrgasmFrame {
    size_t bp;          /* base index in reg_vec */
    size_t ip;          /* instruction index (uint32_t offset) */
    uint8_t ret_reg;    /* destination register in caller frame */
} OrgasmFrame;

typedef struct OrgasmVmState {
    NplVal reg_vec;
    NplVal chunk_vec;
    NplVal env_vec;
    NplVal unbound;
    OrgasmFrame frames[ORGASM_MAX_FRAMES];
    size_t depth;       /* number of active frames (current is depth - 1) */
    void *prev_vm_state;
    void (*prev_vm_dump)(void *);
} OrgasmVmState;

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
    OrgasmVmState *vm = (OrgasmVmState *)ptr;
    if (!vm || vm->depth == 0) return;
    FILE *out = stderr;
    fprintf(out, "  === ORGASM VM state (depth=%zu) ===\n", vm->depth);
    NplVector *chunks = (NplVector *)npl_header(vm->chunk_vec);
    NplVector *regs = (NplVector *)npl_header(vm->reg_vec);
    size_t show = vm->depth < 16 ? vm->depth : 16;
    for (size_t i = 0; i < show; i++) {
        size_t idx = vm->depth - 1 - i;
        OrgasmFrame *f = &vm->frames[idx];
        NplVal chunk_val = chunks->data[idx];
        const char *cname = "<anonymous>";
        if (npl_is_boxed(chunk_val) && npl_header(chunk_val)->tag == BOX_VECTOR) {
            NplVector *cv = (NplVector *)npl_header(chunk_val);
            if (cv->length >= 3 && npl_is_boxed(cv->data[2]) &&
                npl_header(cv->data[2])->tag == BOX_STRING) {
                NplString *ns = (NplString *)npl_header(cv->data[2]);
                cname = (const char *)ns->data;
            }
        }
        fprintf(out, "    #%zu %s (ip=%zu bp=%zu)\n", i, cname, f->ip, f->bp);
        if (i == 0 && npl_is_boxed(chunk_val) && npl_header(chunk_val)->tag == BOX_VECTOR) {
            NplVector *cv = (NplVector *)npl_header(chunk_val);
            if (cv->length >= 1 && npl_is_boxed(cv->data[0]) &&
                npl_header(cv->data[0])->tag == BOX_BYTEVECTOR) {
                NplBytevector *bv = (NplBytevector *)npl_header(cv->data[0]);
                size_t nins = (size_t)bv->length / 4u;
                size_t cur_ip = (f->ip > 0 && f->ip <= nins) ? f->ip - 1 : f->ip;
                if (cur_ip < nins) {
                    uint32_t ins = 0;
                    memcpy(&ins, bv->data + cur_ip * 4u, 4u);
                    unsigned op = ins & 0xFFu;
                    unsigned a = (ins >> 8) & 0xFFu;
                    unsigned b = (ins >> 16) & 0xFFu;
                    unsigned c = (ins >> 24) & 0xFFu;
                    fprintf(out, "      ins[%zu]: %s a=%u b=%u c=%u\n",
                            cur_ip, orgasm_op_name(op), a, b, c);
                }
            }
            fprintf(out, "      regs[0..7]:");
            for (size_t r = 0; r < 8 && f->bp + r < (size_t)regs->length; r++) {
                fprintf(out, " r%zu=", r);
                orgasm_dump_val_brief(out, regs->data[f->bp + r]);
            }
            fprintf(out, "\n");
        }
    }
    fflush(out);
}

static void orgasm_cleanup_vm(void *arg)
{
    OrgasmVmState *vm = (OrgasmVmState *)arg;
    NplThreadContext *ctx = npl_ctx();
    ctx->vm_state = vm->prev_vm_state;
    ctx->vm_dump_fn = vm->prev_vm_dump;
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

static void orgasm_ensure_regs(OrgasmVmState *vm, size_t need)
{
    NplVector *rv = (NplVector *)npl_header(vm->reg_vec);
    if ((size_t)rv->length >= need) return;
    size_t cap = (size_t)rv->length;
    while (cap < need) cap *= 2u;
    NplVal grown = orgasm_alloc_vector(cap, npl_false());
    NplVector *old_rv = (NplVector *)npl_header(vm->reg_vec);
    NplVector *new_rv = (NplVector *)npl_header(grown);
    memcpy(new_rv->data, old_rv->data,
           (size_t)old_rv->length * sizeof(NplVal));
    vm->reg_vec = grown;
}

static void orgasm_vec_set(NplVal vec_val, size_t idx, NplVal val)
{
    NplVector *v = (NplVector *)npl_header(vec_val);
    v->data[idx] = val;
    npl_gc_write_barrier(&v->header, val);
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

static void orgasm_bind_args_from_regs(OrgasmVmState *vm, size_t dst_bp,
                                       NplVal chunk_val, int64_t user_argc,
                                       size_t src_base)
{
    NplVector *cv = (NplVector *)npl_header(chunk_val);
    int64_t fixed = npl_fixnum_value(cv->data[3]);
    int rest = !npl_is_false(cv->data[4]);
    /* Copy fixed args first (handle potential overlap when dst_bp == src_bp
     * in TAILCALL by copying via temporary stack array only before cons). */
    NplVal *rv = ((NplVector *)npl_header(vm->reg_vec))->data;
    for (int64_t i = 0; i < fixed; i++) {
        orgasm_vec_set(vm->reg_vec, dst_bp + (size_t)i, rv[src_base + (size_t)i]);
    }
    if (rest) {
        NplVal rlist = npl_nil();
        npl_gc_root(&rlist);
        for (int64_t i = user_argc - 1; i >= fixed; i--) {
            if ((i & 1023) == 0) npl_safepoint_poll_inline();
            NplVal elem = ((NplVector *)npl_header(vm->reg_vec))->data[src_base + (size_t)i];
            rlist = npl_cons(elem, rlist);
        }
        orgasm_vec_set(vm->reg_vec, dst_bp + (size_t)fixed, rlist);
        npl_gc_unroot(&rlist);
    }
}

static void orgasm_bind_args(OrgasmVmState *vm, size_t bp, NplVal chunk_val,
                             int64_t user_argc, NplVal *args)
{
    NplVector *cv = (NplVector *)npl_header(chunk_val);
    int64_t fixed = npl_fixnum_value(cv->data[3]);
    int rest = !npl_is_false(cv->data[4]);
    for (int64_t i = 0; i < fixed; i++) {
        orgasm_vec_set(vm->reg_vec, bp + (size_t)i, args[i]);
    }
    if (rest) {
        /* Stage rest args into reg_vec above fixed so GC always updates them. */
        size_t stage = bp + (size_t)fixed + 1u;
        orgasm_ensure_regs(vm, stage + (size_t)(user_argc - fixed) + 4u);
        for (int64_t i = fixed; i < user_argc; i++) {
            orgasm_vec_set(vm->reg_vec, stage + (size_t)(i - fixed), args[i]);
        }
        NplVal rlist = npl_nil();
        npl_gc_root(&rlist);
        for (int64_t i = user_argc - 1; i >= fixed; i--) {
            if ((i & 1023) == 0) npl_safepoint_poll_inline();
            NplVal elem = ((NplVector *)npl_header(vm->reg_vec))->data[stage + (size_t)(i - fixed)];
            rlist = npl_cons(elem, rlist);
        }
        orgasm_vec_set(vm->reg_vec, bp + (size_t)fixed, rlist);
        npl_gc_unroot(&rlist);
    }
}

NplVal npl_orgasm_make_closure(NplVal chunk, NplVal env, NplVal unbound)
{
    if (!npl_is_boxed(chunk) || npl_header(chunk)->tag != BOX_VECTOR)
        npl_primitive_error("orgasm-make-closure", "expected chunk vector", chunk);
    NplVector *cv = (NplVector *)npl_header(chunk);
    int64_t fixed = npl_fixnum_value(cv->data[3]);
    int rest = !npl_is_false(cv->data[4]);
    /* CPS closure arity includes the trailing continuation. */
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

static NplVal orgasm_exec(NplVal init_chunk, NplVal init_env, NplVal unbound,
                          int64_t init_argc, NplVal *init_argv)
{
    OrgasmVmState vm;
    memset(&vm, 0, sizeof(vm));
    vm.unbound = unbound;
    vm.reg_vec = npl_false();
    vm.chunk_vec = npl_false();
    vm.env_vec = npl_false();

    npl_gc_root(&init_chunk);
    npl_gc_root(&init_env);
    npl_gc_root(&vm.unbound);
    npl_gc_root(&vm.reg_vec);
    npl_gc_root(&vm.chunk_vec);
    npl_gc_root(&vm.env_vec);

    NplThreadContext *ctx = npl_ctx();
    vm.prev_vm_state = ctx->vm_state;
    vm.prev_vm_dump = ctx->vm_dump_fn;
    ctx->vm_state = &vm;
    ctx->vm_dump_fn = npl_orgasm_dump_state;
    npl_cleanup_push(orgasm_cleanup_vm, &vm);

    vm.reg_vec = orgasm_alloc_vector(ORGASM_INIT_REGS, npl_false());
    vm.chunk_vec = orgasm_alloc_vector(ORGASM_MAX_FRAMES, npl_false());
    vm.env_vec = orgasm_alloc_vector(ORGASM_MAX_FRAMES, npl_false());

    orgasm_check_arity(init_chunk, init_argc);
    size_t init_max = (size_t)npl_fixnum_value(
        ((NplVector *)npl_header(init_chunk))->data[5]);
    orgasm_ensure_regs(&vm, init_max + 8u);
    vm.frames[0].bp = 0;
    vm.frames[0].ip = 0;
    vm.frames[0].ret_reg = 0;
    vm.depth = 1;
    orgasm_vec_set(vm.chunk_vec, 0, init_chunk);
    orgasm_vec_set(vm.env_vec, 0, init_env);
    orgasm_bind_args(&vm, 0, init_chunk, init_argc, init_argv);

    NplVal final_result = npl_false();

    for (;;) {
        size_t fi = vm.depth - 1;
        OrgasmFrame *frame = &vm.frames[fi];
        size_t bp = frame->bp;
        NplVector *chunk_v = (NplVector *)npl_header(
            ((NplVector *)npl_header(vm.chunk_vec))->data[fi]);
        NplBytevector *code_bv = (NplBytevector *)npl_header(chunk_v->data[0]);
        NplVector *consts_v = (NplVector *)npl_header(chunk_v->data[1]);
        NplVal *regs = ((NplVector *)npl_header(vm.reg_vec))->data + bp;

        uint32_t ins = 0;
        memcpy(&ins, code_bv->data + frame->ip * 4u, 4u);
        frame->ip++;

        unsigned op = ins & 0xFFu;
        unsigned a = (ins >> 8) & 0xFFu;
        unsigned b = (ins >> 16) & 0xFFu;
        unsigned c = (ins >> 24) & 0xFFu;
        unsigned bx = (ins >> 16) & 0xFFFFu;
        int16_t sbx = (int16_t)bx;

        switch (op) {
        case OP_RET: {
            NplVal ret = regs[a];
            orgasm_vec_set(vm.chunk_vec, fi, npl_false());
            orgasm_vec_set(vm.env_vec, fi, npl_false());
            vm.depth--;
            if (vm.depth == 0) {
                final_result = ret;
                goto done;
            }
            OrgasmFrame *caller = &vm.frames[vm.depth - 1];
            orgasm_vec_set(vm.reg_vec, caller->bp + frame->ret_reg, ret);
            break;
        }
        case OP_CONST:
            orgasm_vec_set(vm.reg_vec, bp + a, consts_v->data[bx]);
            break;
        case OP_MOV:
            orgasm_vec_set(vm.reg_vec, bp + a, regs[b]);
            break;
        case OP_GET_GLOBAL: {
            NplVal cell = consts_v->data[bx];
            NplVal val = npl_car(cell);
            if (val == vm.unbound) {
                npl_primitive_error("eval", "unbound identifier", npl_cdr(cell));
            }
            orgasm_vec_set(vm.reg_vec, bp + a, val);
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
            NplVal cur_env = ((NplVector *)npl_header(vm.env_vec))->data[fi];
            NplVal target = orgasm_frame_up(cur_env, b);
            NplVal val = ((NplVector *)npl_header(target))->data[c];
            orgasm_vec_set(vm.reg_vec, bp + a, val);
            break;
        }
        case OP_SET_UPVAL: {
            NplVal cur_env = ((NplVector *)npl_header(vm.env_vec))->data[fi];
            NplVal target = orgasm_frame_up(cur_env, b);
            orgasm_vec_set(target, c, regs[a]);
            break;
        }
        case OP_JMP:
            frame->ip = (size_t)((intptr_t)frame->ip + sbx);
            if (sbx < 0) npl_safepoint_poll_inline();
            break;
        case OP_JMP_FALSE:
            if (npl_is_false(regs[a])) {
                frame->ip = (size_t)((intptr_t)frame->ip + sbx);
                if (sbx < 0) npl_safepoint_poll_inline();
            }
            break;
        case OP_NOT:
            orgasm_vec_set(vm.reg_vec, bp + a,
                           npl_is_false(regs[b]) ? npl_true() : npl_false());
            break;
        case OP_EQ:
            orgasm_vec_set(vm.reg_vec, bp + a,
                           (regs[b] == regs[c]) ? npl_true() : npl_false());
            break;
        case OP_EQV: {
            NplVal r = npl_eqv(regs[b], regs[c]);
            orgasm_vec_set(vm.reg_vec, bp + a, r);
            break;
        }
        case OP_ADD: {
            NplVal vb = regs[b], vc = regs[c], res;
            if (npl_is_fixnum(vb) && npl_is_fixnum(vc)) {
                int64_t x = npl_fixnum_value(vb), y = npl_fixnum_value(vc);
                int64_t s = x + y;
                if (s >= NPL_FIXNUM_MIN && s <= NPL_FIXNUM_MAX) {
                    orgasm_vec_set(vm.reg_vec, bp + a, npl_fixnum(s));
                    break;
                }
            }
            res = npl_number_add(vb, vc);
            orgasm_vec_set(vm.reg_vec, bp + a, res);
            break;
        }
        case OP_SUB: {
            NplVal vb = regs[b], vc = regs[c], res;
            if (npl_is_fixnum(vb) && npl_is_fixnum(vc)) {
                int64_t x = npl_fixnum_value(vb), y = npl_fixnum_value(vc);
                int64_t s = x - y;
                if (s >= NPL_FIXNUM_MIN && s <= NPL_FIXNUM_MAX) {
                    orgasm_vec_set(vm.reg_vec, bp + a, npl_fixnum(s));
                    break;
                }
            }
            res = npl_number_sub(vb, vc);
            orgasm_vec_set(vm.reg_vec, bp + a, res);
            break;
        }
        case OP_MUL: {
            NplVal vb = regs[b], vc = regs[c], res;
            if (npl_is_fixnum(vb) && npl_is_fixnum(vc)) {
                int64_t x = npl_fixnum_value(vb), y = npl_fixnum_value(vc);
                if (x >= -1073741824LL && x <= 1073741824LL &&
                    y >= -1073741824LL && y <= 1073741824LL) {
                    orgasm_vec_set(vm.reg_vec, bp + a, npl_fixnum(x * y));
                    break;
                }
            }
            res = npl_number_mul(vb, vc);
            orgasm_vec_set(vm.reg_vec, bp + a, res);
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
            orgasm_vec_set(vm.reg_vec, bp + a, truth ? npl_true() : npl_false());
            break;
        }
        case OP_CONS: {
            NplVal r = npl_cons(regs[b], regs[c]);
            orgasm_vec_set(vm.reg_vec, bp + a, r);
            break;
        }
        case OP_CAR: {
            NplVal r = npl_car(regs[b]);
            orgasm_vec_set(vm.reg_vec, bp + a, r);
            break;
        }
        case OP_CDR: {
            NplVal r = npl_cdr(regs[b]);
            orgasm_vec_set(vm.reg_vec, bp + a, r);
            break;
        }
        case OP_NULLP:
            orgasm_vec_set(vm.reg_vec, bp + a,
                           npl_is_nil(regs[b]) ? npl_true() : npl_false());
            break;
        case OP_PAIRP:
            orgasm_vec_set(vm.reg_vec, bp + a,
                           npl_is_pair(regs[b]) ? npl_true() : npl_false());
            break;
        case OP_VEC_REF: {
            NplVal r = npl_vector_ref(regs[b], regs[c]);
            orgasm_vec_set(vm.reg_vec, bp + a, r);
            break;
        }
        case OP_VEC_SET:
            (void)npl_vector_set(regs[a], regs[b], regs[c]);
            break;
        case OP_VEC_LEN: {
            NplVal r = npl_vector_length(regs[b]);
            orgasm_vec_set(vm.reg_vec, bp + a, r);
            break;
        }
        case OP_CALL: {
            NplVal proc = regs[b];
            if (orgasm_is_vm_closure(proc) && vm.depth < ORGASM_MAX_FRAMES) {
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
                orgasm_ensure_regs(&vm, next_bp + callee_max + 8u);
                orgasm_bind_args_from_regs(&vm, next_bp, callee_chunk, (int64_t)c,
                                           bp + b + 1u);
                vm.frames[vm.depth].bp = next_bp;
                vm.frames[vm.depth].ip = 0;
                vm.frames[vm.depth].ret_reg = (uint8_t)a;
                orgasm_vec_set(vm.chunk_vec, vm.depth, callee_chunk);
                orgasm_vec_set(vm.env_vec, vm.depth, callee_env);
                vm.depth++;
                npl_gc_unroot(&callee_env);
                npl_gc_unroot(&callee_chunk);
            } else {
                NplVal res = npl_apply_sync(proc, (int64_t)c, regs + b + 1u);
                orgasm_vec_set(vm.reg_vec, bp + a, res);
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
                /* Stage args above current frame so dst_bp=bp never clobbers src. */
                size_t stage = bp + b + 1u;
                orgasm_ensure_regs(&vm, bp + callee_max + (size_t)c + 8u);
                orgasm_bind_args_from_regs(&vm, bp, callee_chunk, (int64_t)c, stage);
                frame->ip = 0;
                orgasm_vec_set(vm.chunk_vec, fi, callee_chunk);
                orgasm_vec_set(vm.env_vec, fi, callee_env);
                npl_gc_unroot(&callee_env);
                npl_gc_unroot(&callee_chunk);
            } else {
                NplVal res = npl_apply_sync(proc, (int64_t)c, regs + b + 1u);
                orgasm_vec_set(vm.chunk_vec, fi, npl_false());
                orgasm_vec_set(vm.env_vec, fi, npl_false());
                vm.depth--;
                if (vm.depth == 0) {
                    final_result = res;
                    goto done;
                }
                OrgasmFrame *caller = &vm.frames[vm.depth - 1];
                orgasm_vec_set(vm.reg_vec, caller->bp + frame->ret_reg, res);
            }
            break;
        }
        case OP_CLOSURE: {
            NplVal sub_chunk = consts_v->data[bx];
            NplVal cur_env = ((NplVector *)npl_header(vm.env_vec))->data[fi];
            NplVal cl = npl_orgasm_make_closure(sub_chunk, cur_env, vm.unbound);
            orgasm_vec_set(vm.reg_vec, bp + a, cl);
            break;
        }
        case OP_NEW_ENV: {
            NplVal cur_env = ((NplVector *)npl_header(vm.env_vec))->data[fi];
            npl_gc_root(&cur_env);
            orgasm_vec_set(vm.reg_vec, bp + a, cur_env);
            NplVal env_v = orgasm_alloc_vector((size_t)b + 1u, npl_false());
            orgasm_vec_set(env_v, 0, cur_env);
            NplVal *cur_regs = ((NplVector *)npl_header(vm.reg_vec))->data + bp;
            for (unsigned i = 0; i < b; i++) {
                orgasm_vec_set(env_v, (size_t)i + 1u, cur_regs[c + i]);
            }
            orgasm_vec_set(vm.env_vec, fi, env_v);
            npl_gc_unroot(&cur_env);
            break;
        }
        case OP_SET_ENV:
            orgasm_vec_set(vm.env_vec, fi, regs[a]);
            break;
        default:
            npl_primitive_error("orgasm-vm", "unknown opcode", npl_fixnum((int64_t)op));
        }
    }

done:
    orgasm_cleanup_vm(&vm);
    npl_cleanup_pop();
    npl_gc_unroot(&vm.env_vec);
    npl_gc_unroot(&vm.chunk_vec);
    npl_gc_unroot(&vm.reg_vec);
    npl_gc_unroot(&vm.unbound);
    npl_gc_unroot(&init_env);
    npl_gc_unroot(&init_chunk);
    return final_result;
}

static NplVal orgasm_cps_entry(NplVal closure_env, int64_t argc, NplVal *argv)
{
    NplVector *pack = (NplVector *)npl_header(closure_env);
    NplVal chunk = pack->data[0];
    NplVal env = pack->data[1];
    NplVal unbound = pack->data[2];
    NplVal cont = argv[argc - 1];
    npl_gc_root(&cont);
    NplVal result = orgasm_exec(chunk, env, unbound, argc - 1, argv);
    NplVal res_argv[1];
    res_argv[0] = result;
    npl_tail_request_closure(cont, 1, res_argv);
    npl_gc_unroot(&cont);
    return npl_nil();
}

NplVal npl_orgasm_run_chunk(NplVal chunk, NplVal env, NplVal unbound)
{
    return orgasm_exec(chunk, env, unbound, 0, NULL);
}

NplVal npl_orgasm_closure_p(NplVal val)
{
    return orgasm_is_vm_closure(val) ? npl_true() : npl_false();
}
