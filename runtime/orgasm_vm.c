/*
 * orgasm_vm.c — ORGASM (Organized Assembly) register-based bytecode VM for
 * npli / (scheme internal evaluator).
 *
 * - 32-bit fixed-width register bytecode stored in immutable NplBytevector.
 * - Direct-threaded (computed-goto) dispatch loop with C-local cached frame
 *   pointers; reloads only after GC-capable ops or frame transitions.
 * - Interleaved frame vector (6 slots/frame) keeps vm_pack to 3 allocations.
 * - Zero-copy in-place resume via npl_cont_capture_epoch(): clones vm_pack
 *   only when a first-class continuation was actually captured during a call.
 * - Zero-overhead continuation mark propagation when no marks are active.
 * - Epoch-guarded mutable-env primitive inlining with instant deoptimization.
 * - Zero-overhead crash dump hook registered on CTX->vm_state / vm_dump_fn.
 */

#include "npl.h"
#include "thread.h"
#include <stdint.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum OrgasmOp {
    OP_RET = 0, OP_CONST, OP_MOV, OP_GET_GLOBAL, OP_SET_GLOBAL,
    OP_GET_UPVAL, OP_SET_UPVAL, OP_JMP, OP_JMP_FALSE, OP_NOT,
    OP_EQ, OP_EQV, OP_ADD, OP_SUB, OP_MUL,
    OP_LT, OP_LE, OP_GT, OP_GE, OP_NUM_EQ,
    OP_CONS, OP_CAR, OP_CDR, OP_NULLP, OP_PAIRP,
    OP_VEC_REF, OP_VEC_SET, OP_VEC_LEN, OP_CALL, OP_TAILCALL,
    OP_CLOSURE, OP_NEW_ENV, OP_SET_ENV,
    OP_BV_REF, OP_BV_SET, OP_BV_LEN, OP_STR_REF, OP_STR_LEN, OP_CHAR_INT,
    OP_STR_EQ, OP_TYPEP, OP_SET_CAR, OP_SET_CDR,
    OP_QUOTIENT, OP_REMAINDER, OP_STR_APPEND2, OP_SUBSTRING,
    OP_INT_CHAR, OP_REC_REF, OP_REC_SET,
    OP_WCM_TAIL, OP_WCM_FRAME, OP_CALL_NOMARK, OP_CHAR_EQ, OP_PROFILE,
    OP_COUNT
};

/* Paired with ORGASM-PROFILE-PROBES in the bytecode compiler. */
enum OrgasmProfileProbe {
    PROBE_START, PROBE_REGISTER, PROBE_HIT, PROBE_TEST, PROBE_ARM, PROBE_CHOICE
};

static NplVal orgasm_profile_probe(unsigned probe, const NplVal *args)
{
    switch (probe) {
    case PROBE_START: return npl_profile_start(args[0]);
    case PROBE_REGISTER:
        return npl_profile_register(args[0], args[1], args[2], args[3], args[4], args[5]);
    case PROBE_HIT: return npl_profile_hit(args[0]);
    case PROBE_TEST: return npl_profile_test(args[0], args[1]);
    case PROBE_ARM: return npl_profile_arm(args[0], args[1]);
    case PROBE_CHOICE: return npl_profile_choice(args[0], args[1], args[2], args[3]);
    default: abort(); /* checked by OP_PROFILE */
    }
}

/* vm_pack NplVector layout (8 slots): */
#define VM_REG_VEC      0  /* NplVector of register slots */
#define VM_FRAMES_VEC   1  /* Interleaved NplVector[cap * 6]: chunk,env,bp,ip,ret,mark */
#define VM_DEPTH        2  /* fixnum active frame count */
#define VM_CONT         3  /* top-level CPS continuation */
#define VM_UNBOUND      4  /* EVAL-UNBOUND sentinel */
#define VM_SUSPEND_R    5  /* fixnum dest reg (or 255 = discard) for suspended call */
#define VM_CAP_EPOCH    6  /* fixnum npl_cont_capture_epoch() at suspend time */
#define VM_SUSPEND_MARK 7  /* saved mark token for suspended external call, or #f */
#define VM_PACK_LEN     8

/* Per-frame stride inside VM_FRAMES_VEC: */
#define FR_CHUNK        0
#define FR_ENV          1
#define FR_BP           2
#define FR_IP           3
#define FR_RET          4
#define FR_MARK         5
#define FR_STRIDE       6

#define ORGASM_DISCARD_REG 255u
#define ORGASM_MAX_FRAMES  512u
#define ORGASM_INIT_FRAMES 4u

static uint64_t g_orgasm_prim_epoch = 0;

NplVal npl_orgasm_bump_prim_epoch(void)
{
    __atomic_add_fetch(&g_orgasm_prim_epoch, 1u, __ATOMIC_RELEASE);
    return npl_false();
}

static inline NplVal orgasm_resolve_chunk(NplVal chunk_val)
{
    NplVector *cv = (NplVector *)npl_header(chunk_val);
    if (cv->length < 9u || npl_is_false(cv->data[6])) return chunk_val;
    int64_t cur = (int64_t)__atomic_load_n(&g_orgasm_prim_epoch, __ATOMIC_ACQUIRE);
    if (npl_fixnum_value(cv->data[7]) == cur) return chunk_val;
    NplVector *gv = (NplVector *)npl_header(cv->data[6]);
    for (uint32_t i = 0; i + 1u < gv->length; i += 2u) {
        if (npl_car(gv->data[i]) != gv->data[i + 1u]) return cv->data[8];
    }
    cv->data[7] = npl_fixnum(cur);
    return chunk_val;
}

static const char *orgasm_op_name(unsigned op)
{
    static const char *const names[OP_COUNT] = {
        "RET", "CONST", "MOV", "GET_GLOBAL", "SET_GLOBAL",
        "GET_UPVAL", "SET_UPVAL", "JMP", "JMP_FALSE", "NOT",
        "EQ", "EQV", "ADD", "SUB", "MUL",
        "LT", "LE", "GT", "GE", "NUM_EQ",
        "CONS", "CAR", "CDR", "NULLP", "PAIRP",
        "VEC_REF", "VEC_SET", "VEC_LEN", "CALL", "TAILCALL",
        "CLOSURE", "NEW_ENV", "SET_ENV",
        "BV_REF", "BV_SET", "BV_LEN", "STR_REF", "STR_LEN", "CHAR_INT",
        "STR_EQ", "TYPEP", "SET_CAR", "SET_CDR",
        "QUOTIENT", "REMAINDER", "STR_APPEND2", "SUBSTRING",
        "INT_CHAR", "REC_REF", "REC_SET", "WCM_TAIL", "WCM_FRAME", "CALL_NOMARK", "CHAR_EQ", "PROFILE"
    };
    return op < OP_COUNT ? names[op] : "UNKNOWN";
}

typedef struct OrgasmDumpGuard {
    NplVal *vm_pack_slot;
    void *prev_vm_state;
    void (*prev_vm_dump)(void *);
} OrgasmDumpGuard;

