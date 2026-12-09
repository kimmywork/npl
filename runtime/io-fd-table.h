/*
 * io-fd-table.h — the poller's two indexes: waiters per descriptor, and
 * waiters by deadline.
 *
 * Both exist so no poller operation is a scan of every waiter. Registering,
 * completing, dispatching readiness and cancelling by descriptor all touch
 * one descriptor's list; the next timeout is the top of a min-heap instead of
 * a walk.
 *
 * Pure data structures: every function requires the poller lock to be held by
 * the caller, and none of them allocates an NplVal or polls a safepoint.
 */
#ifndef NPL_IO_FD_TABLE_H
#define NPL_IO_FD_TABLE_H

#include "io-waiter.h"
#include <stddef.h>

typedef struct NplIoFdEntry {
    npl_io_fd_t fd;
    uint64_t gen;
    NplIoWaiter *head;
    NplIoWaiter *tail;
    int read_waiters;
    int write_waiters;
    /* The event mask currently registered with the backend, or 0. */
    int registered_mask;
    struct NplIoFdEntry *bucket_next;
} NplIoFdEntry;

typedef struct {
    NplIoFdEntry **buckets;
    size_t bucket_count;    /* power of two, 0 until the first insert */
    size_t entry_count;
    uint64_t next_gen;
} NplIoFdTable;

typedef struct {
    NplIoWaiter **items;
    size_t count;
    size_t capacity;
} NplIoDeadlineHeap;

void npl_io_fd_table_init(NplIoFdTable *table);
void npl_io_fd_table_release(NplIoFdTable *table);
/* Look up, or NULL. */
NplIoFdEntry *npl_io_fd_table_find(const NplIoFdTable *table, npl_io_fd_t fd);
/* Look up, creating an empty entry when absent. */
NplIoFdEntry *npl_io_fd_table_get(NplIoFdTable *table, npl_io_fd_t fd);
/* Drop an entry that has no waiters left. */
void npl_io_fd_table_remove(NplIoFdTable *table, NplIoFdEntry *entry);
/* The event mask a descriptor's waiters are interested in. */
int npl_io_fd_entry_mask(const NplIoFdEntry *entry);

/* Append a waiter to its descriptor's list and count its interest. The
 * caller pushes the deadline separately. */
void npl_io_fd_entry_attach(NplIoFdEntry *entry, NplIoWaiter *waiter);
void npl_io_fd_entry_detach(NplIoFdEntry *entry, NplIoWaiter *waiter);

void npl_io_deadline_heap_init(NplIoDeadlineHeap *heap);
void npl_io_deadline_heap_release(NplIoDeadlineHeap *heap);
void npl_io_deadline_heap_push(NplIoDeadlineHeap *heap, NplIoWaiter *waiter);
/* Remove by the waiter's own heap_index; a waiter that is not in the heap
 * (heap_index < 0) is left alone. */
void npl_io_deadline_heap_remove(NplIoDeadlineHeap *heap, NplIoWaiter *waiter);
/* The earliest deadline, or NULL when no waiter has one. */
NplIoWaiter *npl_io_deadline_heap_peek(const NplIoDeadlineHeap *heap);

#endif /* NPL_IO_FD_TABLE_H */
