/*
 * model-trace.h — Optional compile-time trace emission (-DNPL_MODEL_TRACE=1)
 * for validating C runtime state transitions against formal/NplFormal/Runtime/
 * via `lake exe npl-trace-check`.
 *
 * When NPL_MODEL_TRACE is not enabled (default), every macro compiles to a
 * zero-cost no-op.
 */
#ifndef NPL_MODEL_TRACE_H
#define NPL_MODEL_TRACE_H

#include <stdint.h>

#ifdef NPL_MODEL_TRACE
void npl_model_trace_emit(const char *model, uint64_t tid, const char *event,
                          const char *before, const char *after);
#define NPL_MODEL_TRACE_EVENT(model, tid, event, before, after) \
    npl_model_trace_emit((model), (uint64_t)(tid), (event), (before), (after))
#else
#define NPL_MODEL_TRACE_EVENT(model, tid, event, before, after) ((void)0)
#endif

#endif /* NPL_MODEL_TRACE_H */