static void orgasm_dump_val_brief(FILE *out, NplVal v)
{
    if (npl_is_fixnum(v)) fprintf(out, "%lld", (long long)npl_fixnum_value(v));
    else if (npl_is_nil(v)) fprintf(out, "()");
    else if (npl_is_true(v)) fprintf(out, "#t");
    else if (npl_is_false(v)) fprintf(out, "#f");
    else if (npl_is_char(v)) fprintf(out, "#\\U+%X", (unsigned)npl_char_value(v));
    else if (npl_is_pair(v)) fprintf(out, "<pair %p>", (void *)npl_pair_ptr(v));
    else if (npl_is_boxed(v))
        fprintf(out, "<box tag=%u %p>", (unsigned)npl_header(v)->tag, (void *)npl_header(v));
    else fprintf(out, "<val 0x%llx>", (unsigned long long)v);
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
    NplVector *fvec = (NplVector *)npl_header(vp->data[VM_FRAMES_VEC]);
    NplVector *regs = (NplVector *)npl_header(vp->data[VM_REG_VEC]);
    size_t show = (size_t)depth < 16u ? (size_t)depth : 16u;
    for (size_t i = 0; i < show; i++) {
        size_t base = ((size_t)depth - 1u - i) * FR_STRIDE;
        NplVal chunk_val = fvec->data[base + FR_CHUNK];
        size_t bp = (size_t)npl_fixnum_value(fvec->data[base + FR_BP]);
        size_t ip = (size_t)npl_fixnum_value(fvec->data[base + FR_IP]);
        const char *cname = "<anonymous>";
        if (npl_is_boxed(chunk_val) && npl_header(chunk_val)->tag == BOX_VECTOR) {
            NplVector *cv = (NplVector *)npl_header(chunk_val);
            if (cv->length >= 3u && npl_is_boxed(cv->data[2]) &&
                npl_header(cv->data[2])->tag == BOX_STRING) {
                cname = (const char *)((NplString *)npl_header(cv->data[2]))->data;
            }
        }
        fprintf(out, "    #%zu %s (ip=%zu bp=%zu)\n", i, cname, ip, bp);
        if (i == 0 && npl_is_boxed(chunk_val) && npl_header(chunk_val)->tag == BOX_VECTOR) {
            NplVector *cv = (NplVector *)npl_header(chunk_val);
            if (cv->length >= 1u && npl_is_boxed(cv->data[0]) &&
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

static inline void orgasm_vec_set(NplVal vec_val, size_t idx, NplVal val)
{
    NplVector *v = (NplVector *)npl_header(vec_val);
    v->data[idx] = val;
    npl_gc_write_barrier(&v->header, val);
}

static void orgasm_copy_vec_slots(NplVal dst_vec, NplVal src_vec, size_t count)
{
    NplVector *dv = (NplVector *)npl_header(dst_vec);
    NplVector *sv = (NplVector *)npl_header(src_vec);
    for (size_t i = 0; i < count; i++) {
        NplVal v = sv->data[i];
        dv->data[i] = v;
        npl_gc_write_barrier(&dv->header, v);
    }
}

static void orgasm_ensure_regs(NplVal vm_pack, size_t need)
{
    NplVector *rv = (NplVector *)npl_header(((NplVector *)npl_header(vm_pack))->data[VM_REG_VEC]);
    if ((size_t)rv->length >= need) return;
    size_t cap = (size_t)rv->length;
    while (cap < need) cap *= 2u;
    npl_gc_root(&vm_pack);
    NplVal grown = orgasm_alloc_vector(cap, npl_false());
    NplVal old_v = ((NplVector *)npl_header(vm_pack))->data[VM_REG_VEC];
    orgasm_copy_vec_slots(grown, old_v, (size_t)((NplVector *)npl_header(old_v))->length);
    orgasm_vec_set(vm_pack, VM_REG_VEC, grown);
    npl_gc_unroot(&vm_pack);
}

static int orgasm_ensure_frames_status(NplVal vm_pack, size_t need_frames,
                                       NplVal *err_out)
{
    NplVector *fv = (NplVector *)npl_header(((NplVector *)npl_header(vm_pack))->data[VM_FRAMES_VEC]);
    size_t cap = (size_t)fv->length / FR_STRIDE;
    if (cap >= need_frames) return 0;
    size_t new_cap = cap * 2u;
    while (new_cap < need_frames) new_cap *= 2u;
    if (need_frames > ORGASM_MAX_FRAMES) {
        *err_out = npl_make_error_object_internal("error", "orgasm",
            "VM call stack overflow", npl_fixnum((int64_t)need_frames));
        return 1;
    }
    if (new_cap > ORGASM_MAX_FRAMES) new_cap = ORGASM_MAX_FRAMES;
    npl_gc_root(&vm_pack);
    NplVal grown = orgasm_alloc_vector(new_cap * FR_STRIDE, npl_false());
    NplVal old_v = ((NplVector *)npl_header(vm_pack))->data[VM_FRAMES_VEC];
    orgasm_copy_vec_slots(grown, old_v, (size_t)((NplVector *)npl_header(old_v))->length);
    orgasm_vec_set(vm_pack, VM_FRAMES_VEC, grown);
    npl_gc_unroot(&vm_pack);
    return 0;
}

static inline NplVal orgasm_frame_up(NplVal env, unsigned depth)
{
    while (depth > 0) {
        env = ((NplVector *)npl_header(env))->data[0];
        depth--;
    }
    return env;
}

static inline int orgasm_is_segment(NplVal v)
{
    return npl_is_boxed(v) && npl_header(v)->tag == BOX_CONTINUATION_SEGMENT;
}

static inline int orgasm_has_active_marks(NplThreadContext *ctx)
{
    if (__builtin_expect(!npl_is_nil(ctx->marks), 0)) return 1;
    NplVal seg = ctx->current_segment;
    if (orgasm_is_segment(seg)) {
        NplContinuationSegment *s = (NplContinuationSegment *)npl_header(seg);
        if (s->mark_count != 0 || !npl_is_nil(s->marks))
            return 1;
    }
    return 0;
}

static inline void orgasm_restore_mark(NplThreadContext *ctx, NplVal saved_mark)
{
    (void)ctx;
    if (!npl_is_false(saved_mark)) {
        npl_mark_scope_end(saved_mark);
    }
}

static NplVal orgasm_cps_entry(NplVal closure_env, int64_t argc, NplVal *argv);
static NplVal orgasm_resume_entry(NplVal snap_pack, int64_t argc, NplVal *argv);

static NplVal orgasm_mark_restore_entry(NplVal state, int64_t argc, NplVal *argv)
{
    orgasm_restore_mark(npl_ctx(), npl_car(state));
    npl_tail_request_closure(npl_cdr(state), argc, argv);
    return npl_nil();
}

static inline int orgasm_is_vm_closure(NplVal proc)
{
    if (!npl_is_boxed(proc) || npl_header(proc)->tag != BOX_CLOSURE) return 0;
    return ((NplClosure *)npl_header(proc))->function == orgasm_cps_entry;
}

static int orgasm_check_arity_status(NplVal chunk_val, int64_t user_argc,
                                     NplVal *err_out)
{
    NplVector *cv = (NplVector *)npl_header(chunk_val);
    int64_t fixed = npl_fixnum_value(cv->data[3]);
    int rest = !npl_is_false(cv->data[4]);
    if (rest ? (user_argc >= fixed) : (user_argc == fixed)) return 0;
    const char *name = "procedure";
    if (npl_is_boxed(cv->data[2]) && npl_header(cv->data[2])->tag == BOX_STRING)
        name = (const char *)((NplString *)npl_header(cv->data[2]))->data;
    char msg[128];
    snprintf(msg, sizeof(msg),
             rest ? "wrong number of arguments (expected at least %lld, got %lld)"
                  : "wrong number of arguments (expected %lld, got %lld)",
             (long long)fixed, (long long)user_argc);
    *err_out = npl_make_error_object_internal("error", name, msg,
                                              npl_fixnum(user_argc));
    return 1;
}

static void orgasm_bind_args_from_regs(NplVal vm_pack, size_t dst_bp,
                                       NplVal chunk_val, int64_t user_argc,
                                       size_t src_base)
{
    NplVector *cv = (NplVector *)npl_header(chunk_val);
    int64_t fixed = npl_fixnum_value(cv->data[3]);
    int rest = !npl_is_false(cv->data[4]);
    NplVector *rv = (NplVector *)npl_header(((NplVector *)npl_header(vm_pack))->data[VM_REG_VEC]);
    for (int64_t i = 0; i < fixed; i++) {
        NplVal val = rv->data[src_base + (size_t)i];
        rv->data[dst_bp + (size_t)i] = val;
        npl_gc_write_barrier(&rv->header, val);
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
        orgasm_vec_set(((NplVector *)npl_header(vm_pack))->data[VM_REG_VEC],
                       dst_bp + (size_t)fixed, rlist);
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
    NplVector *rv = (NplVector *)npl_header(((NplVector *)npl_header(vm_pack))->data[VM_REG_VEC]);
    for (int64_t i = 0; i < fixed; i++) {
        rv->data[(size_t)i] = args[i];
        npl_gc_write_barrier(&rv->header, args[i]);
    }
    if (rest) {
        size_t stage = (size_t)fixed + 1u;
        npl_gc_root(&vm_pack);
        orgasm_ensure_regs(vm_pack, stage + (size_t)(user_argc - fixed) + 4u);
        NplVal cur_rv = ((NplVector *)npl_header(vm_pack))->data[VM_REG_VEC];
        for (int64_t i = fixed; i < user_argc; i++)
            orgasm_vec_set(cur_rv, stage + (size_t)(i - fixed), args[i]);
        NplVal rlist = npl_nil();
        npl_gc_root(&rlist);
        for (int64_t i = user_argc - 1; i >= fixed; i--) {
            if ((i & 1023) == 0) npl_safepoint_poll_inline();
            cur_rv = ((NplVector *)npl_header(vm_pack))->data[VM_REG_VEC];
            NplVal elem = ((NplVector *)npl_header(cur_rv))->data[stage + (size_t)(i - fixed)];
            rlist = npl_cons(elem, rlist);
        }
        orgasm_vec_set(((NplVector *)npl_header(vm_pack))->data[VM_REG_VEC],
                       (size_t)fixed, rlist);
        npl_gc_unroot(&rlist);
        npl_gc_unroot(&vm_pack);
    }
}

int npl_orgasm_make_closure_status(NplVal chunk, NplVal env, NplVal unbound,
                                   NplVal *out)
{
    if (!npl_is_boxed(chunk) || npl_header(chunk)->tag != BOX_VECTOR) {
        *out = npl_make_error_object_internal("error", "orgasm-make-closure",
                                              "expected chunk vector", chunk);
        return 1;
    }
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
    cv = (NplVector *)npl_header(chunk);
    if (cv->length >= 3u && npl_is_boxed(cv->data[2])) {
        uint8_t ntag = npl_header(cv->data[2])->tag;
        if (ntag == BOX_SYMBOL) {
            npl_closure_set_name(cl, cv->data[2]);
        } else if (ntag == BOX_STRING) {
            npl_gc_root(&cl);
            NplString *ns = (NplString *)npl_header(cv->data[2]);
            NplVal sym = npl_symbol((const char *)ns->data, ns->length);
            npl_closure_set_name(cl, sym);
            npl_gc_unroot(&cl);
        }
    }
    npl_gc_unroot(&unbound);
    npl_gc_unroot(&env);
    npl_gc_unroot(&chunk);
    *out = cl;
    return 0;
}

NplVal npl_orgasm_make_closure(NplVal chunk, NplVal env, NplVal unbound)
{
    NplVal out = npl_false();
    if (npl_orgasm_make_closure_status(chunk, env, unbound, &out) != 0)
        npl_raise_record(out);
    return out;
}

static NplVal orgasm_make_vm_pack(NplVal init_chunk, NplVal init_env,
                                  NplVal cont, NplVal unbound, NplVal init_mark)
{
    npl_gc_root(&init_chunk);
    npl_gc_root(&init_env);
    npl_gc_root(&cont);
    npl_gc_root(&unbound);
    npl_gc_root(&init_mark);
    NplVal vm_pack = orgasm_alloc_vector(VM_PACK_LEN, npl_false());
    npl_gc_root(&vm_pack);
    size_t init_max = (size_t)npl_fixnum_value(((NplVector *)npl_header(init_chunk))->data[5]);
    size_t rcap = init_max + 4u;
    if (rcap < 8u) rcap = 8u;
    NplVal reg_v = orgasm_alloc_vector(rcap, npl_false());
    orgasm_vec_set(vm_pack, VM_REG_VEC, reg_v);
    NplVal fvec = orgasm_alloc_vector(ORGASM_INIT_FRAMES * FR_STRIDE, npl_false());
    orgasm_vec_set(vm_pack, VM_FRAMES_VEC, fvec);
    NplVector *vp = (NplVector *)npl_header(vm_pack);
    vp->data[VM_DEPTH] = npl_fixnum(1);
    orgasm_vec_set(vm_pack, VM_CONT, cont);
    orgasm_vec_set(vm_pack, VM_UNBOUND, unbound);
    vp->data[VM_SUSPEND_R] = npl_fixnum(0);
    vp->data[VM_CAP_EPOCH] = npl_fixnum(0);
    vp->data[VM_SUSPEND_MARK] = npl_false();
    NplVal fv = vp->data[VM_FRAMES_VEC];
    orgasm_vec_set(fv, FR_CHUNK, init_chunk);
    orgasm_vec_set(fv, FR_ENV, init_env);
    ((NplVector *)npl_header(fv))->data[FR_BP] = npl_fixnum(0);
    ((NplVector *)npl_header(fv))->data[FR_IP] = npl_fixnum(0);
    ((NplVector *)npl_header(fv))->data[FR_RET] = npl_fixnum(0);
    orgasm_vec_set(fv, FR_MARK, init_mark);
    npl_gc_unroot(&vm_pack);
    npl_gc_unroot(&init_mark);
    npl_gc_unroot(&unbound);
    npl_gc_unroot(&cont);
    npl_gc_unroot(&init_env);
    npl_gc_unroot(&init_chunk);
    return vm_pack;
}

static int orgasm_tail_to_external_status(NplVal proc, NplVal cont,
                                          NplVal *arg_src, unsigned argc,
                                          NplVal *err_out)
{
    NplVal tmp[65];
    NplVal *argv = (argc < 64u) ? tmp : (NplVal *)malloc(((size_t)argc + 1u) * sizeof(NplVal));
    if (!argv) {
        *err_out = npl_make_error_object_internal("error", "orgasm-vm",
                                                  "out of memory", npl_false());
        return 1;
    }
    for (unsigned i = 0; i < argc; i++) argv[i] = arg_src[i];
    argv[argc] = cont;
    if (argv != tmp) npl_cleanup_push(free, argv);
    npl_tail_request_closure(proc, (int64_t)argc + 1, argv);
    if (argv != tmp) {
        npl_cleanup_pop();
        free(argv);
    }
    return 0;
}

static NplVal orgasm_make_unbound_error(NplVal cell)
{
    NplVal name = npl_pair_ptr(cell)->cdr;
    char buf[256];
    int len;
    if (npl_is_boxed(name) && npl_header(name)->tag == BOX_STRING) {
        len = snprintf(buf, sizeof(buf), "unbound identifier: %s",
                       (const char *)((NplString *)npl_header(name))->data);
    } else {
        len = snprintf(buf, sizeof(buf), "unbound identifier");
    }
    if (len < 0) len = 0;
    if ((size_t)len >= sizeof(buf)) len = (int)sizeof(buf) - 1;
    NplVal msg = npl_string(buf, (uint32_t)len);
    npl_gc_root(&msg);
    NplVal fields[4] = {
        npl_symbol("npl-error-object", 16),
        npl_symbol("error", 5),
        msg,
        npl_nil()
    };
    NplVal obj = npl_make_record(4, fields);
    npl_gc_unroot(&msg);
    return obj;
}

static inline int orgasm_check_num2_status(const char *who, NplVal vb, NplVal vc,
                                           NplVal *err_out)
{
    if (npl_is_false(npl_number_p(vb))) {
        *err_out = npl_make_error_object_internal("error", who, "expected a number", vb);
        return 1;
    }
    if (npl_is_false(npl_number_p(vc))) {
        *err_out = npl_make_error_object_internal("error", who, "expected a number", vc);
        return 1;
    }
    return 0;
}

static int orgasm_is_int_val(NplVal v)
{
    if (!npl_is_false(npl_integer_p(v))) return 1;
    if (npl_is_inexact(v)) {
        double d = npl_real_double(v);
        return isfinite(d) && trunc(d) == d;
    }
    return 0;
}

static int orgasm_int_div_status(const char *who, int is_rem, NplVal vb,
                                 NplVal vc, NplVal *out)
{
    if (!orgasm_is_int_val(vb)) {
        *out = npl_make_error_object_internal("error", who, "expected an integer", vb);
        return 1;
    }
    if (!orgasm_is_int_val(vc)) {
        *out = npl_make_error_object_internal("error", who, "expected an integer", vc);
        return 1;
    }
    int inexact = npl_is_inexact(vb) || npl_is_inexact(vc);
    npl_gc_root(&vb);
    npl_gc_root(&vc);
    NplVal eb = npl_is_inexact(vb) ? npl_real_exact(vb) : vb;
    npl_gc_root(&eb);
    NplVal ec = npl_is_inexact(vc) ? npl_real_exact(vc) : vc;
    npl_gc_root(&ec);
    NplVal cmp_val = npl_false();
    if (npl_number_compare_status(ec, npl_fixnum(0), &cmp_val) != 0) {
        npl_gc_unroot(&ec);
        npl_gc_unroot(&eb);
        npl_gc_unroot(&vc);
        npl_gc_unroot(&vb);
        *out = cmp_val;
        return 1;
    }
    if (npl_fixnum_value(cmp_val) == 0) {
        NplVal err_irr = vb;
        npl_gc_unroot(&ec);
        npl_gc_unroot(&eb);
        npl_gc_unroot(&vc);
        npl_gc_unroot(&vb);
        *out = npl_make_error_object_internal("error", who, "division by zero", err_irr);
        return 1;
    }
    NplVal r = npl_false();
    int st = is_rem ? npl_number_remainder_status(eb, ec, &r)
                    : npl_number_quotient_status(eb, ec, &r);
    if (st != 0) {
        npl_gc_unroot(&ec);
        npl_gc_unroot(&eb);
        npl_gc_unroot(&vc);
        npl_gc_unroot(&vb);
        *out = r;
        return 1;
    }
    if (inexact) {
        npl_gc_root(&r);
        NplVal ir = npl_false();
        st = npl_exact_to_inexact_status(r, &ir);
        npl_gc_unroot(&r);
        if (st != 0) {
            npl_gc_unroot(&ec);
            npl_gc_unroot(&eb);
            npl_gc_unroot(&vc);
            npl_gc_unroot(&vb);
            *out = ir;
            return 1;
        }
        r = ir;
    }
    npl_gc_unroot(&ec);
    npl_gc_unroot(&eb);
    npl_gc_unroot(&vc);
    npl_gc_unroot(&vb);
    *out = r;
    return 0;
}

static int orgasm_num_eq_status(NplVal vb, NplVal vc, int *eq_out,
                                NplVal *err_out)
{
    if (npl_is_complex(vb) || npl_is_complex(vc)) {
        npl_gc_root(&vb);
        npl_gc_root(&vc);
        NplVal r1 = npl_is_complex(vb) ? npl_complex_real(vb) : vb;
        NplVal i1 = npl_is_complex(vb) ? npl_complex_imag(vb) : npl_fixnum(0);
        NplVal r2 = npl_is_complex(vc) ? npl_complex_real(vc) : vc;
        NplVal i2 = npl_is_complex(vc) ? npl_complex_imag(vc) : npl_fixnum(0);
        NplVal c1 = npl_false(), c2 = npl_false();
        if (npl_number_compare_status(r1, r2, &c1) != 0) {
            npl_gc_unroot(&vc);
            npl_gc_unroot(&vb);
            *err_out = c1;
            return 1;
        }
        if (npl_fixnum_value(c1) != 0) {
            npl_gc_unroot(&vc);
            npl_gc_unroot(&vb);
            *eq_out = 0;
            return 0;
        }
        if (npl_number_compare_status(i1, i2, &c2) != 0) {
            npl_gc_unroot(&vc);
            npl_gc_unroot(&vb);
            *err_out = c2;
            return 1;
        }
        npl_gc_unroot(&vc);
        npl_gc_unroot(&vb);
        *eq_out = (npl_fixnum_value(c2) == 0);
        return 0;
    }
    NplVal c = npl_false();
    if (npl_number_compare_status(vb, vc, &c) != 0) {
        *err_out = c;
        return 1;
    }
    *eq_out = (npl_fixnum_value(c) == 0);
    return 0;
}

static int orgasm_typep(NplVal v, unsigned kind)
{
    switch (kind) {
    case 0: return npl_is_boxed(v) && npl_header(v)->tag == BOX_STRING;
    case 1: return npl_is_boxed(v) && npl_header(v)->tag == BOX_SYMBOL;
    case 2: return npl_is_boxed(v) && npl_header(v)->tag == BOX_VECTOR;
    case 3: return npl_is_boxed(v) && npl_header(v)->tag == BOX_BYTEVECTOR;
    case 4: return npl_is_char(v);
    case 5: return npl_is_true(v) || npl_is_false(v);
    case 6: return !npl_is_false(npl_number_p(v));
    case 7: return !npl_is_false(npl_procedure_p(v));
    case 8: return npl_is_fixnum(v) ? (npl_fixnum_value(v) == 0)
                                    : !npl_is_false(npl_number_zero_p(v));
    case 9: return npl_is_fixnum(v);
    default: return 0;
    }
}

#define RELOAD_FRAME() do { \
    vp = (NplVector *)npl_header(vm_pack); \
    depth = (size_t)npl_fixnum_value(vp->data[VM_DEPTH]); \
    fi = depth - 1u; \
    fvec = (NplVector *)npl_header(vp->data[VM_FRAMES_VEC]); \
    fbase = fi * FR_STRIDE; \
    bp = (size_t)npl_fixnum_value(fvec->data[fbase + FR_BP]); \
    ip = (size_t)npl_fixnum_value(fvec->data[fbase + FR_IP]); \
    chunk_v = (NplVector *)npl_header(fvec->data[fbase + FR_CHUNK]); \
    code_bytes = ((NplBytevector *)npl_header(chunk_v->data[0]))->data; \
    consts = ((NplVector *)npl_header(chunk_v->data[1]))->data; \
    rvec = (NplVector *)npl_header(vp->data[VM_REG_VEC]); \
    regs = rvec->data + bp; \
    unbound = vp->data[VM_UNBOUND]; \
} while (0)

#define SYNC_IP() do { fvec->data[fbase + FR_IP] = npl_fixnum((int64_t)ip); } while (0)

#define SET_REG(r, val) do { \
    NplVal _v = (val); \
    regs[(r)] = _v; \
    npl_gc_write_barrier(&rvec->header, _v); \
} while (0)

#define CHECK_SAFEPOINT() do { \
    if (__builtin_expect( \
            __atomic_load_n(&ctx->cancellation_requested, __ATOMIC_RELAXED) != 0 || \
            __atomic_load_n(NPL_GC_STOP_PTR(), __ATOMIC_RELAXED) != 0, 0)) { \
        SYNC_IP(); \
        npl_safepoint_poll(); \
        RELOAD_FRAME(); \
    } \
} while (0)

#if defined(__GNUC__) || defined(__clang__)
#define ORGASM_THREADED 1
#define FETCH_AND_DISPATCH() do { \
    memcpy(&ins, code_bytes + ip * 4u, 4u); \
    ip++; \
    op = ins & 0xFFu; \
    a = (ins >> 8) & 0xFFu; \
    b = (ins >> 16) & 0xFFu; \
    c = (ins >> 24) & 0xFFu; \
    bx = (ins >> 16) & 0xFFFFu; \
    goto *dispatch[op]; \
} while (0)
#define CASE_OP(name) L_##name
#define NEXT_OP() FETCH_AND_DISPATCH()
#else
#define ORGASM_THREADED 0
#define CASE_OP(name) case name
#define NEXT_OP() break
#endif

#if defined(__GNUC__) || defined(__clang__)
#pragma GCC diagnostic push
#pragma GCC diagnostic ignored "-Wpedantic"
#endif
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

    NplVector *vp, *fvec, *rvec, *chunk_v;
    const uint8_t *code_bytes;
    NplVal *regs, *consts;
    NplVal unbound;
    size_t depth, fi, fbase, bp, ip;
    uint32_t ins = 0;
    unsigned op = 0, a = 0, b = 0, c = 0, bx = 0;
    int call_has_marks = 0;
    NplVal vm_err = npl_false();

#define VM_RAISE_ERR(err_v) do { \
    vm_err = (err_v); \
    goto L_vm_raise; \
} while (0)
#define VM_RAISE_PRIM(who_s, msg_s, irr_v) do { \
    SYNC_IP(); \
    vm_err = npl_make_error_object_internal("error", (who_s), (msg_s), (irr_v)); \
    goto L_vm_raise; \
} while (0)

    RELOAD_FRAME();

