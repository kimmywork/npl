#include "bibop.h"
/*
 * gc-handles.c — scoped handle arenas (NplHandleScope) and object pinning
 * (P2.4 Runtime/GC).
 *
 * NplHandleScope provides O(1) lexically-scoped GC roots backed by chunked
 * per-thread handle blocks so returned NplHandle* pointers stay stable across
 * growth. Unlike raw stack pointers, handle slots hold exact NplVal words
 * that a moving collector can update in place.
 *
 * npl_gc_pin / npl_gc_unpin maintain a reference-counted pin table so objects
 * passed to blocking FFI or I/O pollers remain at fixed addresses across
 * collections.
 */

#include "npl.h"
void npl_gc_mark_child_internal(NplVal value);
#include "thread.h"
#include <pthread.h>
#include <stdlib.h>
#include <string.h>

#define CTX npl_ctx()
#define NPL_HANDLE_BLOCK_SLOTS 64

typedef struct NplHandleBlock {
    struct NplHandleBlock *next;
    NplVal slots[NPL_HANDLE_BLOCK_SLOTS];
} NplHandleBlock;

/* ---- Per-thread HandleScope ---- */

void npl_handle_scope_enter(NplHandleScope *scope)
{
    if (!scope) return;
    NplThreadContext *ctx = CTX;
    scope->saved_handle_count = ctx->handle_count;
    scope->previous = ctx->handle_scope;
    ctx->handle_scope = scope;
}

void npl_handle_scope_leave(NplHandleScope *scope)
{
    if (!scope) return;
    NplThreadContext *ctx = CTX;
    ctx->handle_count = scope->saved_handle_count;
    ctx->handle_scope = scope->previous;
}

int npl_handle_count_internal(void)
{
    return CTX->handle_count;
}

void npl_handle_restore_internal(int count, NplHandleScope *scope)
{
    NplThreadContext *ctx = CTX;
    if (count < 0) count = 0;
    if (count <= ctx->handle_count)
        ctx->handle_count = count;
    /* A scope opened at the saved count may have been unwound too. Do not
     * walk records whose C frames have already been discarded by longjmp. */
    ctx->handle_scope = scope;
}

NplHandle *npl_handle_new(NplVal value)
{
    NplThreadContext *ctx = CTX;
    int idx = ctx->handle_count;
    int block_idx = idx / NPL_HANDLE_BLOCK_SLOTS;
    int slot_idx = idx % NPL_HANDLE_BLOCK_SLOTS;

    NplHandleBlock *head = (NplHandleBlock *)ctx->handle_blocks;
    if (!head) {
        head = (NplHandleBlock *)calloc(1, sizeof(NplHandleBlock));
        if (!head) npl_runtime_oom_internal();
        ctx->handle_blocks = head;
    }
    NplHandleBlock *cur = head;
    for (int b = 0; b < block_idx; b++) {
        if (!cur->next) {
            cur->next = (NplHandleBlock *)calloc(1, sizeof(NplHandleBlock));
            if (!cur->next) npl_runtime_oom_internal();
        }
        cur = cur->next;
    }
    cur->slots[slot_idx] = value;
    ctx->handle_count = idx + 1;
    return (NplHandle *)&cur->slots[slot_idx];
}

/* Fiber stack copies contain stable NplHandle pointers into this thread's
 * blocks. Snapshot their values as exact GC slots and refill the same blocks
 * on re-entry, even if intervening scopes reused those slots. */
NplVal npl_handle_snapshot_internal(int start, int end)
{
    if (start == end) return npl_nil();
    int count = end - start;
    NplVector *values = npl_alloc_object(sizeof(*values) + count * sizeof(NplVal));
    values->header.tag = BOX_VECTOR;
    values->length = values->capacity = (uint32_t)count;
    NplHandleBlock *block = CTX->handle_blocks;
    for (int i = 0; i < start / NPL_HANDLE_BLOCK_SLOTS; i++) block = block->next;
    for (int i = 0; i < count; i++) {
        int slot = (start + i) % NPL_HANDLE_BLOCK_SLOTS;
        values->data[i] = block->slots[slot];
        if (slot == NPL_HANDLE_BLOCK_SLOTS - 1) block = block->next;
    }
    return npl_make_boxed_val(values);
}

