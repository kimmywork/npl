/*
 * dap.c — In-process zero-privilege Debug Adapter Protocol (DAP) server.
 *
 * Activated only when NPL_DAP_PORT or NPL_DAP_STDIO is set at runtime init.
 * Runs a dedicated non-mutator pthread that communicates over Content-Length
 * framed JSON and coordinates with mutators via the safepoint slow path.
 */
#ifdef _WIN32
#include "dap.h"
#include "dap-json.h"
#include "thread.h"
#include <stddef.h>

void npl_dap_init(void) {}
void npl_dap_shutdown(void) {}
int npl_dap_active(void) { return 0; }
int npl_dap_stop_needed(void) { return 0; }
void npl_dap_safepoint_hook(struct NplThreadContext *ctx,
                            uintptr_t fp, uintptr_t ret_pc)
{ (void)ctx; (void)fp; (void)ret_pc; }
void npl_dap_on_exception(const char *message, NplVal err)
{ (void)message; (void)err; }
void npl_dap_wait_configuration_if_needed(void) {}
void npl_dap_send_response(int64_t req_seq, const char *cmd, int success,
                           const char *body_json, const char *err_msg)
{ (void)req_seq; (void)cmd; (void)success; (void)body_json; (void)err_msg; }
#else
#ifdef __APPLE__
#define _DARWIN_C_SOURCE
#endif
#define _POSIX_C_SOURCE 200809L
#include "dap.h"
#include "dap-json.h"
#include "diag.h"
#include "thread.h"
#include "thread-sched.h"
#include <arpa/inet.h>
#include <errno.h>
#include <limits.h>
#include <netinet/in.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>
void npl_coordinator_refresh_stop_flag_internal(void);
enum {
    DAP_MAX_BPS = 256,
    DAP_MAX_FBPS = 128,
    DAP_MAX_FRAMES = 64,
    DAP_MAX_VTHREADS = 256
};
typedef struct {
    char file_base[256];
    int line;
    int verified;
} DapSourceBp;
typedef struct {
    char name[256];
    int verified;
} DapFuncBp;
static pthread_mutex_t g_dap_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_mutex_t g_dap_write_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t g_dap_resume_cond = PTHREAD_COND_INITIALIZER;
static pthread_cond_t g_dap_config_cond = PTHREAD_COND_INITIALIZER;
static int g_dap_active = 0;
static int g_dap_stop_needed = 0;
static int g_dap_wait_config = 0;
static int g_dap_configured = 0;
static int g_dap_stop_on_entry = 0;
static int g_dap_world_paused = 0;
static int g_dap_pause_requested = 0;
static int g_dap_exc_uncaught = 0;
static int g_dap_exc_all = 0;
static int g_dap_stop_pipe[2] = {-1, -1};
static int g_dap_out_fd = -1;
static int g_dap_listen_fd = -1;
static int64_t g_dap_seq = 1;
static pthread_t g_dap_thread;
static int g_dap_thread_started = 0;
static DapSourceBp g_bps[DAP_MAX_BPS];
static size_t g_bp_count = 0;
static DapFuncBp g_fbps[DAP_MAX_FBPS];
static size_t g_fbp_count = 0;
static uint64_t g_stopped_thread_id = 0;
static const char *base_name(const char *p)
{
    if (!p) return "";
    const char *b = p;
    for (const char *s = p; *s; s++) {
        if (*s == '/' || *s == '\\') b = s + 1;
    }
    return b;
}

static void update_stop_needed_locked(void)
{
    int any_stepping = 0;
    /* Stepping is tracked via g_dap_pause_requested / g_dap_world_paused /
     * g_dap_stop_on_entry / breakpoints / g_dap_any_step. */
    (void)any_stepping;
    int need = g_dap_world_paused || g_dap_pause_requested ||
               g_dap_stop_on_entry || g_bp_count > 0 || g_fbp_count > 0;
    /* Also keep stop needed if any thread is stepping: checked via flag. */
    __atomic_store_n(&g_dap_stop_needed, need ? 1 : 0, __ATOMIC_RELEASE);
}

static void check_step_flag_visitor(NplThreadContext *ctx, void *data)
{
    int *any = (int *)data;
    if (ctx->dap_step_mode != 0) *any = 1;
}

