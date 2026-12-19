/* Read-only Debug Descriptor registry and logical Scheme stack trace
 * (P2.3 Debugger M1).
 *
 * Each compiled program or module emits a static read-only table of
 * NplDebugDesc entries (mapping $_npl_fn_* and $_npl_dfn_* addresses to
 * human-readable Scheme names) and registers the slice once during module
 * initialization. Normal calls pay zero runtime overhead.
 *
 * On uncaught exceptions (or explicit npl_debug_backtrace calls), we unwind:
 *   1. Native direct-style frames via the frame-pointer chain (bounded by
 *      the thread's stack_bottom, since both QBE and the runtime preserve
 *      frame pointers).
 *   2. Trampoline / CPS frames via CTX->tail_context. */

#if !defined(_WIN32) && !defined(_GNU_SOURCE)
#define _GNU_SOURCE
#endif
#include "npl.h"
#include "thread.h"
#include "dap.h"
#include <errno.h>
#include <limits.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#if !defined(_WIN32) && (defined(__APPLE__) || defined(__GLIBC__))
#include <dlfcn.h>
#endif

typedef struct NplDebugDesc {
    uintptr_t cps_addr;
    uintptr_t direct_addr;
    const char *display_name;
    const char *module_name;
} NplDebugDesc;

typedef struct NplDebugSlice {
    const NplDebugDesc *descs;
    size_t count;
} NplDebugSlice;

enum {
    NPL_DEBUG_MAX_SLICES = 512,
    NPL_DEBUG_MAX_FRAMES = 64,
    NPL_DEBUG_PC_WINDOW  = 65536
};

static NplDebugSlice g_slices[NPL_DEBUG_MAX_SLICES];
static size_t g_slice_count = 0;
static pthread_mutex_t g_debug_lock = PTHREAD_MUTEX_INITIALIZER;

typedef struct NplResolvedFrame {
    const char *name;
    const char *loc;
    int is_direct;
} NplResolvedFrame;

static NPL_TLS NplResolvedFrame g_captured_frames[NPL_DEBUG_MAX_FRAMES];
static NPL_TLS size_t g_captured_count = 0;

void npl_debug_register_descriptors(const void *descs_ptr, int64_t count)
{
    if (!descs_ptr || count <= 0) return;
    const NplDebugDesc *descs = (const NplDebugDesc *)descs_ptr;
    pthread_mutex_lock(&g_debug_lock);
    size_t n = __atomic_load_n(&g_slice_count, __ATOMIC_RELAXED);
    for (size_t i = 0; i < n; i++) {
        if (g_slices[i].descs == descs) {
            pthread_mutex_unlock(&g_debug_lock);
            return;
        }
    }
    if (n < NPL_DEBUG_MAX_SLICES) {
        g_slices[n].descs = descs;
        g_slices[n].count = (size_t)count;
        __atomic_store_n(&g_slice_count, n + 1, __ATOMIC_RELEASE);
    }
    pthread_mutex_unlock(&g_debug_lock);
}

/* Lower bound of libnpl_runtime code addresses in the current image so that
 * runtime C frames linked immediately after the last compiled Scheme function
 * cannot falsely fall within NPL_DEBUG_PC_WINDOW of that Scheme function. */
static uintptr_t fn_addr_bits(const void *slot)
{
    uintptr_t bits = 0;
    memcpy(&bits, slot, sizeof(bits));
    return bits;
}