#if ORGASM_THREADED
    static const void *const dispatch[OP_COUNT] = {
        &&L_OP_RET, &&L_OP_CONST, &&L_OP_MOV, &&L_OP_GET_GLOBAL, &&L_OP_SET_GLOBAL,
        &&L_OP_GET_UPVAL, &&L_OP_SET_UPVAL, &&L_OP_JMP, &&L_OP_JMP_FALSE, &&L_OP_NOT,
        &&L_OP_EQ, &&L_OP_EQV, &&L_OP_ADD, &&L_OP_SUB, &&L_OP_MUL,
        &&L_OP_LT, &&L_OP_LE, &&L_OP_GT, &&L_OP_GE, &&L_OP_NUM_EQ,
        &&L_OP_CONS, &&L_OP_CAR, &&L_OP_CDR, &&L_OP_NULLP, &&L_OP_PAIRP,
        &&L_OP_VEC_REF, &&L_OP_VEC_SET, &&L_OP_VEC_LEN, &&L_OP_CALL, &&L_OP_TAILCALL,
        &&L_OP_CLOSURE, &&L_OP_NEW_ENV, &&L_OP_SET_ENV,
        &&L_OP_BV_REF, &&L_OP_BV_SET, &&L_OP_BV_LEN, &&L_OP_STR_REF, &&L_OP_STR_LEN,
        &&L_OP_CHAR_INT, &&L_OP_STR_EQ, &&L_OP_TYPEP, &&L_OP_SET_CAR, &&L_OP_SET_CDR,
        &&L_OP_QUOTIENT, &&L_OP_REMAINDER, &&L_OP_STR_APPEND2, &&L_OP_SUBSTRING,
        &&L_OP_INT_CHAR, &&L_OP_REC_REF, &&L_OP_REC_SET,
        &&L_OP_WCM_TAIL, &&L_OP_WCM_FRAME, &&L_OP_CALL_NOMARK, &&L_OP_CHAR_EQ,
        &&L_OP_PROFILE
    };
    FETCH_AND_DISPATCH();
