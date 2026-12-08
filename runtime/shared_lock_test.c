/*
 * shared_lock_test.c — shared-object synchronization stress.
 * Several mutators intern symbols, write through string ports and allocate
 * foreign blocks concurrently while collections are forced by a tiny
 * nursery. A trylock+poll shared lock must let every waiter park for a
 * world stop instead of blocking the collector.
 */
#define _POSIX_C_SOURCE 200809L

#include "npl.h"
#include "thread.h"
#include <pthread.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

#define WORKERS 3
#define ITERS 4000

/* Incremented from concurrent worker threads, so it must be atomic: a plain
 * `failures++` can lose an increment and mask a real failure. */
static int failures = 0;

static void *worker(void *argument)
{
    int id = (int)(intptr_t)argument;
    NplThreadContext *context = npl_thread_attach();
    /* Publish a stack bound that covers this frame. */
    uintptr_t marker = 0;
    (void)npl_gc_swap_stack_bottom((uintptr_t)(void *)&marker + 4096);
    (void)context;
    for (int i = 0; i < ITERS; i++) {
        char text[40];
        snprintf(text, sizeof text, "shared-symbol-%d-%d", id, i % 64);
        NplVal symbol = npl_symbol(text, (uint32_t)strlen(text));
        NplVal string = npl_string_from_utf8((const uint8_t *)"x", 1,
                                             BOX_STRING);
        (void)string;
        /* Force the symbol table to grow and GC to run under the lock. */
        if (i % 16 == 0) npl_gc_collect();
        if (!npl_is_ptr(symbol)) __sync_fetch_and_add(&failures, 1);
    }
    npl_thread_detach();
    return NULL;
}

static void intern_minor_gc_batch(void)
{
    for (int i = 0; i < 256; i++) {
        char text[40];
        snprintf(text, sizeof text, "minor-sym-%d", i);
        (void)npl_symbol(text, (uint32_t)strlen(text));
        snprintf(text, sizeof text, "minor-kw-%d", i);
        (void)npl_keyword(text, (uint32_t)strlen(text));
    }
}

static void check_minor_gc_interned_survival(void)
{
    /* Intern ASCII symbols and keywords with no surviving stack references,
 * trigger minor GC by filling the nursery, then re-intern by name and run
 * a full GC to verify no dangling pointers remain in the intern tables. */
    intern_minor_gc_batch();
    for (int i = 0; i < 4096; i++)
        (void)npl_cons(npl_fixnum(i), npl_nil());
    for (int i = 0; i < 256; i++) {
        char text[40];
        snprintf(text, sizeof text, "minor-sym-%d", i);
        NplVal sym = npl_symbol(text, (uint32_t)strlen(text));
        if (!npl_is_ptr(sym) || npl_header(sym)->tag != BOX_SYMBOL)
            __sync_fetch_and_add(&failures, 1);
        snprintf(text, sizeof text, "minor-kw-%d", i);
        NplVal kw = npl_keyword(text, (uint32_t)strlen(text));
        if (!npl_is_ptr(kw) || npl_header(kw)->tag != BOX_KEYWORD)
            __sync_fetch_and_add(&failures, 1);
    }
    npl_gc_collect();
}

int main(void)
{
#ifndef _WIN32
    alarm(90);
#endif
    npl_runtime_init();
    pthread_t threads[WORKERS];
    for (int i = 0; i < WORKERS; i++)
        if (pthread_create(&threads[i], NULL, worker,
                           (void *)(intptr_t)i) != 0) {
            fprintf(stderr, "FAIL: pthread_create\n");
            return 1;
        }
    npl_gc_exclude();
    for (int i = 0; i < WORKERS; i++) pthread_join(threads[i], NULL);
    npl_gc_include();
    npl_gc_collect();
    check_minor_gc_interned_survival();
    if (failures) {
        fprintf(stderr, "shared lock stress: %d failure(s)\n", failures);
        return 1;
    }
    puts("PASS: concurrent symbol interning under shared lock and STW GC");
    return 0;
}
