/*
 * io-fd-table.c — the poller's per-descriptor index and deadline heap.
 *
 * Split out of io-poller.c so the backend code (epoll / kqueue / WSAPoll) and
 * the poller thread do not also own two container implementations.
 *
 * The descriptor table is a chained hash: descriptors are small on POSIX and
 * opaque handles on Windows, and chained buckets avoid the tombstone problem
 * that linear probing has on removal -- and removal is the common case here,
 * since an entry is dropped as soon as its last waiter leaves.
 *
 * The deadline heap is an array-backed binary min-heap with each waiter's
 * position stored in the waiter, so removing an arbitrary waiter (a
 * descriptor became ready, or was closed) is O(log n) instead of a search.
 */
#define _POSIX_C_SOURCE 200809L

#include "io-fd-table.h"
#include <stdlib.h>
#include <string.h>

/* ---- descriptor table ---- */

static size_t hash_fd(npl_io_fd_t fd)
{
    /* Descriptors are dense small integers on POSIX and 4-byte-aligned
     * handles on Windows, so mix the high bits down before masking. */
    uint64_t key = (uint64_t)fd;
    key ^= key >> 33;
    key *= 0xff51afd7ed558ccdULL;
    key ^= key >> 33;
    return (size_t)key;
}

void npl_io_fd_table_init(NplIoFdTable *table)
{
    table->buckets = NULL;
    table->bucket_count = 0;
    table->entry_count = 0;
    table->next_gen = 0;
}

void npl_io_fd_table_release(NplIoFdTable *table)
{
    for (size_t i = 0; i < table->bucket_count; i++) {
        NplIoFdEntry *entry = table->buckets[i];
        while (entry) {
            NplIoFdEntry *next = entry->bucket_next;
            free(entry);
            entry = next;
        }
    }
    free(table->buckets);
    npl_io_fd_table_init(table);
}

static void table_grow(NplIoFdTable *table)
{
    size_t capacity = table->bucket_count ? table->bucket_count * 2 : 16;
    NplIoFdEntry **buckets = (NplIoFdEntry **)calloc(
        capacity, sizeof(NplIoFdEntry *));
    if (!buckets) npl_runtime_oom_internal();
    size_t mask = capacity - 1;
    for (size_t i = 0; i < table->bucket_count; i++) {
        NplIoFdEntry *entry = table->buckets[i];
        while (entry) {
            NplIoFdEntry *next = entry->bucket_next;
            size_t slot = hash_fd(entry->fd) & mask;
            entry->bucket_next = buckets[slot];
            buckets[slot] = entry;
            entry = next;
        }
    }
    free(table->buckets);
    table->buckets = buckets;
    table->bucket_count = capacity;
}

NplIoFdEntry *npl_io_fd_table_find(const NplIoFdTable *table, npl_io_fd_t fd)
{
    if (!table->bucket_count) return NULL;
    size_t mask = table->bucket_count - 1;
    for (NplIoFdEntry *entry = table->buckets[hash_fd(fd) & mask]; entry;
         entry = entry->bucket_next)
        if (entry->fd == fd) return entry;
    return NULL;
}

NplIoFdEntry *npl_io_fd_table_get(NplIoFdTable *table, npl_io_fd_t fd)
{
    NplIoFdEntry *entry = npl_io_fd_table_find(table, fd);
    if (entry) return entry;
    /* Keep the load factor at or below one entry per bucket. */
    if ((table->entry_count + 1) * 2 > table->bucket_count) table_grow(table);
    entry = (NplIoFdEntry *)calloc(1, sizeof(NplIoFdEntry));
    if (!entry) npl_runtime_oom_internal();
    entry->fd = fd;
    table->next_gen++;
    if ((table->next_gen & 0xFFFFFFFFULL) == 0) table->next_gen++;
    entry->gen = table->next_gen;
    size_t slot = hash_fd(fd) & (table->bucket_count - 1);
    entry->bucket_next = table->buckets[slot];
    table->buckets[slot] = entry;
    table->entry_count++;
    return entry;
}

void npl_io_fd_table_remove(NplIoFdTable *table, NplIoFdEntry *entry)
{
    size_t slot = hash_fd(entry->fd) & (table->bucket_count - 1);
    NplIoFdEntry **link = &table->buckets[slot];
    while (*link && *link != entry) link = &(*link)->bucket_next;
    if (!*link) return;
    *link = entry->bucket_next;
    table->entry_count--;
    free(entry);
}