static uintptr_t runtime_code_floor(void)
{
    void (*f0)(const void *, int64_t) = &npl_debug_register_descriptors;
    void (*f1)(NplVal) = &npl_report_error_object;
    void (*f2)(NplVal, NplVal, int64_t) = &npl_raise;
    NplVal (*f3)(NplGenericFunction, NplVal, int64_t, NplVal *) = &npl_trampoline;
    NplVal (*f4)(NplVal) = &npl_car;
    NplVal (*f5)(NplVal, int64_t, NplVal *) = &npl_apply;
    void (*f6)(void) = &npl_safepoint_poll;
    uintptr_t addrs[] = {
        fn_addr_bits(&f0),
        fn_addr_bits(&f1),
        fn_addr_bits(&f2),
        fn_addr_bits(&f3),
        fn_addr_bits(&f4),
        fn_addr_bits(&f5),
        fn_addr_bits(&f6)
    };
    uintptr_t lo = addrs[0];
    for (size_t i = 1; i < sizeof(addrs) / sizeof(addrs[0]); i++) {
        if (addrs[i] && addrs[i] < lo) lo = addrs[i];
    }
    return lo;
}

static const NplDebugDesc *lookup_pc(uintptr_t pc, int *is_direct_out)
{
    const NplDebugDesc *best = NULL;
    uintptr_t best_dist = NPL_DEBUG_PC_WINDOW;
    uintptr_t best_addr = 0;
    int best_direct = 0;
    uintptr_t rt_floor = runtime_code_floor();
    uintptr_t sym_addr = 0;
#if !defined(_WIN32) && (defined(__APPLE__) || defined(__GLIBC__))
    Dl_info dl_info;
    if (dladdr((const void *)pc, &dl_info) && dl_info.dli_saddr) {
        sym_addr = (uintptr_t)dl_info.dli_saddr;
    }
#endif

    size_t slice_n = __atomic_load_n(&g_slice_count, __ATOMIC_ACQUIRE);
    for (size_t s = 0; s < slice_n; s++) {
        const NplDebugDesc *arr = g_slices[s].descs;
        size_t n = g_slices[s].count;
        for (size_t i = 0; i < n; i++) {
            uintptr_t daddr = arr[i].direct_addr;
            if (sym_addr && daddr == sym_addr) {
                if (is_direct_out) *is_direct_out = 1;
                return &arr[i];
            }
            if (daddr && pc >= daddr) {
                if (!(daddr < rt_floor && pc >= rt_floor)) {
                    uintptr_t dist = pc - daddr;
                    if (dist < best_dist) {
                        best_dist = dist;
                        best_addr = daddr;
                        best = &arr[i];
                        best_direct = 1;
                    }
                }
            }
            uintptr_t caddr = arr[i].cps_addr;
            if (sym_addr && caddr == sym_addr) {
                if (is_direct_out) *is_direct_out = 0;
                return &arr[i];
            }
            if (caddr && pc >= caddr) {
                if (!(caddr < rt_floor && pc >= rt_floor)) {
                    uintptr_t dist = pc - caddr;
                    if (dist < best_dist) {
                        best_dist = dist;
                        best_addr = caddr;
                        best = &arr[i];
                        best_direct = 0;
                    }
                }
            }
        }
    }
    /* If the dynamic linker knows the exact function entry containing pc and
     * that function starts strictly after our closest registered descriptor,
     * pc belongs to an unregistered helper/continuation — do not misattribute
     * it to the preceding top-level function. */
    if (best && sym_addr && sym_addr > best_addr) {
        return NULL;
    }
    if (is_direct_out) *is_direct_out = best_direct;
    return best;
}

const char *npl_debug_lookup_name(uintptr_t fn_addr)
{
    if (!fn_addr) return NULL;
    size_t slice_n = __atomic_load_n(&g_slice_count, __ATOMIC_ACQUIRE);
    for (size_t s = 0; s < slice_n; s++) {
        const NplDebugDesc *arr = g_slices[s].descs;
        size_t n = g_slices[s].count;
        for (size_t i = 0; i < n; i++) {
            if (arr[i].cps_addr == fn_addr || arr[i].direct_addr == fn_addr)
                return arr[i].display_name;
        }
    }
    return NULL;
}

const char *npl_debug_lookup_pc_name(uintptr_t pc)
{
    if (!pc) return NULL;
    const NplDebugDesc *desc = lookup_pc(pc, NULL);
    return (desc && desc->display_name) ? desc->display_name : NULL;
}