static void refresh_stop_flag_full(void)
{
    int step = 0;
    npl_thread_foreach(check_step_flag_visitor, &step);
    pthread_mutex_lock(&g_dap_lock);
    int need = g_dap_world_paused || g_dap_pause_requested ||
               g_dap_stop_on_entry || g_bp_count > 0 ||
               g_fbp_count > 0 || step;
    __atomic_store_n(&g_dap_stop_needed, need ? 1 : 0, __ATOMIC_RELEASE);
    pthread_mutex_unlock(&g_dap_lock);
    npl_coordinator_refresh_stop_flag_internal();
}

int npl_dap_active(void)
{
    return __atomic_load_n(&g_dap_active, __ATOMIC_RELAXED);
}

int npl_dap_stop_needed(void)
{
    return __atomic_load_n(&g_dap_stop_needed, __ATOMIC_RELAXED);
}

static void send_json(const char *json, size_t len)
{
    if (g_dap_out_fd >= 0) (void)dap_io_write_frame(g_dap_out_fd, g_dap_stop_pipe[0],
                                                     g_dap_listen_fd >= 0, json, len);
}

static void send_event(const char *event_name, const char *body_json)
{
    pthread_mutex_lock(&g_dap_write_lock);
    DapStrBuf sb;
    dap_sb_init(&sb);
    dap_sb_cstr(&sb, "{\"seq\":");
    dap_sb_i64(&sb, g_dap_seq++);
    dap_sb_cstr(&sb, ",\"type\":\"event\",\"event\":");
    dap_sb_json_str(&sb, event_name);
    if (body_json) {
        dap_sb_cstr(&sb, ",\"body\":");
        dap_sb_cstr(&sb, body_json);
    }
    dap_sb_char(&sb, '}');
    send_json(sb.data, sb.len);
    pthread_mutex_unlock(&g_dap_write_lock);
    dap_sb_free(&sb);
}

void npl_dap_send_response(int64_t req_seq, const char *cmd, int success,
                          const char *body_json, const char *err_msg)
{
    pthread_mutex_lock(&g_dap_write_lock);
    DapStrBuf sb;
    dap_sb_init(&sb);
    dap_sb_cstr(&sb, "{\"seq\":");
    dap_sb_i64(&sb, g_dap_seq++);
    dap_sb_cstr(&sb, ",\"type\":\"response\",\"request_seq\":");
    dap_sb_i64(&sb, req_seq);
    dap_sb_cstr(&sb, ",\"command\":");
    dap_sb_json_str(&sb, cmd);
    dap_sb_cstr(&sb, ",\"success\":");
    dap_sb_cstr(&sb, success ? "true" : "false");
    if (!success && err_msg) {
        dap_sb_cstr(&sb, ",\"message\":");
        dap_sb_json_str(&sb, err_msg);
    }
    if (body_json) {
        dap_sb_cstr(&sb, ",\"body\":");
        dap_sb_cstr(&sb, body_json);
    }
    dap_sb_char(&sb, '}');
    send_json(sb.data, sb.len);
    pthread_mutex_unlock(&g_dap_write_lock);
    dap_sb_free(&sb);
}

static void emit_stopped_event(const char *reason, uint64_t tid,
                               const char *desc)
{
    DapStrBuf sb;
    dap_sb_init(&sb);
    dap_sb_cstr(&sb, "{\"reason\":");
    dap_sb_json_str(&sb, reason);
    dap_sb_cstr(&sb, ",\"threadId\":");
    dap_sb_u64(&sb, tid);
    dap_sb_cstr(&sb, ",\"allThreadsStopped\":true");
    if (desc && desc[0]) {
        dap_sb_cstr(&sb, ",\"description\":");
        dap_sb_json_str(&sb, desc);
    }
    dap_sb_char(&sb, '}');
    send_event("stopped", sb.data);
    dap_sb_free(&sb);
}

/* ---- Safepoint & exception hooks ---- */
static int match_bp_locked(const NplDapFrame *f)
{
    if (!f || !f->name) return 0;
    for (size_t i = 0; i < g_bp_count; i++) {
        if (g_bps[i].line == f->line &&
            strcmp(g_bps[i].file_base, base_name(f->file)) == 0) {
            return 1;
        }
    }
    for (size_t i = 0; i < g_fbp_count; i++) {
        if (strcmp(g_fbps[i].name, f->name) == 0) return 1;
    }
    return 0;
}

