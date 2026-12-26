/*
 * gc-parallel-mark.c — stop-the-world parallel mark worklist & worker pool
 * (Stage 3B).
 *
 * All other mutators are parked and g_heap_lock is held while
 * npl_gc_try_parallel_drain_internal runs. Workers never attach as NPL
 * mutators and never allocate NPL objects;
 * they claim boxed NplAllocMeta blocks via atomic exchange on meta->marked and
 * BIBOP pairs via atomic bit-set on page->mark_bits.
 *
 * Each worker maintains a thread-local LIFO stack of 512-item chunks and only
 * touches the shared queue to hand off overflow chunks when other workers are
 * starved (or to fetch work when locally empty), eliminating futex storms.
 */
#define _POSIX_C_SOURCE 200809L
#ifdef __APPLE__
#define _DARWIN_C_SOURCE
#endif

#include "bibop.h"
#include "bibop-boxed.h"
#include "diag.h"
#include "heap.h"
#include <errno.h>
#include <pthread.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#ifdef _WIN32
#include <windows.h>
#else
#include <unistd.h>
#endif

#define MARK_CHUNK_CAP 512u
#define MARK_ITEM_TAG_MASK ((uintptr_t)3u)
#define MARK_ITEM_PAIR_TAG ((uintptr_t)1u)
#define MARK_ITEM_BOXED_SC_TAG ((uintptr_t)2u)
#define DEFAULT_PARALLEL_THRESHOLD 8192u

typedef void (*NplChildVisitorCtx)(NplVal value, void *ctx);
void npl_gc_visit_children_ctx_internal(NplHeader *header,
                                        NplChildVisitorCtx visit,
                                        void *ctx);
int npl_gc_is_minor_internal(void);
void npl_gc_pop_initial_work_internal(uintptr_t **out_items, size_t *out_count);
int npl_bibop_claim_pair_atomic(NplVal value, int pin, NplPair **out_pair);

typedef struct MarkChunk {
    struct MarkChunk *next;
    size_t count;
    uintptr_t items[MARK_CHUNK_CAP];
} MarkChunk;

typedef struct WorkerState {
    MarkChunk *local_cur;   /* active local chunk (LIFO push/pop) */
    MarkChunk *local_extra; /* thread-local overflow chunks */
    MarkChunk *local_free;  /* thread-local free chunk cache */
    int minor;
} WorkerState;

static pthread_mutex_t g_pmark_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t g_pmark_work_cond = PTHREAD_COND_INITIALIZER;
static pthread_cond_t g_pmark_done_cond = PTHREAD_COND_INITIALIZER;

static MarkChunk *g_work_head = NULL;
static MarkChunk *g_free_chunks = NULL;
static int g_worker_count = 0; /* background helper count (= threads - 1) */
static int g_pool_initialized = 0;
static int g_active_workers = 0;
static int g_waiting_workers = 0;
static int g_epoch_workers_finished = 0;
static uint64_t g_mark_epoch = 0;
static int g_epoch_minor = 0;

static uint64_t now_micros(void)
{
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000000ULL + (uint64_t)(ts.tv_nsec / 1000L);
}

static int detect_mark_threads(void)
{
    static int cached = -1;
    if (cached >= 0) return cached;
    const char *env = getenv("NPL_GC_MARK_THREADS");
    if (env && *env) {
        char *end = NULL;
        errno = 0;
        long v = strtol(env, &end, 10);
        if (errno == 0 && end != env && *end == '\0' && v >= 1 && v <= 16) {
            cached = (int)v;
            return cached;
        }
    }
    int cpus = 1;
#ifdef _WIN32
    SYSTEM_INFO info;
    GetSystemInfo(&info);
    if (info.dwNumberOfProcessors > 0) cpus = (int)info.dwNumberOfProcessors;
#else
    long n = sysconf(_SC_NPROCESSORS_ONLN);
    if (n > 0) cpus = (int)n;
#endif
    if (cpus <= 2) cpus = 1;
    else if (cpus > 4) cpus = 4;
    cached = cpus;
    return cached;
}