static const NplDebugDesc *lookup_exact_cps(uintptr_t fn_addr)
{
    if (!fn_addr) return NULL;
    size_t slice_n = __atomic_load_n(&g_slice_count, __ATOMIC_ACQUIRE);
    for (size_t s = 0; s < slice_n; s++) {
        const NplDebugDesc *arr = g_slices[s].descs;
        size_t n = g_slices[s].count;
        for (size_t i = 0; i < n; i++) {
            if (arr[i].cps_addr == fn_addr) return &arr[i];
        }
    }
    return NULL;
}

static size_t collect_frames(NplResolvedFrame *out, size_t max_frames)
{
    size_t count = 0;
    if (g_slice_count == 0 || max_frames == 0) return 0;

    /* 1. Walk native frame-pointer chain up to stack_bottom. */
    uintptr_t stack_bottom = npl_gc_stack_bottom_internal();
    void **fp = (void **)__builtin_frame_address(0);
    for (int step = 0; step < 256 && fp && count < max_frames; step++) {
        uintptr_t fp_addr = (uintptr_t)fp;
        if ((fp_addr & (sizeof(void *) - 1)) != 0) break;
        if (stack_bottom && fp_addr >= stack_bottom) break;
        void **next_fp = (void **)fp[0];
        uintptr_t ret_pc = (uintptr_t)fp[1];
        if (ret_pc) {
            int is_direct = 0;
            const NplDebugDesc *desc = lookup_pc(ret_pc - 1u, &is_direct);
            if (desc && desc->display_name) {
                if (count == 0 || out[count - 1].name != desc->display_name) {
                    out[count].name = desc->display_name;
                    out[count].loc = desc->module_name;
                    out[count].is_direct = is_direct;
                    count++;
                }
            }
        }
        uintptr_t next_addr = (uintptr_t)next_fp;
        if (!next_fp || next_addr <= fp_addr || (next_addr - fp_addr) > (1u << 20))
            break;
        fp = next_fp;
    }

    /* 2. Append trampoline CPS frames if not already captured. */
    NplThreadContext *ctx = npl_current_context();
    NplTailContext *tc = ctx ? ctx->tail_context : NULL;
    for (; tc && count < max_frames; tc = tc->previous) {
        uintptr_t fn_addr = (uintptr_t)tc->function;
        const NplDebugDesc *desc = lookup_exact_cps(fn_addr);
        if (desc && desc->display_name) {
            int seen = 0;
            for (size_t j = 0; j < count; j++) {
                if (out[j].name == desc->display_name) {
                    seen = 1;
                    break;
                }
            }
            if (!seen) {
                out[count].name = desc->display_name;
                out[count].loc = desc->module_name;
                out[count].is_direct = 0;
                count++;
            }
        }
    }
    return count;
}

void npl_debug_capture_backtrace(void)
{
    if (g_slice_count == 0) {
        g_captured_count = 0;
        return;
    }
    g_captured_count = collect_frames(g_captured_frames, NPL_DEBUG_MAX_FRAMES);
}

void npl_debug_print_backtrace(FILE *out)
{
    if (!out) out = stderr;
    const char *env = getenv("NPL_BACKTRACE");
    if (env && strcmp(env, "0") == 0) {
        g_captured_count = 0;
        return;
    }

    NplResolvedFrame frames[NPL_DEBUG_MAX_FRAMES];
    size_t n = 0;
    if (g_captured_count > 0) {
        n = g_captured_count;
        memcpy(frames, g_captured_frames, n * sizeof(NplResolvedFrame));
        g_captured_count = 0;
    } else {
        n = collect_frames(frames, NPL_DEBUG_MAX_FRAMES);
    }
    if (n == 0) return;

    fprintf(out, "Stack trace:\n");
    for (size_t i = 0; i < n; i++) {
        if (frames[i].loc && frames[i].loc[0]) {
            fprintf(out, "  at %s%s (%s)\n",
                    frames[i].name,
                    frames[i].is_direct ? " (direct)" : "",
                    frames[i].loc);
        } else {
            fprintf(out, "  at %s%s\n",
                    frames[i].name,
                    frames[i].is_direct ? " (direct)" : "");
        }
    }
    fflush(out);
}