#else
    for (;;) {
        memcpy(&ins, code_bytes + ip * 4u, 4u);
        ip++;
        op = ins & 0xFFu;
        a = (ins >> 8) & 0xFFu;
        b = (ins >> 16) & 0xFFu;
        c = (ins >> 24) & 0xFFu;
        bx = (ins >> 16) & 0xFFFFu;
        switch (op) {
#endif
        CASE_OP(OP_RET): {
            NplVal ret = regs[a];
            NplVal saved_mark = fvec->data[fbase + FR_MARK];
            fvec->data[fbase + FR_CHUNK] = npl_false();
            fvec->data[fbase + FR_ENV] = npl_false();
            fvec->data[fbase + FR_MARK] = npl_false();
            if (__builtin_expect(!npl_is_false(saved_mark), 0)) {
                orgasm_restore_mark(ctx, saved_mark);
            }
            depth--;
            vp->data[VM_DEPTH] = npl_fixnum((int64_t)depth);
            if (depth == 0) {
                NplVal cont = vp->data[VM_CONT];
                NplVal rargv[1] = { ret };
                orgasm_cleanup_guard(&guard);
                npl_cleanup_pop();
                npl_gc_unroot(&vm_pack);
                npl_tail_request_closure(cont, 1, rargv);
                return npl_nil();
            }
            size_t ret_reg = (size_t)npl_fixnum_value(fvec->data[fbase + FR_RET]);
            fi = depth - 1u;
            fbase = fi * FR_STRIDE;
            bp = (size_t)npl_fixnum_value(fvec->data[fbase + FR_BP]);
            ip = (size_t)npl_fixnum_value(fvec->data[fbase + FR_IP]);
            chunk_v = (NplVector *)npl_header(fvec->data[fbase + FR_CHUNK]);
            code_bytes = ((NplBytevector *)npl_header(chunk_v->data[0]))->data;
            consts = ((NplVector *)npl_header(chunk_v->data[1]))->data;
            regs = rvec->data + bp;
            if (ret_reg != ORGASM_DISCARD_REG) SET_REG(ret_reg, ret);
            NEXT_OP();
        }
        CASE_OP(OP_CONST):
            SET_REG(a, consts[bx]);
            NEXT_OP();
        CASE_OP(OP_MOV):
            SET_REG(a, regs[b]);
            NEXT_OP();
        CASE_OP(OP_GET_GLOBAL): {
            NplVal cell = consts[bx];
            NplVal val = npl_pair_ptr(cell)->car;
            if (val == unbound) {
                SYNC_IP();
                VM_RAISE_ERR(orgasm_make_unbound_error(cell));
            }
            SET_REG(a, val);
            NEXT_OP();
        }
        CASE_OP(OP_SET_GLOBAL): {
            NplVal cell = consts[bx];
            NplPair *p = npl_pair_ptr(cell);
            if (p->car == unbound) {
                SYNC_IP();
                VM_RAISE_ERR(orgasm_make_unbound_error(cell));
            }
            p->car = regs[a];
            npl_gc_pair_write_barrier(p, regs[a]);
            __atomic_add_fetch(&g_orgasm_prim_epoch, 1u, __ATOMIC_RELEASE);
            NEXT_OP();
        }
        CASE_OP(OP_GET_UPVAL): {
            NplVal target = orgasm_frame_up(fvec->data[fbase + FR_ENV], b);
            SET_REG(a, ((NplVector *)npl_header(target))->data[c]);
            NEXT_OP();
        }
        CASE_OP(OP_SET_UPVAL): {
            NplVal target = orgasm_frame_up(fvec->data[fbase + FR_ENV], b);
            orgasm_vec_set(target, c, regs[a]);
            NEXT_OP();
        }
        CASE_OP(OP_JMP): {
            int16_t sbx = (int16_t)bx;
            ip = (size_t)((intptr_t)ip + sbx);
            if (sbx < 0) CHECK_SAFEPOINT();
            NEXT_OP();
        }
        CASE_OP(OP_JMP_FALSE): {
            if (npl_is_false(regs[a])) {
                int16_t sbx = (int16_t)bx;
                ip = (size_t)((intptr_t)ip + sbx);
                if (sbx < 0) CHECK_SAFEPOINT();
            }
            NEXT_OP();
        }
        CASE_OP(OP_NOT):
            regs[a] = npl_is_false(regs[b]) ? npl_true() : npl_false();
            NEXT_OP();
        CASE_OP(OP_EQ):
            regs[a] = (regs[b] == regs[c]) ? npl_true() : npl_false();
            NEXT_OP();
        CASE_OP(OP_CHAR_EQ): {
            NplVal x = regs[b], y = regs[c];
            if (!npl_is_char(x) || !npl_is_char(y)) {
                VM_RAISE_PRIM("char=?", "expected character",
                              !npl_is_char(x) ? x : y);
            }
            regs[a] = (x == y) ? npl_true() : npl_false();
            NEXT_OP();
        }
        CASE_OP(OP_EQV): {
            SYNC_IP();
            NplVal r = npl_eqv(regs[b], regs[c]);
            RELOAD_FRAME();
            SET_REG(a, r);
            NEXT_OP();
        }
        CASE_OP(OP_ADD): {
            NplVal vb = regs[b], vc = regs[c];
            if (npl_is_fixnum(vb) && npl_is_fixnum(vc)) {
                int64_t s = npl_fixnum_value(vb) + npl_fixnum_value(vc);
                if (s >= NPL_FIXNUM_MIN && s <= NPL_FIXNUM_MAX) {
                    regs[a] = npl_fixnum(s);
                    NEXT_OP();
                }
            }
            SYNC_IP();
            if (orgasm_check_num2_status("+", vb, vc, &vm_err) != 0) goto L_vm_raise;
            NplVal res = npl_false();
            if (npl_number_add_status(vb, vc, &res) != 0) VM_RAISE_ERR(res);
            RELOAD_FRAME();
            SET_REG(a, res);
            NEXT_OP();
        }
        CASE_OP(OP_SUB): {
            NplVal vb = regs[b], vc = regs[c];
            if (npl_is_fixnum(vb) && npl_is_fixnum(vc)) {
                int64_t s = npl_fixnum_value(vb) - npl_fixnum_value(vc);
                if (s >= NPL_FIXNUM_MIN && s <= NPL_FIXNUM_MAX) {
                    regs[a] = npl_fixnum(s);
                    NEXT_OP();
                }
            }
            SYNC_IP();
            if (orgasm_check_num2_status("-", vb, vc, &vm_err) != 0) goto L_vm_raise;
            NplVal res = npl_false();
            if (npl_number_sub_status(vb, vc, &res) != 0) VM_RAISE_ERR(res);
            RELOAD_FRAME();
            SET_REG(a, res);
            NEXT_OP();
        }
        CASE_OP(OP_MUL): {
            NplVal vb = regs[b], vc = regs[c];
            if (npl_is_fixnum(vb) && npl_is_fixnum(vc)) {
                int64_t x = npl_fixnum_value(vb), y = npl_fixnum_value(vc);
                if (x >= -1073741824LL && x <= 1073741824LL &&
                    y >= -1073741824LL && y <= 1073741824LL) {
                    regs[a] = npl_fixnum(x * y);
                    NEXT_OP();
                }
            }
            SYNC_IP();
            if (orgasm_check_num2_status("*", vb, vc, &vm_err) != 0) goto L_vm_raise;
            NplVal res = npl_false();
            if (npl_number_mul_status(vb, vc, &res) != 0) VM_RAISE_ERR(res);
            RELOAD_FRAME();
            SET_REG(a, res);
            NEXT_OP();
        }
        CASE_OP(OP_LT): {
            NplVal vb = regs[b], vc = regs[c];
            if (npl_is_fixnum(vb) && npl_is_fixnum(vc)) {
                regs[a] = (npl_fixnum_value(vb) < npl_fixnum_value(vc)) ? npl_true() : npl_false();
                NEXT_OP();
            }
            SYNC_IP();
            if (orgasm_check_num2_status("<", vb, vc, &vm_err) != 0) goto L_vm_raise;
            NplVal cmp_v = npl_false();
            if (npl_number_compare_status(vb, vc, &cmp_v) != 0) VM_RAISE_ERR(cmp_v);
            int64_t cmp = npl_fixnum_value(cmp_v);
            RELOAD_FRAME();
            regs[a] = (cmp < 0) ? npl_true() : npl_false();
            NEXT_OP();
        }
        CASE_OP(OP_LE): {
            NplVal vb = regs[b], vc = regs[c];
            if (npl_is_fixnum(vb) && npl_is_fixnum(vc)) {
                regs[a] = (npl_fixnum_value(vb) <= npl_fixnum_value(vc)) ? npl_true() : npl_false();
                NEXT_OP();
            }
            SYNC_IP();
            if (orgasm_check_num2_status("<=", vb, vc, &vm_err) != 0) goto L_vm_raise;
            NplVal cmp_v = npl_false();
            if (npl_number_compare_status(vb, vc, &cmp_v) != 0) VM_RAISE_ERR(cmp_v);
            int64_t cmp = npl_fixnum_value(cmp_v);
            RELOAD_FRAME();
            regs[a] = (cmp <= 0) ? npl_true() : npl_false();
            NEXT_OP();
        }
        CASE_OP(OP_GT): {
            NplVal vb = regs[b], vc = regs[c];
            if (npl_is_fixnum(vb) && npl_is_fixnum(vc)) {
                regs[a] = (npl_fixnum_value(vb) > npl_fixnum_value(vc)) ? npl_true() : npl_false();
                NEXT_OP();
            }
            SYNC_IP();
            if (orgasm_check_num2_status(">", vb, vc, &vm_err) != 0) goto L_vm_raise;
            NplVal cmp_v = npl_false();
            if (npl_number_compare_status(vb, vc, &cmp_v) != 0) VM_RAISE_ERR(cmp_v);
            int64_t cmp = npl_fixnum_value(cmp_v);
            RELOAD_FRAME();
            regs[a] = (cmp == 1) ? npl_true() : npl_false();
            NEXT_OP();
        }
        CASE_OP(OP_GE): {
            NplVal vb = regs[b], vc = regs[c];
            if (npl_is_fixnum(vb) && npl_is_fixnum(vc)) {
                regs[a] = (npl_fixnum_value(vb) >= npl_fixnum_value(vc)) ? npl_true() : npl_false();
                NEXT_OP();
            }
            SYNC_IP();
            if (orgasm_check_num2_status(">=", vb, vc, &vm_err) != 0) goto L_vm_raise;
            NplVal cmp_v = npl_false();
            if (npl_number_compare_status(vb, vc, &cmp_v) != 0) VM_RAISE_ERR(cmp_v);
            int64_t cmp = npl_fixnum_value(cmp_v);
            RELOAD_FRAME();
            regs[a] = (cmp == 0 || cmp == 1) ? npl_true() : npl_false();
            NEXT_OP();
        }
        CASE_OP(OP_NUM_EQ): {
            NplVal vb = regs[b], vc = regs[c];
            if (npl_is_fixnum(vb) && npl_is_fixnum(vc)) {
                regs[a] = (vb == vc) ? npl_true() : npl_false();
                NEXT_OP();
            }
            SYNC_IP();
            if (orgasm_check_num2_status("=", vb, vc, &vm_err) != 0) goto L_vm_raise;
            int eq = 0;
            if (orgasm_num_eq_status(vb, vc, &eq, &vm_err) != 0) goto L_vm_raise;
            RELOAD_FRAME();
            regs[a] = eq ? npl_true() : npl_false();
            NEXT_OP();
        }
        CASE_OP(OP_CONS): {
            SYNC_IP();
            NplVal r = npl_cons(regs[b], regs[c]);
            RELOAD_FRAME();
            SET_REG(a, r);
            NEXT_OP();
        }
        CASE_OP(OP_CAR): {
            NplVal vb = regs[b];
            if (npl_is_pair(vb)) {
                SET_REG(a, npl_pair_ptr(vb)->car);
                NEXT_OP();
            }
            SYNC_IP();
            NplVal r = npl_false();
            if (npl_car_status(vb, &r) != 0) VM_RAISE_ERR(r);
            RELOAD_FRAME();
            SET_REG(a, r);
            NEXT_OP();
        }
        CASE_OP(OP_CDR): {
            NplVal vb = regs[b];
            if (npl_is_pair(vb)) {
                SET_REG(a, npl_pair_ptr(vb)->cdr);
                NEXT_OP();
            }
            SYNC_IP();
            NplVal r = npl_false();
            if (npl_cdr_status(vb, &r) != 0) VM_RAISE_ERR(r);
            RELOAD_FRAME();
            SET_REG(a, r);
            NEXT_OP();
        }
        CASE_OP(OP_NULLP):
            regs[a] = npl_is_nil(regs[b]) ? npl_true() : npl_false();
            NEXT_OP();
        CASE_OP(OP_PAIRP):
            regs[a] = npl_is_pair(regs[b]) ? npl_true() : npl_false();
            NEXT_OP();
        CASE_OP(OP_VEC_REF): {
            NplVal vb = regs[b], vc = regs[c];
            if (npl_is_boxed(vb) && npl_header(vb)->tag == BOX_VECTOR && npl_is_fixnum(vc)) {
                NplVector *v = (NplVector *)npl_header(vb);
                int64_t idx = npl_fixnum_value(vc);
                if (idx >= 0 && (uint64_t)idx < (uint64_t)v->length) {
                    SET_REG(a, v->data[(size_t)idx]);
                    NEXT_OP();
                }
            }
            SYNC_IP();
            NplVal r = npl_false();
            if (npl_vector_ref_status(vb, vc, &r) != 0) VM_RAISE_ERR(r);
            RELOAD_FRAME();
            SET_REG(a, r);
            NEXT_OP();
        }
        CASE_OP(OP_VEC_SET): {
            SYNC_IP();
            NplVal r = npl_false();
            if (npl_vector_set_status(regs[a], regs[b], regs[c], &r) != 0)
                VM_RAISE_ERR(r);
            NEXT_OP();
        }
        CASE_OP(OP_VEC_LEN): {
            NplVal vb = regs[b];
            if (npl_is_boxed(vb) && npl_header(vb)->tag == BOX_VECTOR) {
                regs[a] = npl_fixnum((int64_t)((NplVector *)npl_header(vb))->length);
                NEXT_OP();
            }
            SYNC_IP();
            NplVal r = npl_false();
            if (npl_vector_length_status(vb, &r) != 0) VM_RAISE_ERR(r);
            regs[a] = r;
            NEXT_OP();
        }
        CASE_OP(OP_CALL_NOMARK):
            call_has_marks = 0;
            goto L_do_call;
        CASE_OP(OP_CALL):
            call_has_marks = orgasm_has_active_marks(ctx);
        L_do_call: {
            int has_marks = call_has_marks;
            NplVal proc = regs[b];
            if (orgasm_is_vm_closure(proc) && depth < ORGASM_MAX_FRAMES) {
                NplClosure *cl = (NplClosure *)npl_header(proc);
                NplVector *pack = (NplVector *)npl_header(cl->environment);
                NplVal callee_chunk = orgasm_resolve_chunk(pack->data[0]);
                NplVal callee_env = pack->data[1];
                NplVector *ccv = (NplVector *)npl_header(callee_chunk);
                int64_t fixed = npl_fixnum_value(ccv->data[3]);
                int rest = !npl_is_false(ccv->data[4]);
                size_t cur_max = (size_t)npl_fixnum_value(chunk_v->data[5]);
                size_t next_bp = bp + cur_max;
                size_t callee_max = (size_t)npl_fixnum_value(ccv->data[5]);
                if (!rest && (int64_t)c == fixed && !has_marks &&
                    depth + 1u <= (size_t)fvec->length / FR_STRIDE &&
                    next_bp + callee_max <= (size_t)rvec->length) {
                    fvec->data[fbase + FR_IP] = npl_fixnum((int64_t)ip);
                    NplVal *dst_regs = rvec->data + next_bp;
                    NplVal *src_regs = regs + b + 1u;
                    for (unsigned i = 0; i < c; i++) {
                        NplVal v = src_regs[i];
                        dst_regs[i] = v;
                        npl_gc_write_barrier(&rvec->header, v);
                    }
                    size_t nb = depth * FR_STRIDE;
                    fvec->data[nb + FR_CHUNK] = callee_chunk;
                    npl_gc_write_barrier(&fvec->header, callee_chunk);
                    fvec->data[nb + FR_ENV] = callee_env;
                    npl_gc_write_barrier(&fvec->header, callee_env);
                    fvec->data[nb + FR_BP] = npl_fixnum((int64_t)next_bp);
                    fvec->data[nb + FR_IP] = npl_fixnum(0);
                    fvec->data[nb + FR_RET] = npl_fixnum((int64_t)a);
                    fvec->data[nb + FR_MARK] = npl_false();
                    depth++;
                    vp->data[VM_DEPTH] = npl_fixnum((int64_t)depth);
                    fi = depth - 1u;
                    fbase = nb;
                    bp = next_bp;
                    ip = 0;
                    chunk_v = ccv;
                    code_bytes = ((NplBytevector *)npl_header(ccv->data[0]))->data;
                    consts = ((NplVector *)npl_header(ccv->data[1]))->data;
                    regs = dst_regs;
                    NEXT_OP();
                }
                SYNC_IP();
                if (orgasm_check_arity_status(callee_chunk, (int64_t)c, &vm_err) != 0)
                    goto L_vm_raise;
                npl_gc_root(&callee_chunk);
                npl_gc_root(&callee_env);
                NplVal saved_mark = has_marks ? npl_mark_scope_push() : npl_false();
                npl_gc_root(&saved_mark);
                if (depth + 1u > (size_t)((NplVector *)npl_header(
                        ((NplVector *)npl_header(vm_pack))->data[VM_FRAMES_VEC]))->length / FR_STRIDE) {
                    if (orgasm_ensure_frames_status(vm_pack, depth + 1u, &vm_err) != 0) {
                        npl_gc_unroot(&saved_mark);
                        npl_gc_unroot(&callee_env);
                        npl_gc_unroot(&callee_chunk);
                        goto L_vm_raise;
                    }
                }
                if (next_bp + callee_max + 8u > (size_t)((NplVector *)npl_header(
                        ((NplVector *)npl_header(vm_pack))->data[VM_REG_VEC]))->length)
                    orgasm_ensure_regs(vm_pack, next_bp + callee_max + 8u);
                orgasm_bind_args_from_regs(vm_pack, next_bp, callee_chunk,
                                           (int64_t)c, bp + b + 1u);
                vp = (NplVector *)npl_header(vm_pack);
                NplVal fv = vp->data[VM_FRAMES_VEC];
                size_t nb = depth * FR_STRIDE;
                orgasm_vec_set(fv, nb + FR_CHUNK, callee_chunk);
                orgasm_vec_set(fv, nb + FR_ENV, callee_env);
                ((NplVector *)npl_header(fv))->data[nb + FR_BP] = npl_fixnum((int64_t)next_bp);
                ((NplVector *)npl_header(fv))->data[nb + FR_IP] = npl_fixnum(0);
                ((NplVector *)npl_header(fv))->data[nb + FR_RET] = npl_fixnum((int64_t)a);
                orgasm_vec_set(fv, nb + FR_MARK, saved_mark);
                vp->data[VM_DEPTH] = npl_fixnum((int64_t)(depth + 1u));
                npl_gc_unroot(&saved_mark);
                npl_gc_unroot(&callee_env);
                npl_gc_unroot(&callee_chunk);
                RELOAD_FRAME();
            } else {
                SYNC_IP();
                npl_gc_root(&proc);
                NplVal saved_mark = has_marks ? npl_mark_scope_push() : npl_false();
                npl_gc_root(&saved_mark);
                vp = (NplVector *)npl_header(vm_pack);
                vp->data[VM_SUSPEND_R] = npl_fixnum((int64_t)a);
                vp->data[VM_CAP_EPOCH] = npl_fixnum((int64_t)npl_cont_capture_epoch());
                orgasm_vec_set(vm_pack, VM_SUSPEND_MARK, saved_mark);
                NplVal k_resume = npl_make_closure(orgasm_resume_entry, vm_pack, -1);
                npl_gc_root(&k_resume);
                if (has_marks) {
                    k_resume = npl_segment_relay(k_resume, npl_mark_scope_current());
                }
                NplVal cur_rv = ((NplVector *)npl_header(vm_pack))->data[VM_REG_VEC];
                NplVal *arg_src = ((NplVector *)npl_header(cur_rv))->data + bp + b + 1u;
                orgasm_cleanup_guard(&guard);
                npl_cleanup_pop();
                int ext_err = orgasm_tail_to_external_status(proc, k_resume, arg_src, c, &vm_err);
                npl_gc_unroot(&k_resume);
                npl_gc_unroot(&saved_mark);
                npl_gc_unroot(&proc);
                npl_gc_unroot(&vm_pack);
                if (ext_err != 0) npl_raise(vm_err, npl_nil(), 0);
                return npl_nil();
            }
            NEXT_OP();
        }
        CASE_OP(OP_TAILCALL): {
            CHECK_SAFEPOINT();
            NplVal proc = regs[b];
            if (orgasm_is_vm_closure(proc)) {
                NplClosure *cl = (NplClosure *)npl_header(proc);
                NplVector *pack = (NplVector *)npl_header(cl->environment);
                NplVal callee_chunk = orgasm_resolve_chunk(pack->data[0]);
                NplVal callee_env = pack->data[1];
                NplVector *ccv = (NplVector *)npl_header(callee_chunk);
                int64_t fixed = npl_fixnum_value(ccv->data[3]);
                int rest = !npl_is_false(ccv->data[4]);
                size_t callee_max = (size_t)npl_fixnum_value(ccv->data[5]);
                if (!rest && (int64_t)c == fixed &&
                    bp + callee_max <= (size_t)rvec->length) {
                    NplVal *src_regs = regs + b + 1u;
                    for (unsigned i = 0; i < c; i++) {
                        NplVal v = src_regs[i];
                        regs[i] = v;
                        npl_gc_write_barrier(&rvec->header, v);
                    }
                    fvec->data[fbase + FR_CHUNK] = callee_chunk;
                    npl_gc_write_barrier(&fvec->header, callee_chunk);
                    fvec->data[fbase + FR_ENV] = callee_env;
                    npl_gc_write_barrier(&fvec->header, callee_env);
                    fvec->data[fbase + FR_IP] = npl_fixnum(0);
                    ip = 0;
                    chunk_v = ccv;
                    code_bytes = ((NplBytevector *)npl_header(ccv->data[0]))->data;
                    consts = ((NplVector *)npl_header(ccv->data[1]))->data;
                    NEXT_OP();
                }
                SYNC_IP();
                if (orgasm_check_arity_status(callee_chunk, (int64_t)c, &vm_err) != 0)
                    goto L_vm_raise;
                npl_gc_root(&callee_chunk);
                npl_gc_root(&callee_env);
                if (bp + callee_max + (size_t)c + 8u > (size_t)rvec->length)
                    orgasm_ensure_regs(vm_pack, bp + callee_max + (size_t)c + 8u);
                orgasm_bind_args_from_regs(vm_pack, bp, callee_chunk,
                                           (int64_t)c, bp + b + 1u);
                vp = (NplVector *)npl_header(vm_pack);
                NplVal fv = vp->data[VM_FRAMES_VEC];
                orgasm_vec_set(fv, fbase + FR_CHUNK, callee_chunk);
                orgasm_vec_set(fv, fbase + FR_ENV, callee_env);
                ((NplVector *)npl_header(fv))->data[fbase + FR_IP] = npl_fixnum(0);
                npl_gc_unroot(&callee_env);
                npl_gc_unroot(&callee_chunk);
                RELOAD_FRAME();
            } else if (depth == 1u) {
                SYNC_IP();
                NplVal cont = vp->data[VM_CONT];
                NplVal saved_mark = fvec->data[fbase + FR_MARK];
                if (__builtin_expect(!npl_is_nil(ctx->marks) || !npl_is_false(saved_mark), 0)) {
                    npl_gc_root(&proc);
                    npl_gc_root(&cont);
                    npl_gc_root(&saved_mark);
                    NplVal target_k = orgasm_is_segment(cont) ? npl_segment_closure(cont) : cont;
                    NplVal state = npl_cons(saved_mark, target_k);
                    NplVal restore_k = npl_make_closure(orgasm_mark_restore_entry, state, -1);
                    NplVal relay_seg = orgasm_is_segment(ctx->marks) ? ctx->marks : cont;
                    cont = npl_segment_relay(restore_k, relay_seg);
                    NplVal cur_rv = ((NplVector *)npl_header(vm_pack))->data[VM_REG_VEC];
                    NplVal *arg_src = ((NplVector *)npl_header(cur_rv))->data + bp + b + 1u;
                    orgasm_cleanup_guard(&guard);
                    npl_cleanup_pop();
                    int ext_err = orgasm_tail_to_external_status(proc, cont, arg_src, c, &vm_err);
                    npl_gc_unroot(&saved_mark);
                    npl_gc_unroot(&cont);
                    npl_gc_unroot(&proc);
                    npl_gc_unroot(&vm_pack);
                    if (ext_err != 0) npl_raise(vm_err, npl_nil(), 0);
                    return npl_nil();
                }
                orgasm_cleanup_guard(&guard);
                npl_cleanup_pop();
                int ext_err = orgasm_tail_to_external_status(proc, cont, regs + b + 1u, c, &vm_err);
                npl_gc_unroot(&vm_pack);
                if (ext_err != 0) npl_raise(vm_err, npl_nil(), 0);
                return npl_nil();
            } else {
                SYNC_IP();
                size_t ret_reg = (size_t)npl_fixnum_value(fvec->data[fbase + FR_RET]);
                NplVal saved_mark = fvec->data[fbase + FR_MARK];
                fvec->data[fbase + FR_CHUNK] = npl_false();
                fvec->data[fbase + FR_ENV] = npl_false();
                fvec->data[fbase + FR_MARK] = npl_false();
                vp->data[VM_DEPTH] = npl_fixnum((int64_t)(depth - 1u));
                vp->data[VM_SUSPEND_R] = npl_fixnum((int64_t)ret_reg);
                vp->data[VM_CAP_EPOCH] = npl_fixnum((int64_t)npl_cont_capture_epoch());
                orgasm_vec_set(vm_pack, VM_SUSPEND_MARK, saved_mark);
                npl_gc_root(&proc);
                NplVal k_resume = npl_make_closure(orgasm_resume_entry, vm_pack, -1);
                npl_gc_root(&k_resume);
                if (!npl_is_nil(ctx->marks)) {
                    k_resume = npl_segment_relay(k_resume, npl_mark_scope_current());
                }
                NplVal cur_rv = ((NplVector *)npl_header(vm_pack))->data[VM_REG_VEC];
                NplVal *arg_src = ((NplVector *)npl_header(cur_rv))->data + bp + b + 1u;
                orgasm_cleanup_guard(&guard);
                npl_cleanup_pop();
                int ext_err = orgasm_tail_to_external_status(proc, k_resume, arg_src, c, &vm_err);
                npl_gc_unroot(&k_resume);
                npl_gc_unroot(&proc);
                npl_gc_unroot(&vm_pack);
                if (ext_err != 0) npl_raise(vm_err, npl_nil(), 0);
                return npl_nil();
            }
            NEXT_OP();
        }
        CASE_OP(OP_CLOSURE): {
            SYNC_IP();
            NplVal cl = npl_false();
            if (npl_orgasm_make_closure_status(
                    consts[bx], fvec->data[fbase + FR_ENV], unbound, &cl) != 0)
                VM_RAISE_ERR(cl);
            RELOAD_FRAME();
            SET_REG(a, cl);
            NEXT_OP();
        }
        CASE_OP(OP_NEW_ENV): {
            SYNC_IP();
            NplVal cur_env = fvec->data[fbase + FR_ENV];
            npl_gc_root(&cur_env);
            SET_REG(a, cur_env);
            NplVal env_v = orgasm_alloc_vector((size_t)b + 1u, npl_false());
            orgasm_vec_set(env_v, 0, cur_env);
            RELOAD_FRAME();
            for (unsigned i = 0; i < b; i++)
                orgasm_vec_set(env_v, (size_t)i + 1u, regs[c + i]);
            orgasm_vec_set(vp->data[VM_FRAMES_VEC], fbase + FR_ENV, env_v);
            npl_gc_unroot(&cur_env);
            NEXT_OP();
        }
        CASE_OP(OP_SET_ENV):
            orgasm_vec_set(vp->data[VM_FRAMES_VEC], fbase + FR_ENV, regs[a]);
            NEXT_OP();
        CASE_OP(OP_BV_REF): {
            NplVal vb = regs[b], vc = regs[c];
            if (npl_is_boxed(vb) && npl_header(vb)->tag == BOX_BYTEVECTOR && npl_is_fixnum(vc)) {
                NplBytevector *bv = (NplBytevector *)npl_header(vb);
                int64_t idx = npl_fixnum_value(vc);
                if (idx >= 0 && (uint64_t)idx < (uint64_t)bv->length) {
                    regs[a] = npl_fixnum((int64_t)bv->data[(size_t)idx]);
                    NEXT_OP();
                }
            }
            SYNC_IP();
            NplVal r = npl_false();
            if (npl_bytevector_ref_status(vb, vc, &r) != 0) VM_RAISE_ERR(r);
            regs[a] = r;
            NEXT_OP();
        }
        CASE_OP(OP_BV_SET): {
            SYNC_IP();
            NplVal r = npl_false();
            if (npl_bytevector_set_status(regs[a], regs[b], regs[c], &r) != 0)
                VM_RAISE_ERR(r);
            NEXT_OP();
        }
        CASE_OP(OP_BV_LEN): {
            NplVal vb = regs[b];
            if (npl_is_boxed(vb) && npl_header(vb)->tag == BOX_BYTEVECTOR) {
                regs[a] = npl_fixnum((int64_t)((NplBytevector *)npl_header(vb))->length);
                NEXT_OP();
            }
            SYNC_IP();
            NplVal r = npl_false();
            if (npl_bytevector_length_status(vb, &r) != 0) VM_RAISE_ERR(r);
            regs[a] = r;
            NEXT_OP();
        }
        CASE_OP(OP_STR_REF): {
            SYNC_IP();
            if (!npl_is_boxed(regs[b]) || npl_header(regs[b])->tag != BOX_STRING)
                VM_RAISE_PRIM("string-ref", "expected a string", regs[b]);
            NplVal r = npl_false();
            if (npl_string_char_ref_status(regs[b], regs[c], &r) != 0)
                VM_RAISE_ERR(r);
            regs[a] = r;
            NEXT_OP();
        }
        CASE_OP(OP_STR_LEN): {
            SYNC_IP();
            if (!npl_is_boxed(regs[b]) || npl_header(regs[b])->tag != BOX_STRING)
                VM_RAISE_PRIM("string-length", "expected a string", regs[b]);
            NplVal r = npl_false();
            if (npl_string_length_status(regs[b], &r) != 0) VM_RAISE_ERR(r);
            regs[a] = r;
            NEXT_OP();
        }
        CASE_OP(OP_CHAR_INT): {
            NplVal v = regs[b];
            if (!npl_is_char(v)) {
                VM_RAISE_PRIM("char->integer", "expected a character", v);
            }
            regs[a] = npl_fixnum((int64_t)npl_char_value(v));
            NEXT_OP();
        }
        CASE_OP(OP_STR_EQ): {
            SYNC_IP();
            if (!npl_is_boxed(regs[b]) || npl_header(regs[b])->tag != BOX_STRING)
                VM_RAISE_PRIM("string=?", "expected a string", regs[b]);
            if (!npl_is_boxed(regs[c]) || npl_header(regs[c])->tag != BOX_STRING)
                VM_RAISE_PRIM("string=?", "expected a string", regs[c]);
            NplVal r = npl_false();
            if (npl_string_equal_status(regs[b], regs[c], &r) != 0)
                VM_RAISE_ERR(r);
            regs[a] = r;
            NEXT_OP();
        }
        CASE_OP(OP_TYPEP):
            if (c == 8u && !npl_is_fixnum(regs[b])) SYNC_IP();
            regs[a] = orgasm_typep(regs[b], c) ? npl_true() : npl_false();
            NEXT_OP();
        CASE_OP(OP_SET_CAR): {
            SYNC_IP();
            NplVal r = npl_false();
            if (npl_set_car_status(regs[a], regs[b], &r) != 0) VM_RAISE_ERR(r);
            NEXT_OP();
        }
        CASE_OP(OP_SET_CDR): {
            SYNC_IP();
            NplVal r = npl_false();
            if (npl_set_cdr_status(regs[a], regs[b], &r) != 0) VM_RAISE_ERR(r);
            NEXT_OP();
        }
        CASE_OP(OP_QUOTIENT): {
            NplVal vb = regs[b], vc = regs[c];
            if (npl_is_fixnum(vb) && npl_is_fixnum(vc)) {
                int64_t y = npl_fixnum_value(vc);
                if (y != 0 && y != -1) {
                    regs[a] = npl_fixnum(npl_fixnum_value(vb) / y);
                    NEXT_OP();
                }
            }
            SYNC_IP();
            NplVal r = npl_false();
            if (orgasm_int_div_status("quotient", 0, vb, vc, &r) != 0)
                VM_RAISE_ERR(r);
            RELOAD_FRAME();
            SET_REG(a, r);
            NEXT_OP();
        }
        CASE_OP(OP_REMAINDER): {
            NplVal vb = regs[b], vc = regs[c];
            if (npl_is_fixnum(vb) && npl_is_fixnum(vc)) {
                int64_t y = npl_fixnum_value(vc);
                if (y != 0 && y != -1) {
                    regs[a] = npl_fixnum(npl_fixnum_value(vb) % y);
                    NEXT_OP();
                }
            }
            SYNC_IP();
            NplVal r = npl_false();
            if (orgasm_int_div_status("remainder", 1, vb, vc, &r) != 0)
                VM_RAISE_ERR(r);
            RELOAD_FRAME();
            SET_REG(a, r);
            NEXT_OP();
        }
        CASE_OP(OP_STR_APPEND2): {
            SYNC_IP();
            if (!npl_is_boxed(regs[b]) || npl_header(regs[b])->tag != BOX_STRING)
                VM_RAISE_PRIM("string-append", "expected a string", regs[b]);
            if (!npl_is_boxed(regs[c]) || npl_header(regs[c])->tag != BOX_STRING)
                VM_RAISE_PRIM("string-append", "expected a string", regs[c]);
            NplVal r = npl_false();
            if (npl_string_append_status(regs[b], regs[c], &r) != 0)
                VM_RAISE_ERR(r);
            RELOAD_FRAME();
            SET_REG(a, r);
            NEXT_OP();
        }
        CASE_OP(OP_SUBSTRING): {
            SYNC_IP();
            if (!npl_is_boxed(regs[b]) || npl_header(regs[b])->tag != BOX_STRING)
                VM_RAISE_PRIM("substring", "expected a string", regs[b]);
            NplVal r = npl_false();
            if (npl_substring_status(regs[b], regs[b + 1u], regs[b + 2u], &r) != 0)
                VM_RAISE_ERR(r);
            RELOAD_FRAME();
            SET_REG(a, r);
            NEXT_OP();
        }
        CASE_OP(OP_INT_CHAR): {
            NplVal v = regs[b];
            if (!npl_is_fixnum(v)) {
                VM_RAISE_PRIM("integer->char", "expected an exact integer", v);
            }
            int64_t cp = npl_fixnum_value(v);
            if (cp < 0 || cp > 0x10FFFF || (cp >= 0xD800 && cp <= 0xDFFF)) {
                VM_RAISE_PRIM("integer->char", "expected a Unicode scalar value", v);
            }
            regs[a] = npl_char((uint32_t)cp);
            NEXT_OP();
        }
        CASE_OP(OP_REC_REF): {
            SYNC_IP();
            NplVal r = npl_false();
            if (npl_record_ref_status(regs[b], regs[b + 1u], regs[b + 2u], &r) != 0)
                VM_RAISE_ERR(r);
            RELOAD_FRAME();
            SET_REG(a, r);
            NEXT_OP();
        }
        CASE_OP(OP_REC_SET): {
            SYNC_IP();
            NplVal r = npl_false();
            if (npl_record_set_status(regs[a], regs[a + 1u], regs[a + 2u],
                                      regs[a + 3u], &r) != 0)
                VM_RAISE_ERR(r);
            NEXT_OP();
        }
        CASE_OP(OP_PROFILE): {
            static const unsigned arities[] = {1, 6, 1, 2, 2, 4};
            SYNC_IP();
            unsigned frame_size = (unsigned)npl_fixnum_value(chunk_v->data[5]);
            if (c >= sizeof arities / sizeof arities[0] ||
                b + arities[c] > frame_size || a >= frame_size)
                VM_RAISE_PRIM("orgasm-vm", "invalid coverage probe", npl_fixnum(c));
            /* Probes must not suspend the VM or install a continuation mark frame. */
            NplVal result = orgasm_profile_probe(c, regs + b);
            RELOAD_FRAME();
            SET_REG(a, result);
            NEXT_OP();
        }
        CASE_OP(OP_WCM_TAIL): {
            SYNC_IP();
            NplVal tok = npl_mark_scope_begin(regs[b], regs[c]);
            npl_gc_root(&tok);
            RELOAD_FRAME();
            if (npl_is_false(fvec->data[fbase + FR_MARK])) {
                orgasm_vec_set(vp->data[VM_FRAMES_VEC], fbase + FR_MARK, tok);
            }
            npl_gc_unroot(&tok);
            NEXT_OP();
        }
        CASE_OP(OP_WCM_FRAME): {
            /* a = dst (or 255 = discard), b = base_reg where [b]=key, [b+1]=val, [b+2]=body_chunk */
            SYNC_IP();
            if (depth + 1u > ORGASM_MAX_FRAMES)
                VM_RAISE_PRIM("with-continuation-mark", "VM call stack overflow",
                              npl_fixnum((int64_t)(depth + 1u)));
            NplVal key = regs[b];
            NplVal val = regs[b + 1u];
            NplVal body_chunk = orgasm_resolve_chunk(regs[b + 2u]);
            NplVal cur_env = fvec->data[fbase + FR_ENV];
            npl_gc_root(&body_chunk);
            npl_gc_root(&cur_env);
            NplVal saved_mark = npl_mark_scope_begin_frame(key, val);
            npl_gc_root(&saved_mark);
            vp = (NplVector *)npl_header(vm_pack);
            fvec = (NplVector *)npl_header(vp->data[VM_FRAMES_VEC]);
            chunk_v = (NplVector *)npl_header(fvec->data[fbase + FR_CHUNK]);
            size_t cur_max = (size_t)npl_fixnum_value(chunk_v->data[5]);
            size_t next_bp = bp + cur_max;
            size_t body_max = (size_t)npl_fixnum_value(((NplVector *)npl_header(body_chunk))->data[5]);
            if (depth + 1u > (size_t)fvec->length / FR_STRIDE) {
                if (orgasm_ensure_frames_status(vm_pack, depth + 1u, &vm_err) != 0) {
                    npl_gc_unroot(&saved_mark);
                    npl_gc_unroot(&cur_env);
                    npl_gc_unroot(&body_chunk);
                    goto L_vm_raise;
                }
            }
            if (next_bp + body_max + 8u > (size_t)((NplVector *)npl_header(
                    ((NplVector *)npl_header(vm_pack))->data[VM_REG_VEC]))->length)
                orgasm_ensure_regs(vm_pack, next_bp + body_max + 8u);
            vp = (NplVector *)npl_header(vm_pack);
            NplVal fv = vp->data[VM_FRAMES_VEC];
            size_t nb = depth * FR_STRIDE;
            orgasm_vec_set(fv, nb + FR_CHUNK, body_chunk);
            orgasm_vec_set(fv, nb + FR_ENV, cur_env);
            ((NplVector *)npl_header(fv))->data[nb + FR_BP] = npl_fixnum((int64_t)next_bp);
            ((NplVector *)npl_header(fv))->data[nb + FR_IP] = npl_fixnum(0);
            ((NplVector *)npl_header(fv))->data[nb + FR_RET] = npl_fixnum((int64_t)a);
            orgasm_vec_set(fv, nb + FR_MARK, saved_mark);
            vp->data[VM_DEPTH] = npl_fixnum((int64_t)(depth + 1u));
            npl_gc_unroot(&saved_mark);
            npl_gc_unroot(&cur_env);
            npl_gc_unroot(&body_chunk);
            RELOAD_FRAME();
            NEXT_OP();
        }
#if !ORGASM_THREADED
        default:
            VM_RAISE_PRIM("orgasm-vm", "unknown opcode", npl_fixnum((int64_t)op));
        }
    }