static void park_mutator_and_unlock(NplThreadContext *ctx, uintptr_t fp,
                                    uintptr_t ret_pc)
{
    ctx->dap_saved_fp = fp;
    ctx->dap_saved_pc = ret_pc;
    ctx->dap_parked = 1;
    pthread_mutex_unlock(&g_dap_lock);
    npl_gc_block_begin();
    pthread_mutex_lock(&g_dap_lock);
    while (g_dap_world_paused && g_dap_active)
        pthread_cond_wait(&g_dap_resume_cond, &g_dap_lock);
    ctx->dap_parked = 0;
    pthread_mutex_unlock(&g_dap_lock);
    npl_gc_block_end();
}

void npl_dap_safepoint_hook(NplThreadContext *ctx,
                            uintptr_t fp, uintptr_t ret_pc)
{
    if (!__atomic_load_n(&g_dap_active, __ATOMIC_ACQUIRE) || !ctx) return;
    uintptr_t caller_fp = 0;
    if (fp && ((fp & (sizeof(void *) - 1)) == 0)) {
        caller_fp = ((uintptr_t *)fp)[0];
    }
    NplDapFrame top;
    int has_top = npl_debug_resolve_pc(ret_pc, &top);
    pthread_mutex_lock(&g_dap_lock);
    if (!g_dap_active) {
        pthread_mutex_unlock(&g_dap_lock);
        return;
    }

    if (g_dap_world_paused) {
        park_mutator_and_unlock(ctx, caller_fp ? caller_fp : fp, ret_pc);
        return;
    }

    const char *reason = NULL;
    if (g_dap_stop_on_entry) {
        g_dap_stop_on_entry = 0;
        reason = "entry";
    } else if (g_dap_pause_requested) {
        g_dap_pause_requested = 0;
        reason = "pause";
    } else if (ctx->dap_step_mode != 0) {
        const char *cur_name = has_top ? top.name : NULL;
        int moved = (ret_pc != ctx->dap_step_pc) ||
                    (cur_name && cur_name != ctx->dap_step_loc);
        if (ctx->dap_step_mode == 1 && moved) {
            reason = "step";
        } else if (ctx->dap_step_mode == 2 && moved &&
                   caller_fp >= ctx->dap_step_fp) {
            reason = "step";
        } else if (ctx->dap_step_mode == 3 && caller_fp > ctx->dap_step_fp) {
            reason = "step";
        }
        if (reason) ctx->dap_step_mode = 0;
    }

    if (!reason && has_top && match_bp_locked(&top)) {
        if (ctx->dap_last_bp_fp != caller_fp ||
            ctx->dap_last_bp_loc != top.name) {
            ctx->dap_last_bp_fp = caller_fp;
            ctx->dap_last_bp_loc = top.name;
            reason = "breakpoint";
        }
    } else if (has_top && ctx->dap_last_bp_loc &&
               (ctx->dap_last_bp_fp != caller_fp ||
                ctx->dap_last_bp_loc != top.name)) {
        ctx->dap_last_bp_fp = 0;
        ctx->dap_last_bp_loc = NULL;
    }

    if (reason) {
        g_dap_world_paused = 1;
        g_stopped_thread_id = ctx->id;
        update_stop_needed_locked();
        emit_stopped_event(reason, ctx->id, NULL);
        pthread_mutex_unlock(&g_dap_lock);
        npl_coordinator_refresh_stop_flag_internal();
        pthread_mutex_lock(&g_dap_lock);
        park_mutator_and_unlock(ctx, caller_fp ? caller_fp : fp, ret_pc);
        return;
    }

    pthread_mutex_unlock(&g_dap_lock);
}