NplVal npl_debug_backtrace(void)
{
    NplResolvedFrame frames[NPL_DEBUG_MAX_FRAMES];
    size_t n = collect_frames(frames, NPL_DEBUG_MAX_FRAMES);
    NplVal result = npl_nil();
    npl_gc_root(&result);
    for (size_t i = n; i > 0; i--) {
        const char *name = frames[i - 1].name;
        NplVal s = npl_string(name, (uint32_t)strlen(name));
        npl_gc_root(&s);
        result = npl_cons(s, result);
        npl_gc_unroot(&s);
    }
    npl_gc_unroot(&result);
    return result;
}


/* ---- DAP Debug Descriptor helpers ---- */

static const char *path_basename_ptr(const char *p)
{
    if (!p) return "";
    const char *base = p;
    for (const char *s = p; *s; s++) {
        if (*s == '/' || *s == '\\') base = s + 1;
    }
    return base;
}

static int parse_nonneg_int(const char *s, size_t len, int *out)
{
    if (!s || len == 0 || len >= 32) return 0;
    char buf[32];
    memcpy(buf, s, len);
    buf[len] = '\0';
    char *end = NULL;
    errno = 0;
    long val = strtol(buf, &end, 10);
    if (errno == 0 && end != buf && *end == '\0' && val >= 0 && val <= INT_MAX) {
        *out = (int)val;
        return 1;
    }
    return 0;
}

static void parse_loc_str(const char *loc, char *file_out, size_t file_cap,
                          int *line_out, int *col_out)
{
    if (file_out && file_cap > 0) file_out[0] = '\0';
    if (line_out) *line_out = 0;
    if (col_out) *col_out = 0;
    if (!loc || !loc[0]) return;
    size_t len = strlen(loc);
    const char *c2 = strrchr(loc, ':');
    int v2 = 0;
    if (!c2 || !parse_nonneg_int(c2 + 1, (size_t)((loc + len) - (c2 + 1)), &v2)) {
        if (file_out && file_cap > 0) snprintf(file_out, file_cap, "%s", loc);
        return;
    }
    const char *c1 = NULL;
    for (const char *p = c2; p > loc; p--) {
        if (p[-1] == ':') { c1 = p - 1; break; }
    }
    int v1 = 0;
    const char *file_end = c2;
    if (c1 && parse_nonneg_int(c1 + 1, (size_t)(c2 - (c1 + 1)), &v1)) {
        if (line_out) *line_out = v1;
        if (col_out) *col_out = v2;
        file_end = c1;
    } else {
        if (line_out) *line_out = v2;
    }
    size_t flen = (size_t)(file_end - loc);
    if (file_out && file_cap > 0) {
        if (flen >= file_cap) flen = file_cap - 1;
        memcpy(file_out, loc, flen);
        file_out[flen] = '\0';
    }
}

int npl_debug_resolve_pc(uintptr_t pc, NplDapFrame *out)
{
    if (!out) return 0;
    memset(out, 0, sizeof(*out));
    out->pc = pc;
    int is_direct = 0;
    const NplDebugDesc *desc = lookup_pc(pc, &is_direct);
    if (!desc || !desc->display_name) return 0;
    out->name = desc->display_name;
    out->is_direct = is_direct;
    parse_loc_str(desc->module_name, out->file, sizeof(out->file),
                  &out->line, &out->col);
    return 1;
}

int npl_debug_resolve_cps_addr(uintptr_t fn_addr, NplDapFrame *out)
{
    if (!out) return 0;
    memset(out, 0, sizeof(*out));
    out->pc = fn_addr;
    const NplDebugDesc *desc = lookup_exact_cps(fn_addr);
    if (!desc || !desc->display_name) return 0;
    out->name = desc->display_name;
    out->is_direct = 0;
    parse_loc_str(desc->module_name, out->file, sizeof(out->file),
                  &out->line, &out->col);
    return 1;
}