#endif
L_vm_raise:
    orgasm_cleanup_guard(&guard);
    npl_cleanup_pop();
    npl_gc_unroot(&vm_pack);
    npl_raise(vm_err, npl_nil(), 0);
    return npl_nil();
#undef VM_RAISE_ERR
#undef VM_RAISE_PRIM
}
#if defined(__GNUC__) || defined(__clang__)
#pragma GCC diagnostic pop
#endif

static NplVal orgasm_clone_pack(NplVal src)
{
    npl_gc_root(&src);
    NplVector *svp = (NplVector *)npl_header(src);
    size_t depth = (size_t)npl_fixnum_value(svp->data[VM_DEPTH]);
    NplVector *s_rv = (NplVector *)npl_header(svp->data[VM_REG_VEC]);
    size_t active_regs = (size_t)s_rv->length;
    if (depth > 0) {
        NplVector *sfv = (NplVector *)npl_header(svp->data[VM_FRAMES_VEC]);
        size_t fb = (depth - 1u) * FR_STRIDE;
        size_t bp = (size_t)npl_fixnum_value(sfv->data[fb + FR_BP]);
        NplVector *cv = (NplVector *)npl_header(sfv->data[fb + FR_CHUNK]);
        size_t need = bp + (size_t)npl_fixnum_value(cv->data[5]) + 16u;
        if (need < active_regs) active_regs = need;
    }
    size_t fcap = depth < ORGASM_INIT_FRAMES ? ORGASM_INIT_FRAMES : depth;
    NplVal dst = orgasm_alloc_vector(VM_PACK_LEN, npl_false());
    npl_gc_root(&dst);
    NplVal d_reg = orgasm_alloc_vector(active_regs < 8u ? 8u : active_regs, npl_false());
    orgasm_vec_set(dst, VM_REG_VEC, d_reg);
    NplVal d_fv = orgasm_alloc_vector(fcap * FR_STRIDE, npl_false());
    orgasm_vec_set(dst, VM_FRAMES_VEC, d_fv);
    svp = (NplVector *)npl_header(src);
    NplVector *dvp = (NplVector *)npl_header(dst);
    dvp->data[VM_DEPTH] = svp->data[VM_DEPTH];
    orgasm_vec_set(dst, VM_CONT, svp->data[VM_CONT]);
    orgasm_vec_set(dst, VM_UNBOUND, svp->data[VM_UNBOUND]);
    dvp->data[VM_SUSPEND_R] = svp->data[VM_SUSPEND_R];
    dvp->data[VM_CAP_EPOCH] = svp->data[VM_CAP_EPOCH];
    orgasm_vec_set(dst, VM_SUSPEND_MARK, svp->data[VM_SUSPEND_MARK]);
    NplVal s_reg_v = svp->data[VM_REG_VEC];
    size_t slen = (size_t)((NplVector *)npl_header(s_reg_v))->length;
    size_t copy_r = active_regs <= slen ? active_regs : slen;
    orgasm_copy_vec_slots(dvp->data[VM_REG_VEC], s_reg_v, copy_r);
    orgasm_copy_vec_slots(dvp->data[VM_FRAMES_VEC], svp->data[VM_FRAMES_VEC], depth * FR_STRIDE);
    npl_gc_unroot(&dst);
    npl_gc_unroot(&src);
    return dst;
}