void npl_dap_on_exception(const char *message, NplVal err)
{
    (void)err;
    if (!__atomic_load_n(&g_dap_active, __ATOMIC_ACQUIRE)) return;
    pthread_mutex_lock(&g_dap_lock);
    int should_stop = (strcmp(message, "uncaught") == 0 && g_dap_exc_uncaught) ||
                      g_dap_exc_all;
    if (!should_stop) {
        pthread_mutex_unlock(&g_dap_lock);
        return;
    }
    NplThreadContext *ctx = npl_current_context();
    uint64_t tid = ctx ? ctx->id : 1;
    g_dap_world_paused = 1;
    g_stopped_thread_id = tid;
    if (ctx) {
        ctx->dap_saved_fp = (uintptr_t)__builtin_frame_address(0);
        ctx->dap_saved_pc = (uintptr_t)__builtin_return_address(0);
        ctx->dap_parked = 1;
    }
    update_stop_needed_locked();
    emit_stopped_event("exception", tid, message);
    pthread_mutex_unlock(&g_dap_lock);
    npl_gc_block_begin();
    pthread_mutex_lock(&g_dap_lock);
    while (g_dap_world_paused && g_dap_active)
        pthread_cond_wait(&g_dap_resume_cond, &g_dap_lock);
    if (ctx) ctx->dap_parked = 0;
    pthread_mutex_unlock(&g_dap_lock);
    npl_gc_block_end();
}

void npl_dap_wait_configuration_if_needed(void)
{
    if (!__atomic_load_n(&g_dap_active, __ATOMIC_ACQUIRE)) return;
    npl_gc_block_begin();
    pthread_mutex_lock(&g_dap_lock);
    while (g_dap_wait_config && !g_dap_configured && g_dap_active)
        pthread_cond_wait(&g_dap_config_cond, &g_dap_lock);
    pthread_mutex_unlock(&g_dap_lock);
    npl_gc_block_end();
}

/* ---- DAP request handlers ---- */
static void handle_set_breakpoints(int64_t seq, const DapJson *args)
{
    const DapJson *source = dap_json_get(args, "source");
    const char *path = dap_json_str(dap_json_get(source, "path"));
    if (!path) path = dap_json_str(dap_json_get(source, "name"));
    const char *base = base_name(path);
    const DapJson *bps = dap_json_get(args, "breakpoints");
    pthread_mutex_lock(&g_dap_lock);
    /* Remove existing breakpoints for this file. */
    size_t keep = 0;
    for (size_t i = 0; i < g_bp_count; i++) {
        if (strcmp(g_bps[i].file_base, base) != 0)
            g_bps[keep++] = g_bps[i];
    }
    g_bp_count = keep;
    DapStrBuf sb;
    dap_sb_init(&sb);
    dap_sb_cstr(&sb, "{\"breakpoints\":[");
    if (bps && bps->kind == DAP_JSON_ARRAY) {
        for (size_t i = 0; i < bps->count; i++) {
            int line = (int)dap_json_i64(dap_json_get(bps->items[i], "line"), 0);
            int resolved = line;
            int verified = npl_debug_match_source_line(base, line, &resolved);
            if (verified && g_bp_count < DAP_MAX_BPS) {
                snprintf(g_bps[g_bp_count].file_base,
                         sizeof(g_bps[g_bp_count].file_base), "%s", base);
                g_bps[g_bp_count].line = resolved;
                g_bps[g_bp_count].verified = 1;
                g_bp_count++;
            }
            if (i > 0) dap_sb_char(&sb, ',');
            dap_sb_cstr(&sb, "{\"verified\":");
            dap_sb_cstr(&sb, verified ? "true" : "false");
            dap_sb_cstr(&sb, ",\"line\":");
            dap_sb_i64(&sb, resolved);
            dap_sb_char(&sb, '}');
        }
    }
    dap_sb_cstr(&sb, "]}");
    update_stop_needed_locked();
    pthread_mutex_unlock(&g_dap_lock);
    npl_coordinator_refresh_stop_flag_internal();
    npl_dap_send_response(seq, "setBreakpoints", 1, sb.data, NULL);
    dap_sb_free(&sb);
}