int npl_debug_match_source_line(const char *path, int line,
                                int *resolved_line)
{
    const char *target_base = path_basename_ptr(path);
    if (!target_base[0] || line <= 0) return 0;
    int best_line = 0;
    int best_dist = 0x7fffffff;
    size_t slice_n = __atomic_load_n(&g_slice_count, __ATOMIC_ACQUIRE);
    for (size_t s = 0; s < slice_n; s++) {
        const NplDebugDesc *arr = g_slices[s].descs;
        size_t n = g_slices[s].count;
        for (size_t i = 0; i < n; i++) {
            if (!arr[i].module_name) continue;
            char fbuf[256];
            int fline = 0, fcol = 0;
            parse_loc_str(arr[i].module_name, fbuf, sizeof(fbuf), &fline, &fcol);
            if (fline <= 0) continue;
            if (strcmp(path_basename_ptr(fbuf), target_base) != 0) continue;
            if (fline == line) {
                if (resolved_line) *resolved_line = fline;
                return 1;
            }
            /* Snap to nearest enclosing function start (fline <= line). */
            if (fline <= line && (line - fline) < best_dist) {
                best_dist = line - fline;
                best_line = fline;
            }
        }
    }
    if (best_line > 0) {
        if (resolved_line) *resolved_line = best_line;
        return 1;
    }
    return 0;
}

int npl_debug_match_function(const char *name)
{
    if (!name || !name[0]) return 0;
    size_t slice_n = __atomic_load_n(&g_slice_count, __ATOMIC_ACQUIRE);
    for (size_t s = 0; s < slice_n; s++) {
        const NplDebugDesc *arr = g_slices[s].descs;
        size_t n = g_slices[s].count;
        for (size_t i = 0; i < n; i++) {
            if (arr[i].display_name && strcmp(arr[i].display_name, name) == 0)
                return 1;
        }
    }
    return 0;
}

size_t npl_debug_capture_frames_from(NplThreadContext *ctx,
                                     uintptr_t start_fp, uintptr_t start_pc,
                                     NplDapFrame *out, size_t max_frames)
{
    size_t count = 0;
    if (!ctx || !out || max_frames == 0 || g_slice_count == 0) return 0;

    if (start_pc) {
        NplDapFrame top;
        if (npl_debug_resolve_pc(start_pc, &top)) {
            top.fp = start_fp;
            out[count++] = top;
        }
    }

    uintptr_t stack_bottom = ctx->stack_bottom;
    void **fp = (void **)start_fp;
    for (int step = 0; step < 256 && fp && count < max_frames; step++) {
        uintptr_t fp_addr = (uintptr_t)fp;
        if ((fp_addr & (sizeof(void *) - 1)) != 0) break;
        if (stack_bottom && fp_addr >= stack_bottom) break;
        void **next_fp = (void **)fp[0];
        uintptr_t ret_pc = (uintptr_t)fp[1];
        if (ret_pc) {
            NplDapFrame f;
            if (npl_debug_resolve_pc(ret_pc, &f)) {
                f.fp = fp_addr;
                if (count == 0 || out[count - 1].name != f.name) {
                    out[count++] = f;
                }
            }
        }
        uintptr_t next_addr = (uintptr_t)next_fp;
        if (!next_fp || next_addr <= fp_addr || (next_addr - fp_addr) > (1u << 20))
            break;
        fp = next_fp;
    }

    NplTailContext *tc = ctx->tail_context;
    for (; tc && count < max_frames; tc = tc->previous) {
        uintptr_t fn_addr = (uintptr_t)tc->function;
        NplDapFrame f;
        if (npl_debug_resolve_cps_addr(fn_addr, &f)) {
            int seen = 0;
            for (size_t j = 0; j < count; j++) {
                if (out[j].name == f.name) { seen = 1; break; }
            }
            if (!seen) out[count++] = f;
        }
    }
    return count;
}
