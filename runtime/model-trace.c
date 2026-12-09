/*
 * model-trace.c — Compact JSONL state-transition trace emitter when compiled
 * with -DNPL_MODEL_TRACE=1 and NPL_MODEL_TRACE_FILE=<path> is set in env.
 */
#define _POSIX_C_SOURCE 200809L

#include "model-trace.h"

#ifdef NPL_MODEL_TRACE
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>

static pthread_mutex_t g_trace_lock = PTHREAD_MUTEX_INITIALIZER;
static FILE *g_trace_fp = NULL;
static int g_trace_init = 0;

static void trace_close_atexit(void)
{
    pthread_mutex_lock(&g_trace_lock);
    if (g_trace_fp) {
        fflush(g_trace_fp);
        fclose(g_trace_fp);
        g_trace_fp = NULL;
    }
    pthread_mutex_unlock(&g_trace_lock);
}

void npl_model_trace_emit(const char *model, uint64_t tid, const char *event,
                          const char *before, const char *after)
{
    pthread_mutex_lock(&g_trace_lock);
    if (!g_trace_init) {
        g_trace_init = 1;
        const char *path = getenv("NPL_MODEL_TRACE_FILE");
        if (path && path[0] != '\0') {
            g_trace_fp = fopen(path, "a");
            if (g_trace_fp) atexit(trace_close_atexit);
        }
    }
    if (g_trace_fp) {
        fprintf(g_trace_fp,
                "{\"model\":\"%s\",\"tid\":%llu,\"event\":\"%s\","
                "\"before\":\"%s\",\"after\":\"%s\"}\n",
                model, (unsigned long long)tid, event, before, after);
    }
    pthread_mutex_unlock(&g_trace_lock);
}
#else
typedef int npl_model_trace_empty_tu;
#endif