static size_t parallel_threshold(void)
{
    static size_t cached = (size_t)-1;
    if (cached != (size_t)-1) return cached;
    const char *env = getenv("NPL_GC_PARALLEL_THRESHOLD");
    if (env && *env) {
        char *end = NULL;
        errno = 0;
        long v = strtol(env, &end, 10);
        if (errno == 0 && end != env && *end == '\0' && v >= 1) {
            cached = (size_t)v;
            return cached;
        }
    }
    cached = DEFAULT_PARALLEL_THRESHOLD;
    return cached;
}

static MarkChunk *alloc_chunk_locked(void)
{
    if (g_free_chunks) {
        MarkChunk *c = g_free_chunks;
        g_free_chunks = c->next;
        c->next = NULL;
        c->count = 0;
        return c;
    }
    MarkChunk *c = (MarkChunk *)malloc(sizeof(*c));
    if (!c) npl_runtime_oom_internal();
    c->next = NULL;
    c->count = 0;
    return c;
}

static MarkChunk *alloc_chunk_local(WorkerState *ws)
{
    if (ws->local_free) {
        MarkChunk *c = ws->local_free;
        ws->local_free = c->next;
        c->next = NULL;
        c->count = 0;
        return c;
    }
    pthread_mutex_lock(&g_pmark_lock);
    MarkChunk *c = alloc_chunk_locked();
    pthread_mutex_unlock(&g_pmark_lock);
    return c;
}

static void publish_chunk(MarkChunk *c)
{
    pthread_mutex_lock(&g_pmark_lock);
    c->next = g_work_head;
    g_work_head = c;
    if (__atomic_load_n(&g_waiting_workers, __ATOMIC_RELAXED) > 0)
        pthread_cond_signal(&g_pmark_work_cond);
    pthread_mutex_unlock(&g_pmark_lock);
}

static inline void push_local_item(WorkerState *ws, uintptr_t item)
{
    MarkChunk *cur = ws->local_cur;
    if (!cur) {
        cur = alloc_chunk_local(ws);
        ws->local_cur = cur;
    } else if (cur->count == MARK_CHUNK_CAP) {
        /* Share with starved workers; otherwise keep locally to avoid locking. */
        if (__atomic_load_n(&g_waiting_workers, __ATOMIC_RELAXED) > 0) {
            publish_chunk(cur);
        } else {
            cur->next = ws->local_extra;
            ws->local_extra = cur;
        }
        cur = alloc_chunk_local(ws);
        ws->local_cur = cur;
    }
    cur->items[cur->count++] = item;
}

static inline void mark_value_parallel(NplVal value, int pin, WorkerState *ws)
{
    if (!npl_is_ptr(value)) return;
    if (npl_is_pair(value)) {
        NplPair *pair = NULL;
        if (npl_bibop_claim_pair_atomic(value, pin, &pair))
            push_local_item(ws, (uintptr_t)pair | MARK_ITEM_PAIR_TAG);
        return;
    }
    NplHeader *hdr = npl_header(value);
    int bclaim = npl_boxed_claim_atomic(hdr, ws->minor);
    if (bclaim >= 0) {
        if (bclaim > 0)
            push_local_item(ws, (uintptr_t)hdr | MARK_ITEM_BOXED_SC_TAG);
        return;
    }
    NplAllocMeta *meta = npl_heap_find_managed_meta(hdr);
    if (!meta) return;
    if (ws->minor &&
        (((NplHeader *)npl_meta_object(meta))->flags & NPL_FLAG_OLD))
        return;
    if (__atomic_load_n(&meta->marked, __ATOMIC_RELAXED))
        return;
    if (__atomic_exchange_n(&meta->marked, 1u, __ATOMIC_RELAXED) == 0u)
        push_local_item(ws, (uintptr_t)meta);
}

static void visit_child_parallel(NplVal value, void *ctx)
{
    mark_value_parallel(value, 0, (WorkerState *)ctx);
}