void npl_handle_install_internal(int start, NplVal snapshot)
{
    CTX->handle_count = start;
    if (npl_is_nil(snapshot)) return;
    NplVector *values = (NplVector *)npl_header(snapshot);
    for (uint32_t i = 0; i < values->length; i++)
        npl_handle_new(values->data[i]);
}

void npl_handle_free_thread_blocks_internal(NplThreadContext *ctx)
{
    if (!ctx) return;
    NplHandleBlock *b = (NplHandleBlock *)ctx->handle_blocks;
    while (b) {
        NplHandleBlock *next = b->next;
        free(b);
        b = next;
    }
    ctx->handle_blocks = NULL;
    ctx->handle_count = 0;
    ctx->handle_scope = NULL;
}

/* ---- Global reference-counted Pin table ---- */

typedef struct NplPinSlot {
    NplVal value;
    uint32_t refcount;
    uint8_t state; /* 0 = empty, 1 = occupied, 2 = tombstone */
} NplPinSlot;

static pthread_mutex_t g_pin_lock = PTHREAD_MUTEX_INITIALIZER;
static NplPinSlot *g_pin_slots = NULL;
static size_t g_pin_capacity = 0;
static size_t g_pin_occupied = 0;
static size_t g_pin_active = 0;

static size_t hash_val(NplVal v)
{
    uint64_t x = (uint64_t)v;
    x ^= x >> 33;
    x *= UINT64_C(0xff51afd7ed558ccd);
    x ^= x >> 33;
    x *= UINT64_C(0xc4ceb9fe1a85ec53);
    x ^= x >> 33;
    return (size_t)x;
}

static void pin_rehash_locked(size_t new_cap)
{
    NplPinSlot *old_slots = g_pin_slots;
    size_t old_cap = g_pin_capacity;
    NplPinSlot *fresh = (NplPinSlot *)calloc(new_cap, sizeof(NplPinSlot));
    if (!fresh) npl_runtime_oom_internal();

    size_t mask = new_cap - 1;
    size_t active = 0;
    for (size_t i = 0; i < old_cap; i++) {
        if (old_slots[i].state == 1 && old_slots[i].refcount > 0) {
            size_t pos = hash_val(old_slots[i].value) & mask;
            while (fresh[pos].state == 1) pos = (pos + 1) & mask;
            fresh[pos] = old_slots[i];
            active++;
        }
    }
    free(old_slots);
    g_pin_slots = fresh;
    g_pin_capacity = new_cap;
    g_pin_occupied = active;
    g_pin_active = active;
}

int npl_gc_pin(NplVal value)
{
    if (!npl_is_ptr(value)) return 1;
    pthread_mutex_lock(&g_pin_lock);
    if (g_pin_capacity == 0 || (g_pin_occupied + 1) * 10 >= g_pin_capacity * 7) {
        size_t next_cap = g_pin_capacity ? g_pin_capacity * 2 : 64;
        if (g_pin_active * 4 < g_pin_capacity && g_pin_capacity >= 64)
            next_cap = g_pin_capacity;
        pin_rehash_locked(next_cap);
    }
    size_t mask = g_pin_capacity - 1;
    size_t pos = hash_val(value) & mask;
    size_t first_tomb = (size_t)-1;
    for (;;) {
        NplPinSlot *slot = &g_pin_slots[pos];
        if (slot->state == 0) {
            size_t target = (first_tomb != (size_t)-1) ? first_tomb : pos;
            if (g_pin_slots[target].state == 0) g_pin_occupied++;
            g_pin_slots[target].value = value;
            g_pin_slots[target].refcount = 1;
            g_pin_slots[target].state = 1;
            g_pin_active++;
            pthread_mutex_unlock(&g_pin_lock);
            return 1;
        }
        if (slot->state == 1 && slot->value == value) {
            slot->refcount++;
            pthread_mutex_unlock(&g_pin_lock);
            return 1;
        }
        if (slot->state == 2 && first_tomb == (size_t)-1) {
            first_tomb = pos;
        }
        pos = (pos + 1) & mask;
    }
}

