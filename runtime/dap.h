/* In-process zero-privilege DAP Server (safepoint slow-path based). */
#ifndef NPL_DAP_H
#define NPL_DAP_H

#include "npl.h"
#include <stddef.h>
#include <stdint.h>

struct NplThreadContext;

typedef struct NplDapFrame {
    const char *name;
    char file[256];
    int line;
    int col;
    int is_direct;
    uintptr_t pc;
    uintptr_t fp;
} NplDapFrame;

typedef struct NplDapVtInfo {
    uint64_t id;
    char name[128];
    int state;
    int park_count;
    int resume_count;
    int migration_count;
    int carrier_index;
    uintptr_t cont_fn;
    uintptr_t thunk_fn;
} NplDapVtInfo;

void npl_dap_init(void);
void npl_dap_shutdown(void);
int npl_dap_active(void);
int npl_dap_stop_needed(void);
void npl_dap_safepoint_hook(struct NplThreadContext *ctx,
                            uintptr_t fp, uintptr_t ret_pc);
void npl_dap_on_exception(const char *message, NplVal err);
void npl_dap_wait_configuration_if_needed(void);

/* Helpers implemented in debug.c */
int npl_debug_resolve_pc(uintptr_t pc, NplDapFrame *out);
int npl_debug_resolve_cps_addr(uintptr_t fn_addr, NplDapFrame *out);
int npl_debug_match_source_line(const char *path, int line,
                                int *resolved_line);
int npl_debug_match_function(const char *name);
size_t npl_debug_capture_frames_from(struct NplThreadContext *ctx,
                                     uintptr_t start_fp, uintptr_t start_pc,
                                     NplDapFrame *out, size_t max_frames);

/* Internal DAP helpers shared between dap.c and dap-inspect.c */
struct DapJson;
void npl_dap_send_response(int64_t req_seq, const char *cmd, int success,
                           const char *body_json, const char *err_msg);
struct NplThreadContext *npl_dap_find_os_thread(uint64_t id);
void npl_dap_handle_threads(int64_t seq);
void npl_dap_handle_stack_trace(int64_t seq, const struct DapJson *args);
void npl_dap_handle_scopes(int64_t seq, const struct DapJson *args);
void npl_dap_handle_variables(int64_t seq, const struct DapJson *args);
void npl_dap_handle_evaluate(int64_t seq, const struct DapJson *args);

/* Helper implemented in virtual-thread-sched.c */
size_t npl_vthread_snapshot_all(NplDapVtInfo *out, size_t max_count);

#endif /* NPL_DAP_H */
