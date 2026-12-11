/*
 * dap-inspect.c — DAP thread, stackTrace, scopes, variables, and evaluate
 * inspection handlers.
 */
#define _POSIX_C_SOURCE 200809L
#include "dap.h"
#include "dap-json.h"
#include "thread.h"
#include "thread-sched.h"
#include <stdio.h>
#include <string.h>

enum {
    DAP_INSPECT_MAX_FRAMES = 64,
    DAP_INSPECT_MAX_VTHREADS = 256
};

static const char *inspect_base_name(const char *p)
{
    if (!p) return "";
    const char *b = p;
    for (const char *s = p; *s; s++) {
        if (*s == '/' || *s == '\\') b = s + 1;
    }
    return b;
}

typedef struct {
    DapStrBuf *sb;
    int first;
} ThreadListCtx;

static void append_os_thread_cb(NplThreadContext *ctx, void *data)
{
    ThreadListCtx *tc = (ThreadListCtx *)data;
    if (!tc->first) dap_sb_char(tc->sb, ',');
    tc->first = 0;
    char name[64];
    snprintf(name, sizeof(name), "os-thread-%llu%s",
             (unsigned long long)ctx->id,
             ctx->dap_parked ? " (paused)" : "");
    dap_sb_cstr(tc->sb, "{\"id\":");
    dap_sb_u64(tc->sb, ctx->id);
    dap_sb_cstr(tc->sb, ",\"name\":");
    dap_sb_json_str(tc->sb, name);
    dap_sb_char(tc->sb, '}');
}

typedef struct {
    uint64_t target_id;
    NplThreadContext *found;
} FindThreadCtx;

static void find_thread_cb(NplThreadContext *ctx, void *data)
{
    FindThreadCtx *fc = (FindThreadCtx *)data;
    if (ctx->id == fc->target_id) fc->found = ctx;
}

NplThreadContext *npl_dap_find_os_thread(uint64_t id)
{
    FindThreadCtx fc = { id, NULL };
    npl_thread_foreach(find_thread_cb, &fc);
    return fc.found;
}

void npl_dap_handle_threads(int64_t seq)
{
    DapStrBuf sb;
    dap_sb_init(&sb);
    dap_sb_cstr(&sb, "{\"threads\":[");
    ThreadListCtx tc = { &sb, 1 };
    npl_thread_foreach(append_os_thread_cb, &tc);
    NplDapVtInfo vts[DAP_INSPECT_MAX_VTHREADS];
    size_t vcount = npl_vthread_snapshot_all(vts, DAP_INSPECT_MAX_VTHREADS);
    for (size_t i = 0; i < vcount; i++) {
        if (!tc.first) dap_sb_char(&sb, ',');
        tc.first = 0;
        char label[192];
        snprintf(label, sizeof(label), "vt:%s (state=%d)",
                 vts[i].name, vts[i].state);
        dap_sb_cstr(&sb, "{\"id\":");
        dap_sb_u64(&sb, vts[i].id);
        dap_sb_cstr(&sb, ",\"name\":");
        dap_sb_json_str(&sb, label);
        dap_sb_char(&sb, '}');
    }
    dap_sb_cstr(&sb, "]}");
    npl_dap_send_response(seq, "threads", 1, sb.data, NULL);
    dap_sb_free(&sb);
}

static void append_dap_frame_json(DapStrBuf *sb, int64_t fid,
                                  const NplDapFrame *f)
{
    dap_sb_cstr(sb, "{\"id\":");
    dap_sb_i64(sb, fid);
    dap_sb_cstr(sb, ",\"name\":");
    dap_sb_json_str(sb, f->name ? f->name : "<unknown>");
    if (f->file[0]) {
        dap_sb_cstr(sb, ",\"source\":{\"name\":");
        dap_sb_json_str(sb, inspect_base_name(f->file));
        dap_sb_cstr(sb, ",\"path\":");
        dap_sb_json_str(sb, f->file);
        dap_sb_char(sb, '}');
    }
    dap_sb_cstr(sb, ",\"line\":");
    dap_sb_i64(sb, f->line > 0 ? f->line : 1);
    dap_sb_cstr(sb, ",\"column\":");
    dap_sb_i64(sb, f->col > 0 ? f->col : 1);
    dap_sb_char(sb, '}');
}

void npl_dap_handle_stack_trace(int64_t seq, const DapJson *args)
{
    uint64_t tid = (uint64_t)dap_json_i64(dap_json_get(args, "threadId"), 0);
    NplDapFrame frames[DAP_INSPECT_MAX_FRAMES];
    size_t count = 0;
    NplThreadContext *ctx = npl_dap_find_os_thread(tid);
    if (ctx) {
        count = npl_debug_capture_frames_from(
            ctx, ctx->dap_saved_fp, ctx->dap_saved_pc,
            frames, DAP_INSPECT_MAX_FRAMES);
    } else {
        NplDapVtInfo vts[DAP_INSPECT_MAX_VTHREADS];
        size_t vcount = npl_vthread_snapshot_all(vts, DAP_INSPECT_MAX_VTHREADS);
        for (size_t i = 0; i < vcount; i++) {
            if (vts[i].id == tid) {
                if (vts[i].cont_fn &&
                    npl_debug_resolve_cps_addr(vts[i].cont_fn, &frames[count]))
                    count++;
                if (vts[i].thunk_fn && count < DAP_INSPECT_MAX_FRAMES &&
                    npl_debug_resolve_cps_addr(vts[i].thunk_fn, &frames[count]))
                    count++;
                break;
            }
        }
    }

    DapStrBuf sb;
    dap_sb_init(&sb);
    dap_sb_cstr(&sb, "{\"stackFrames\":[");
    for (size_t i = 0; i < count; i++) {
        if (i > 0) dap_sb_char(&sb, ',');
        int64_t fid = (int64_t)((tid << 16) | (i & 0xffffu));
        append_dap_frame_json(&sb, fid, &frames[i]);
    }
    dap_sb_cstr(&sb, "],\"totalFrames\":");
    dap_sb_u64(&sb, count);
    dap_sb_char(&sb, '}');
    npl_dap_send_response(seq, "stackTrace", 1, sb.data, NULL);
    dap_sb_free(&sb);
}