static void scan_captured_words_parallel(uintptr_t begin, uintptr_t end,
                                         WorkerState *ws)
{
    if (begin > end) {
        uintptr_t tmp = begin;
        begin = end;
        end = tmp;
    }
    begin = (begin + sizeof(uintptr_t) - 1u) & ~(sizeof(uintptr_t) - 1u);
    for (uintptr_t addr = begin; addr + sizeof(uintptr_t) <= end;
         addr += sizeof(uintptr_t)) {
        uintptr_t candidate;
        memcpy(&candidate, (const void *)addr, sizeof(candidate));
        mark_value_parallel((NplVal)candidate, 1, ws);
    }
}

static inline void trace_item_parallel(uintptr_t item, WorkerState *ws)
{
    uintptr_t tag = item & MARK_ITEM_TAG_MASK;
    if (tag == MARK_ITEM_PAIR_TAG) {
        NplPair *p = (NplPair *)(item & ~MARK_ITEM_TAG_MASK);
        mark_value_parallel(p->car, 0, ws);
        mark_value_parallel(p->cdr, 0, ws);
        return;
    }
    NplHeader *object = (tag == MARK_ITEM_BOXED_SC_TAG)
        ? (NplHeader *)(item & ~MARK_ITEM_TAG_MASK)
        : (NplHeader *)npl_meta_object((NplAllocMeta *)item);
    npl_parameter_extents_prune(object);
    npl_gc_visit_children_ctx_internal(object, visit_child_parallel, ws);
    if (object->tag == BOX_CAPTURED_STACK) {
        NplCapturedStack *cap = (NplCapturedStack *)object;
        uintptr_t regs = (uintptr_t)&cap->regs;
        scan_captured_words_parallel(regs, regs + sizeof(cap->regs), ws);
        if (!npl_is_nil(cap->stack_bv)) {
            NplBytevector *stack = (NplBytevector *)npl_header(cap->stack_bv);
            uintptr_t begin = (uintptr_t)stack->data;
            scan_captured_words_parallel(begin, begin + cap->used_bytes, ws);
        }
    }
}

static void drain_local(WorkerState *ws)
{
    for (;;) {
        MarkChunk *cur = ws->local_cur;
        if (!cur || cur->count == 0) {
            if (cur) {
                cur->next = ws->local_free;
                ws->local_free = cur;
                ws->local_cur = NULL;
            }
            if (!ws->local_extra) break;
            ws->local_cur = ws->local_extra;
            ws->local_extra = ws->local_cur->next;
            ws->local_cur->next = NULL;
            cur = ws->local_cur;
        }
        /* Hand off an extra chunk if another worker is waiting. */
        if (ws->local_extra &&
            __atomic_load_n(&g_waiting_workers, __ATOMIC_RELAXED) > 0) {
            MarkChunk *share = ws->local_extra;
            ws->local_extra = share->next;
            share->next = NULL;
            publish_chunk(share);
        }
        uintptr_t item = cur->items[--cur->count];
        trace_item_parallel(item, ws);
    }
}

static void drain_worker_loop(int minor)
{
    WorkerState ws;
    ws.local_cur = NULL;
    ws.local_extra = NULL;
    ws.local_free = NULL;
    ws.minor = minor;

    pthread_mutex_lock(&g_pmark_lock);
    for (;;) {
        MarkChunk *chunk = g_work_head;
        if (chunk) {
            g_work_head = chunk->next;
            chunk->next = NULL;
            g_active_workers++;
            pthread_mutex_unlock(&g_pmark_lock);

            ws.local_cur = chunk;
            drain_local(&ws);

            pthread_mutex_lock(&g_pmark_lock);
            g_active_workers--;
            if (!g_work_head && g_active_workers == 0)
                pthread_cond_broadcast(&g_pmark_work_cond);
            continue;
        }
        if (g_active_workers == 0)
            break;
        __atomic_fetch_add(&g_waiting_workers, 1, __ATOMIC_RELAXED);
        /* Only the STW collector and its unattached helpers drain work here. */
        // ast-grep-ignore: c-no-blocking-wait-without-gc-park
        pthread_cond_wait(&g_pmark_work_cond, &g_pmark_lock);
        __atomic_fetch_sub(&g_waiting_workers, 1, __ATOMIC_RELAXED);
    }
    while (ws.local_free) {
        MarkChunk *c = ws.local_free;
        ws.local_free = c->next;
        c->next = g_free_chunks;
        g_free_chunks = c;
    }
    pthread_mutex_unlock(&g_pmark_lock);
}