static NplVal orgasm_resume_entry(NplVal snap_pack, int64_t argc, NplVal *argv)
{
    NplThreadContext *ctx = npl_ctx();
    NplVector *svp = (NplVector *)npl_header(snap_pack);
    size_t dst_reg = (size_t)npl_fixnum_value(svp->data[VM_SUSPEND_R]);
    NplVal suspend_mark = svp->data[VM_SUSPEND_MARK];
    if (__builtin_expect(!npl_is_false(suspend_mark), 0)) {
        orgasm_restore_mark(ctx, suspend_mark);
    }
    NplVal ret = npl_false();
    if (dst_reg != ORGASM_DISCARD_REG) {
        if (argc != 1) {
            NplVal err = npl_make_error_object_internal(
                "error", "value context", "expected 1 value", npl_fixnum(argc));
            npl_raise(err, npl_nil(), 0);
            return npl_nil();
        }
        ret = argv[0];
        if (npl_is_boxed(ret) && npl_header(ret)->tag == BOX_VALUES) {
            NplValues *values = (NplValues *)npl_header(ret);
            NplVal err = npl_make_error_object_internal(
                "error", "value context", "expected 1 value",
                npl_fixnum((int64_t)values->count));
            npl_raise(err, npl_nil(), 0);
            return npl_nil();
        }
    }
    uint64_t cur_epoch = npl_cont_capture_epoch();
    svp = (NplVector *)npl_header(snap_pack);
    uint64_t saved_epoch = (uint64_t)npl_fixnum_value(svp->data[VM_CAP_EPOCH]);
    NplVal vm_pack;
    if (cur_epoch == saved_epoch) {
        vm_pack = snap_pack;
    } else {
        npl_gc_root(&ret);
        vm_pack = orgasm_clone_pack(snap_pack);
        npl_gc_unroot(&ret);
    }
    NplVector *vp = (NplVector *)npl_header(vm_pack);
    vp->data[VM_SUSPEND_MARK] = npl_false();
    if (dst_reg != ORGASM_DISCARD_REG) {
        size_t depth = (size_t)npl_fixnum_value(vp->data[VM_DEPTH]);
        NplVector *fvec = (NplVector *)npl_header(vp->data[VM_FRAMES_VEC]);
        size_t bp = (size_t)npl_fixnum_value(fvec->data[(depth - 1u) * FR_STRIDE + FR_BP]);
        orgasm_vec_set(vp->data[VM_REG_VEC], bp + dst_reg, ret);
    }
    return orgasm_loop(vm_pack);
}