void npl_gc_unpin(NplVal value)
{
    if (!npl_is_ptr(value)) return;
    pthread_mutex_lock(&g_pin_lock);
    if (g_pin_capacity == 0) {
        pthread_mutex_unlock(&g_pin_lock);
        return;
    }
    size_t mask = g_pin_capacity - 1;
    size_t pos = hash_val(value) & mask;
    for (size_t step = 0; step < g_pin_capacity; step++) {
        NplPinSlot *slot = &g_pin_slots[pos];
        if (slot->state == 0) break;
        if (slot->state == 1 && slot->value == value) {
            if (slot->refcount > 1) {
                slot->refcount--;
            } else {
                slot->refcount = 0;
                slot->value = 0;
                slot->state = 2;
                if (g_pin_active > 0) g_pin_active--;
            }
            break;
        }
        pos = (pos + 1) & mask;
    }
    pthread_mutex_unlock(&g_pin_lock);
}

int npl_gc_is_pinned(NplVal value)
{
    if (!npl_is_ptr(value)) return 0;
    pthread_mutex_lock(&g_pin_lock);
    int found = 0;
    if (g_pin_capacity > 0 && g_pin_active > 0) {
        size_t mask = g_pin_capacity - 1;
        size_t pos = hash_val(value) & mask;
        for (size_t step = 0; step < g_pin_capacity; step++) {
            NplPinSlot *slot = &g_pin_slots[pos];
            if (slot->state == 0) break;
            if (slot->state == 1 && slot->value == value && slot->refcount > 0) {
                found = 1;
                break;
            }
            pos = (pos + 1) & mask;
        }
    }
    pthread_mutex_unlock(&g_pin_lock);
    return found;
}

/* ---- Collector root-marking hooks (called during STW) ---- */

static void mark_context_handles(NplThreadContext *ctx, void *data)
{
    (void)data;
    if (!ctx->attached || ctx->handle_count <= 0) return;
    int remaining = ctx->handle_count;
    NplHandleBlock *b = (NplHandleBlock *)ctx->handle_blocks;
    while (b && remaining > 0) {
        int n = remaining < NPL_HANDLE_BLOCK_SLOTS
                    ? remaining
                    : NPL_HANDLE_BLOCK_SLOTS;
        for (int i = 0; i < n; i++) {
            npl_gc_mark_child_internal(b->slots[i]);
        }
        remaining -= n;
        b = b->next;
    }
}

void npl_gc_mark_handles_and_pins_internal(void)
{
    npl_thread_foreach(mark_context_handles, NULL);
    for (size_t i = 0; i < g_pin_capacity; i++) {
        if (g_pin_slots[i].state == 1 && g_pin_slots[i].refcount > 0) {
            npl_gc_mark_candidate_internal(g_pin_slots[i].value);
        }
    }
}

static void forward_context_handles(NplThreadContext *ctx, void *data)
{
    (void)data;
    if (!ctx->attached || ctx->handle_count <= 0) return;
    int remaining = ctx->handle_count;
    NplHandleBlock *b = (NplHandleBlock *)ctx->handle_blocks;
    while (b && remaining > 0) {
        int n = remaining < NPL_HANDLE_BLOCK_SLOTS
                    ? remaining
                    : NPL_HANDLE_BLOCK_SLOTS;
        for (int i = 0; i < n; i++) {
            npl_bibop_forward_slot(&b->slots[i]);
        }
        remaining -= n;
        b = b->next;
    }
}

void npl_gc_forward_handles_internal(void)
{
    npl_thread_foreach(forward_context_handles, NULL);
}