static void handle_set_func_breakpoints(int64_t seq, const DapJson *args)
{
    const DapJson *bps = dap_json_get(args, "breakpoints");
    pthread_mutex_lock(&g_dap_lock);
    g_fbp_count = 0;
    DapStrBuf sb;
    dap_sb_init(&sb);
    dap_sb_cstr(&sb, "{\"breakpoints\":[");
    if (bps && bps->kind == DAP_JSON_ARRAY) {
        for (size_t i = 0; i < bps->count; i++) {
            const char *name = dap_json_str(dap_json_get(bps->items[i], "name"));
            int verified = name ? npl_debug_match_function(name) : 0;
            if (verified && g_fbp_count < DAP_MAX_FBPS) {
                snprintf(g_fbps[g_fbp_count].name,
                         sizeof(g_fbps[g_fbp_count].name), "%s", name);
                g_fbps[g_fbp_count].verified = 1;
                g_fbp_count++;
            }
            if (i > 0) dap_sb_char(&sb, ',');
            dap_sb_cstr(&sb, "{\"verified\":");
            dap_sb_cstr(&sb, verified ? "true" : "false");
            dap_sb_char(&sb, '}');
        }
    }
    dap_sb_cstr(&sb, "]}");
    update_stop_needed_locked();
    pthread_mutex_unlock(&g_dap_lock);
    npl_coordinator_refresh_stop_flag_internal();
    npl_dap_send_response(seq, "setFunctionBreakpoints", 1, sb.data, NULL);
    dap_sb_free(&sb);
}

static void resume_world_with_step(uint64_t tid, int step_mode)
{
    NplThreadContext *ctx = npl_dap_find_os_thread(tid);
    pthread_mutex_lock(&g_dap_lock);
    if (ctx && step_mode != 0) {
        NplDapFrame top;
        int has_top = npl_debug_resolve_pc(ctx->dap_saved_pc, &top);
        ctx->dap_step_mode = step_mode;
        ctx->dap_step_fp = ctx->dap_saved_fp;
        ctx->dap_step_pc = ctx->dap_saved_pc;
        ctx->dap_step_loc = has_top ? top.name : NULL;
    } else if (ctx) {
        ctx->dap_step_mode = 0;
    }
    g_dap_world_paused = 0;
    g_dap_pause_requested = 0;
    pthread_cond_broadcast(&g_dap_resume_cond);
    pthread_mutex_unlock(&g_dap_lock);
    refresh_stop_flag_full();
}