static void *mark_worker_main(void *arg)
{
    (void)arg;
    uint64_t seen_epoch = 0;
    for (;;) {
        pthread_mutex_lock(&g_pmark_lock);
        while (g_mark_epoch == seen_epoch) {
            /* Idle mark helpers have no mutator context to park. */
            // ast-grep-ignore: c-no-blocking-wait-without-gc-park
            pthread_cond_wait(&g_pmark_work_cond, &g_pmark_lock);
        }
        seen_epoch = g_mark_epoch;
        int minor = g_epoch_minor;
        pthread_mutex_unlock(&g_pmark_lock);

        drain_worker_loop(minor);

        pthread_mutex_lock(&g_pmark_lock);
        g_epoch_workers_finished++;
        if (g_epoch_workers_finished >= g_worker_count)
            pthread_cond_signal(&g_pmark_done_cond);
        pthread_mutex_unlock(&g_pmark_lock);
    }
    return NULL;
}

static void ensure_worker_pool_started(int threads)
{
    if (g_pool_initialized) return;
    g_pool_initialized = 1;
    int bg = threads - 1;
    if (bg <= 0) return;
    for (int i = 0; i < bg; i++) {
        pthread_t tid;
        if (pthread_create(&tid, NULL, mark_worker_main, NULL) == 0) {
            pthread_detach(tid);
            g_worker_count++;
        }
    }
}

int npl_gc_try_parallel_drain_internal(void)
{
    int threads = detect_mark_threads();
    if (threads <= 1) return 0;

    uintptr_t *items = NULL;
    size_t count = 0;
    npl_gc_pop_initial_work_internal(&items, &count);
    if (count == 0)
        return 0;

    uint64_t t0 = npl_diag_stats ? now_micros() : 0;
    ensure_worker_pool_started(threads);

    pthread_mutex_lock(&g_pmark_lock);
    size_t idx = 0;
    while (idx < count) {
        MarkChunk *c = alloc_chunk_locked();
        size_t take = count - idx;
        if (take > MARK_CHUNK_CAP) take = MARK_CHUNK_CAP;
        memcpy(c->items, items + idx, take * sizeof(uintptr_t));
        c->count = take;
        c->next = g_work_head;
        g_work_head = c;
        idx += take;
    }
    g_epoch_minor = npl_gc_is_minor_internal();
    g_epoch_workers_finished = 0;
    g_active_workers = 0;
    g_mark_epoch++;
    pthread_cond_broadcast(&g_pmark_work_cond);
    pthread_mutex_unlock(&g_pmark_lock);

    drain_worker_loop(g_epoch_minor);

    if (g_worker_count > 0) {
        pthread_mutex_lock(&g_pmark_lock);
        while (g_epoch_workers_finished < g_worker_count) {
            /* The collector must finish marking before it can resume the world. */
            // ast-grep-ignore: c-no-blocking-wait-without-gc-park
            pthread_cond_wait(&g_pmark_done_cond, &g_pmark_lock);
        }
        pthread_mutex_unlock(&g_pmark_lock);
    }

    if (npl_diag_stats) {
        NPL_DIAG_ADD(parallel_mark_runs, 1);
        NPL_DIAG_ADD(mark_micros_total, now_micros() - t0);
    }
    return 1;
}

size_t npl_gc_parallel_mark_threshold_internal(void)
{
    return detect_mark_threads() > 1 ? parallel_threshold() : (size_t)-1;
}