void npl_dap_handle_scopes(int64_t seq, const DapJson *args)
{
    int64_t fid = dap_json_i64(dap_json_get(args, "frameId"), 0);
    int64_t runtime_ref = (fid & ~0xffffLL) | 1;
    int64_t gc_ref = (fid & ~0xffffLL) | 2;
    DapStrBuf sb;
    dap_sb_init(&sb);
    dap_sb_cstr(&sb, "{\"scopes\":[");
    dap_sb_cstr(&sb, "{\"name\":\"Thread & Frame\",\"variablesReference\":");
    dap_sb_i64(&sb, runtime_ref);
    dap_sb_cstr(&sb, ",\"expensive\":false},");
    dap_sb_cstr(&sb, "{\"name\":\"Runtime & GC\",\"variablesReference\":");
    dap_sb_i64(&sb, gc_ref);
    dap_sb_cstr(&sb, ",\"expensive\":false}]}");
    npl_dap_send_response(seq, "scopes", 1, sb.data, NULL);
    dap_sb_free(&sb);
}

static void append_var(DapStrBuf *sb, int first, const char *name,
                       const char *val, const char *type)
{
    if (!first) dap_sb_char(sb, ',');
    dap_sb_cstr(sb, "{\"name\":");
    dap_sb_json_str(sb, name);
    dap_sb_cstr(sb, ",\"value\":");
    dap_sb_json_str(sb, val);
    if (type) {
        dap_sb_cstr(sb, ",\"type\":");
        dap_sb_json_str(sb, type);
    }
    dap_sb_cstr(sb, ",\"variablesReference\":0}");
}

void npl_dap_handle_variables(int64_t seq, const DapJson *args)
{
    int64_t vref = dap_json_i64(dap_json_get(args, "variablesReference"), 0);
    uint64_t tid = (uint64_t)(vref >> 16);
    int kind = (int)(vref & 0xffff);
    DapStrBuf sb;
    dap_sb_init(&sb);
    dap_sb_cstr(&sb, "{\"variables\":[");
    if (kind == 1) {
        NplThreadContext *ctx = npl_dap_find_os_thread(tid);
        if (ctx) {
            char buf[64];
            snprintf(buf, sizeof(buf), "%llu", (unsigned long long)ctx->id);
            append_var(&sb, 1, "thread_id", buf, "uint64");
            snprintf(buf, sizeof(buf), "0x%llx", (unsigned long long)ctx->dap_saved_fp);
            append_var(&sb, 0, "fp", buf, "uintptr");
            snprintf(buf, sizeof(buf), "0x%llx", (unsigned long long)ctx->dap_saved_pc);
            append_var(&sb, 0, "pc", buf, "uintptr");
            snprintf(buf, sizeof(buf), "%d", ctx->root_count);
            append_var(&sb, 0, "gc_roots", buf, "int");
        }
    } else if (kind == 2) {
        char buf[64];
        snprintf(buf, sizeof(buf), "%zu", npl_gc_allocated());
        append_var(&sb, 1, "gc_allocated_bytes", buf, "size_t");
        snprintf(buf, sizeof(buf), "%zu", npl_gc_live_objects());
        append_var(&sb, 0, "gc_live_objects", buf, "size_t");
        snprintf(buf, sizeof(buf), "%zu", npl_gc_collections());
        append_var(&sb, 0, "gc_collections", buf, "size_t");
        snprintf(buf, sizeof(buf), "%zu", npl_gc_minor_collections());
        append_var(&sb, 0, "gc_minor_collections", buf, "size_t");
    }
    dap_sb_cstr(&sb, "]}");
    npl_dap_send_response(seq, "variables", 1, sb.data, NULL);
    dap_sb_free(&sb);
}

void npl_dap_handle_evaluate(int64_t seq, const DapJson *args)
{
    const char *expr = dap_json_str(dap_json_get(args, "expression"));
    char result[256];
    if (!expr) expr = "";
    if (strcmp(expr, "gc") == 0) {
        snprintf(result, sizeof(result),
                 "allocated=%zu live=%zu minor=%zu full=%zu",
                 npl_gc_allocated(), npl_gc_live_objects(),
                 npl_gc_minor_collections(), npl_gc_collections());
    } else if (strcmp(expr, "threads") == 0) {
        NplDapVtInfo vts[DAP_INSPECT_MAX_VTHREADS];
        size_t vc = npl_vthread_snapshot_all(vts, DAP_INSPECT_MAX_VTHREADS);
        snprintf(result, sizeof(result), "os_threads=%d vthreads=%zu",
                 npl_thread_count(), vc);
    } else {
        npl_dap_send_response(seq, "evaluate", 0, NULL,
                              "Unknown inspection expression. Available: gc, threads");
        return;
    }
    DapStrBuf sb;
    dap_sb_init(&sb);
    dap_sb_cstr(&sb, "{\"result\":");
    dap_sb_json_str(&sb, result);
    dap_sb_cstr(&sb, ",\"variablesReference\":0}");
    npl_dap_send_response(seq, "evaluate", 1, sb.data, NULL);
    dap_sb_free(&sb);
}