static void dispatch_message(const DapJson *msg)
{
    const char *type = dap_json_str(dap_json_get(msg, "type"));
    if (!type || strcmp(type, "request") != 0) return;
    int64_t seq = dap_json_i64(dap_json_get(msg, "seq"), 0);
    const char *cmd = dap_json_str(dap_json_get(msg, "command"));
    const DapJson *args = dap_json_get(msg, "arguments");
    if (!cmd) return;
    if (strcmp(cmd, "initialize") == 0) {
        npl_dap_send_response(seq, cmd, 1,
            "{\"supportsConfigurationDoneRequest\":true,"
            "\"supportsFunctionBreakpoints\":true,"
            "\"supportsPauseRequest\":true,"
            "\"supportsTerminateRequest\":true,"
            "\"supportsEvaluateForHovers\":true,"
            "\"exceptionBreakpointFilters\":["
            "{\"filter\":\"uncaught\",\"label\":\"Uncaught Exceptions\",\"default\":false},"
            "{\"filter\":\"all\",\"label\":\"All Exceptions\",\"default\":false}]}",
            NULL);
        send_event("initialized", NULL);
    } else if (strcmp(cmd, "launch") == 0 || strcmp(cmd, "attach") == 0) {
        int stop_entry = dap_json_bool(dap_json_get(args, "stopOnEntry"), 0);
        pthread_mutex_lock(&g_dap_lock);
        if (stop_entry) g_dap_stop_on_entry = 1;
        update_stop_needed_locked();
        pthread_mutex_unlock(&g_dap_lock);
        npl_coordinator_refresh_stop_flag_internal();
        npl_dap_send_response(seq, cmd, 1, NULL, NULL);
    } else if (strcmp(cmd, "configurationDone") == 0) {
        npl_dap_send_response(seq, cmd, 1, NULL, NULL);
        pthread_mutex_lock(&g_dap_lock);
        g_dap_configured = 1;
        pthread_cond_broadcast(&g_dap_config_cond);
        pthread_mutex_unlock(&g_dap_lock);
    } else if (strcmp(cmd, "setBreakpoints") == 0) {
        handle_set_breakpoints(seq, args);
    } else if (strcmp(cmd, "setFunctionBreakpoints") == 0) {
        handle_set_func_breakpoints(seq, args);
    } else if (strcmp(cmd, "setExceptionBreakpoints") == 0) {
        const DapJson *filters = dap_json_get(args, "filters");
        pthread_mutex_lock(&g_dap_lock);
        g_dap_exc_uncaught = 0;
        g_dap_exc_all = 0;
        if (filters && filters->kind == DAP_JSON_ARRAY) {
            for (size_t i = 0; i < filters->count; i++) {
                const char *f = dap_json_str(filters->items[i]);
                if (f && strcmp(f, "uncaught") == 0) g_dap_exc_uncaught = 1;
                if (f && strcmp(f, "all") == 0) g_dap_exc_all = 1;
            }
        }
        pthread_mutex_unlock(&g_dap_lock);
        npl_dap_send_response(seq, cmd, 1, NULL, NULL);
    } else if (strcmp(cmd, "threads") == 0) {
        npl_dap_handle_threads(seq);
    } else if (strcmp(cmd, "stackTrace") == 0) {
        npl_dap_handle_stack_trace(seq, args);
    } else if (strcmp(cmd, "scopes") == 0) {
        npl_dap_handle_scopes(seq, args);
    } else if (strcmp(cmd, "variables") == 0) {
        npl_dap_handle_variables(seq, args);
    } else if (strcmp(cmd, "evaluate") == 0) {
        npl_dap_handle_evaluate(seq, args);
    } else if (strcmp(cmd, "pause") == 0) {
        pthread_mutex_lock(&g_dap_lock);
        g_dap_pause_requested = 1;
        update_stop_needed_locked();
        pthread_mutex_unlock(&g_dap_lock);
        npl_coordinator_refresh_stop_flag_internal();
        npl_dap_send_response(seq, cmd, 1, NULL, NULL);
    } else if (strcmp(cmd, "continue") == 0) {
        uint64_t tid = (uint64_t)dap_json_i64(dap_json_get(args, "threadId"), 0);
        npl_dap_send_response(seq, cmd, 1, "{\"allThreadsContinued\":true}", NULL);
        resume_world_with_step(tid, 0);
    } else if (strcmp(cmd, "next") == 0 || strcmp(cmd, "stepIn") == 0 ||
               strcmp(cmd, "stepOut") == 0) {
        uint64_t tid = (uint64_t)dap_json_i64(dap_json_get(args, "threadId"), 0);
        int mode = strcmp(cmd, "next") == 0 ? 2 : strcmp(cmd, "stepIn") == 0 ? 1 : 3;
        npl_dap_send_response(seq, cmd, 1, NULL, NULL);
        resume_world_with_step(tid, mode);
    } else if (strcmp(cmd, "disconnect") == 0 || strcmp(cmd, "terminate") == 0) {
        npl_dap_send_response(seq, cmd, 1, NULL, NULL);
        pthread_mutex_lock(&g_dap_lock);
        __atomic_store_n(&g_dap_active, 0, __ATOMIC_RELEASE);
        g_dap_world_paused = 0;
        g_dap_pause_requested = 0;
        g_dap_configured = 1;
        g_bp_count = 0;
        g_fbp_count = 0;
        __atomic_store_n(&g_dap_stop_needed, 0, __ATOMIC_RELEASE);
        pthread_cond_broadcast(&g_dap_resume_cond);
        pthread_cond_broadcast(&g_dap_config_cond);
        pthread_mutex_unlock(&g_dap_lock);
        npl_coordinator_refresh_stop_flag_internal();
        if (strcmp(cmd, "terminate") == 0) _exit(0);
    } else {
        npl_dap_send_response(seq, cmd, 0, NULL, "unsupported DAP command");
    }
}

