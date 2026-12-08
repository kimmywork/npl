/*
 * late_dlopen_test.c — acceptance for late-loaded runtime identity.
 *
 * Loads liblate_dlopen_plugin.so via dlopen() AFTER npl_runtime_init() and
 * verifies that executable, runtime, and late-loaded package share one thread
 * registry, one GC heap, and one TLS NplThreadContext.
 */
#define _POSIX_C_SOURCE 200809L

#ifndef _WIN32
#include "npl.h"
#include "thread.h"
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>

typedef struct {
    NplThreadContext *context;
    int thread_count;
    NplVal pair;
} LateProbeResult;

typedef LateProbeResult (*ProbeFn)(NplVal);

int main(int argc, char **argv)
{
    if (argc < 2) {
        fprintf(stderr, "usage: %s <path-to-plugin.so>\n", argv[0]);
        return 1;
    }
    npl_runtime_init();
    NplThreadContext *host_ctx = npl_current_context();
    int host_count = npl_thread_count();
    NplVal host_pair = npl_cons(npl_fixnum(123), npl_fixnum(456));
    npl_gc_root(&host_pair);

    void *handle = dlopen(argv[1], RTLD_NOW | RTLD_LOCAL);
    if (!handle) {
        fprintf(stderr, "FAIL: dlopen(%s): %s\n", argv[1], dlerror());
        return 1;
    }
    ProbeFn probe = NULL;
    *(void **)(&probe) = dlsym(handle, "npl_late_dlopen_probe");
    if (!probe) {
        fprintf(stderr, "FAIL: dlsym: %s\n", dlerror());
        dlclose(handle);
        return 1;
    }

    LateProbeResult res = probe(host_pair);
    npl_gc_root(&res.pair);
    npl_gc_collect();

    if (res.context != host_ctx) {
        fprintf(stderr, "FAIL: late-loaded plugin saw distinct TLS context\n");
        return 1;
    }
    if (res.thread_count != host_count) {
        fprintf(stderr, "FAIL: late-loaded plugin saw distinct thread registry (%d vs %d)\n",
                res.thread_count, host_count);
        return 1;
    }
    if (!npl_is_ptr(res.pair) ||
        npl_car(res.pair) != npl_fixnum(123) ||
        npl_cdr(res.pair) != npl_fixnum(999)) {
        fprintf(stderr, "FAIL: late-loaded plugin heap object corrupted\n");
        return 1;
    }
    if (npl_car(host_pair) != npl_fixnum(123) ||
        npl_cdr(host_pair) != npl_fixnum(456)) {
        fprintf(stderr, "FAIL: host heap object corrupted after plugin GC\n");
        return 1;
    }

    npl_gc_unroot(&res.pair);
    npl_gc_unroot(&host_pair);
    dlclose(handle);
    puts("PASS: late-loaded dlopen plugin shares TLS context, registry, and GC heap");
    return 0;
}
#endif