int npl_io_fd_entry_mask(const NplIoFdEntry *entry)
{
    int mask = 0;
    if (entry->read_waiters > 0) mask |= NPL_IO_READ;
    if (entry->write_waiters > 0) mask |= NPL_IO_WRITE;
    return mask;
}

void npl_io_fd_entry_attach(NplIoFdEntry *entry, NplIoWaiter *waiter)
{
    waiter->fd_prev = entry->tail;
    waiter->fd_next = NULL;
    if (entry->tail) entry->tail->fd_next = waiter;
    else entry->head = waiter;
    entry->tail = waiter;
    if (waiter->events & NPL_IO_READ) entry->read_waiters++;
    if (waiter->events & NPL_IO_WRITE) entry->write_waiters++;
}

void npl_io_fd_entry_detach(NplIoFdEntry *entry, NplIoWaiter *waiter)
{
    if (waiter->fd_prev) waiter->fd_prev->fd_next = waiter->fd_next;
    else if (entry->head == waiter) entry->head = waiter->fd_next;
    if (waiter->fd_next) waiter->fd_next->fd_prev = waiter->fd_prev;
    else if (entry->tail == waiter) entry->tail = waiter->fd_prev;
    waiter->fd_prev = NULL;
    waiter->fd_next = NULL;
    if (waiter->events & NPL_IO_READ) entry->read_waiters--;
    if (waiter->events & NPL_IO_WRITE) entry->write_waiters--;
}

/* ---- deadline heap ---- */

void npl_io_deadline_heap_init(NplIoDeadlineHeap *heap)
{
    heap->items = NULL;
    heap->count = 0;
    heap->capacity = 0;
}

void npl_io_deadline_heap_release(NplIoDeadlineHeap *heap)
{
    free(heap->items);
    npl_io_deadline_heap_init(heap);
}

static void heap_place(NplIoDeadlineHeap *heap, size_t index,
                       NplIoWaiter *waiter)
{
    heap->items[index] = waiter;
    waiter->heap_index = (int)index;
}

static void heap_sift_up(NplIoDeadlineHeap *heap, size_t index,
                         NplIoWaiter *waiter)
{
    while (index > 0) {
        size_t parent = (index - 1) / 2;
        if (heap->items[parent]->deadline_ms <= waiter->deadline_ms) break;
        heap_place(heap, index, heap->items[parent]);
        index = parent;
    }
    heap_place(heap, index, waiter);
}

static void heap_sift_down(NplIoDeadlineHeap *heap, size_t index)
{
    NplIoWaiter *waiter = heap->items[index];
    for (;;) {
        size_t child = index * 2 + 1;
        if (child >= heap->count) break;
        if (child + 1 < heap->count &&
            heap->items[child + 1]->deadline_ms <
                heap->items[child]->deadline_ms)
            child++;
        if (heap->items[child]->deadline_ms >= waiter->deadline_ms) break;
        heap_place(heap, index, heap->items[child]);
        index = child;
    }
    heap_place(heap, index, waiter);
}

void npl_io_deadline_heap_push(NplIoDeadlineHeap *heap, NplIoWaiter *waiter)
{
    if (heap->count == heap->capacity) {
        size_t capacity = heap->capacity ? heap->capacity * 2 : 16;
        NplIoWaiter **grown = (NplIoWaiter **)realloc(
            heap->items, capacity * sizeof(NplIoWaiter *));
        if (!grown) npl_runtime_oom_internal();
        heap->items = grown;
        heap->capacity = capacity;
    }
    heap_sift_up(heap, heap->count, waiter);
    heap->count++;
}

void npl_io_deadline_heap_remove(NplIoDeadlineHeap *heap, NplIoWaiter *waiter)
{
    if (waiter->heap_index < 0) return;
    size_t index = (size_t)waiter->heap_index;
    if (index >= heap->count || heap->items[index] != waiter) return;
    waiter->heap_index = -1;
    heap->count--;
    if (index == heap->count) return;
    NplIoWaiter *moved = heap->items[heap->count];
    heap_place(heap, index, moved);
    /* The moved waiter came from the last slot, so it can belong either
     * above or below its new position. */
    heap_sift_up(heap, index, moved);
    if (heap->items[index] == moved) heap_sift_down(heap, index);
}

NplIoWaiter *npl_io_deadline_heap_peek(const NplIoDeadlineHeap *heap)
{
    return heap->count ? heap->items[0] : NULL;
}
