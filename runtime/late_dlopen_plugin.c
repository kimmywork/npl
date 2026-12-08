/*
 * late_dlopen_plugin.c — P0 late-loaded native package probe.
 *
 * Loaded via dlopen() AFTER runtime startup to verify that a late-loaded
 * shared object observes the exact same TLS context, thread registry, and GC
 * heap as the host executable and runtime.
 */
#include "npl.h"
#include "thread.h"

typedef struct {
    NplThreadContext *context;
    int thread_count;
    NplVal pair;
} LateProbeResult;

LateProbeResult npl_late_dlopen_probe(NplVal from_host)
{
    LateProbeResult res;
    res.context = npl_current_context();
    res.thread_count = npl_thread_count();
    npl_gc_root(&from_host);
    /* Allocate on the shared heap and force a collection from inside the
 * late-loaded plugin to prove shared GC/heap identity. */
    NplVal pair = npl_cons(npl_car(from_host), npl_fixnum(999));
    npl_gc_root(&pair);
    npl_gc_collect();
    res.pair = pair;
    npl_gc_unroot(&pair);
    npl_gc_unroot(&from_host);
    return res;
}