static void *dap_server_thread(void *arg)
{
    (void)arg;
    int input = g_dap_listen_fd >= 0 ? -1 : STDIN_FILENO;
    if (g_dap_listen_fd >= 0) {
        if (!dap_io_readable(g_dap_listen_fd, g_dap_stop_pipe[0])) goto done;
        do { input = accept(g_dap_listen_fd, NULL, NULL); } while (input < 0 && errno == EINTR);
        if (input < 0) goto done;
#ifdef SO_NOSIGPIPE
        int opt = 1;
        if (setsockopt(input, SOL_SOCKET, SO_NOSIGPIPE, &opt, sizeof(opt))) goto done;
#endif
    }
    pthread_mutex_lock(&g_dap_write_lock);
    g_dap_out_fd = g_dap_listen_fd >= 0 ? input : STDOUT_FILENO;
    pthread_mutex_unlock(&g_dap_write_lock);
    while (__atomic_load_n(&g_dap_active, __ATOMIC_RELAXED)) {
        char *body = NULL;
        size_t len = 0;
        if (dap_io_read_frame(input, g_dap_stop_pipe[0], &body, &len) != 0) break;
        DapJson *msg = dap_json_parse(body, len);
        free(body);
        if (msg) {
            dispatch_message(msg);
            dap_json_free(msg);
        }
    }
done:
    pthread_mutex_lock(&g_dap_write_lock);
    g_dap_out_fd = -1;
    if (g_dap_listen_fd >= 0 && input >= 0) close(input);
    pthread_mutex_unlock(&g_dap_write_lock);
    pthread_mutex_lock(&g_dap_lock);
    __atomic_store_n(&g_dap_active, 0, __ATOMIC_RELEASE);
    g_dap_world_paused = 0;
    g_dap_configured = 1;
    __atomic_store_n(&g_dap_stop_needed, 0, __ATOMIC_RELEASE);
    pthread_cond_broadcast(&g_dap_resume_cond);
    pthread_cond_broadcast(&g_dap_config_cond);
    pthread_mutex_unlock(&g_dap_lock);
    return NULL;
}

void npl_dap_init(void)
{
    const char *port_env = getenv("NPL_DAP_PORT");
    const char *stdio_env = getenv("NPL_DAP_STDIO");
    const char *wait_env = getenv("NPL_DAP_WAIT");
    int use_stdio = stdio_env && *stdio_env && strcmp(stdio_env, "0") != 0;
    if (!port_env && !use_stdio) return;
    g_dap_wait_config = wait_env && *wait_env && strcmp(wait_env, "0") != 0;
    if (!use_stdio) {
        char *end = NULL;
        errno = 0;
        long parsed_port = strtol(port_env, &end, 10);
        if (errno != 0 || end == port_env || *end != '\0' ||
            parsed_port < 0 || parsed_port > 65535) {
            return;
        }
        int port = (int)parsed_port;
        int fd = socket(AF_INET, SOCK_STREAM, 0);
        if (fd < 0) return;
        int opt = 1;
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &opt, sizeof(opt));
        struct sockaddr_in addr;
        memset(&addr, 0, sizeof(addr));
        addr.sin_family = AF_INET;
        addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
        addr.sin_port = htons((uint16_t)port);
        if (bind(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0 ||
            listen(fd, 4) != 0) {
            close(fd);
            return;
        }
        socklen_t alen = sizeof(addr);
        if (getsockname(fd, (struct sockaddr *)&addr, &alen) == 0) {
            fprintf(stderr, "NPL_DAP_LISTENING=%u\n",
                    (unsigned)ntohs(addr.sin_port));
            fflush(stderr);
        }
        g_dap_listen_fd = fd;
    }

    if (pipe(g_dap_stop_pipe) == 0) {
        g_dap_configured = 0;
        __atomic_store_n(&g_dap_active, 1, __ATOMIC_RELEASE);
        if (pthread_create(&g_dap_thread, NULL, dap_server_thread, NULL) == 0) {
            g_dap_thread_started = 1;
            return;
        }
        __atomic_store_n(&g_dap_active, 0, __ATOMIC_RELEASE);
        close(g_dap_stop_pipe[0]);
        close(g_dap_stop_pipe[1]);
    }
    if (g_dap_listen_fd >= 0) close(g_dap_listen_fd);
    g_dap_listen_fd = -1;
}

void npl_dap_shutdown(void)
{
    if (!g_dap_thread_started) return;
    /* A child process may have inherited a pipe descriptor. Signal readiness
     * explicitly so shutdown does not depend on seeing the last writer close. */
    char stop = 1;
    ssize_t sent;
    do { sent = write(g_dap_stop_pipe[1], &stop, 1); } while (sent < 0 && errno == EINTR);
    npl_gc_block_begin();
    pthread_join(g_dap_thread, NULL);
    npl_gc_block_end();
    close(g_dap_stop_pipe[1]);
    close(g_dap_stop_pipe[0]);
    if (g_dap_listen_fd >= 0) close(g_dap_listen_fd);
    g_dap_listen_fd = -1;
    g_dap_thread_started = 0;
}

#endif /* !_WIN32 */