static NplVal orgasm_cps_entry(NplVal closure_env, int64_t argc, NplVal *argv)
{
    NplThreadContext *ctx = npl_ctx();
    NplVector *pack = (NplVector *)npl_header(closure_env);
    NplVal chunk = orgasm_resolve_chunk(pack->data[0]);
    NplVal env = pack->data[1];
    NplVal unbound = pack->data[2];
    NplVal cont = argv[argc - 1];
    {
        NplVal arity_err = npl_false();
        if (orgasm_check_arity_status(chunk, argc - 1, &arity_err) != 0) {
            npl_raise(arity_err, npl_nil(), 0);
            return npl_nil();
        }
    }
    npl_gc_root(&chunk);
    npl_gc_root(&env);
    npl_gc_root(&unbound);
    npl_gc_root(&cont);
    NplVal init_mark = npl_false();
    if (__builtin_expect(orgasm_has_active_marks(ctx), 0)) {
        init_mark = npl_mark_scope_save();
        if (orgasm_is_segment(ctx->marks) &&
            ((NplContinuationSegment *)npl_header(ctx->marks))->origin_prompt !=
                ctx->current_prompts) {
            ctx->marks = orgasm_is_segment(cont) ? cont : npl_nil();
        }
        if (orgasm_is_segment(ctx->marks)) {
            ctx->current_segment = ctx->marks;
        }
    }
    NplVal vm_pack = orgasm_make_vm_pack(chunk, env, cont, unbound, init_mark);
    npl_gc_root(&vm_pack);
    orgasm_bind_init_args(vm_pack, chunk, argc - 1, argv);
    npl_gc_unroot(&vm_pack);
    npl_gc_unroot(&cont);
    npl_gc_unroot(&unbound);
    npl_gc_unroot(&env);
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
