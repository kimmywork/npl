/*
 * net_internal.h — Shared internal socket-slot helpers for (npl net) native C.
 */
#ifndef NPL_NET_INTERNAL_H
#define NPL_NET_INTERNAL_H

#ifdef _WIN32
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <winsock2.h>
typedef SOCKET os_sock_t;
#define OS_INVALID_SOCK INVALID_SOCKET
#else
typedef int os_sock_t;
#define OS_INVALID_SOCK (-1)
#endif

#include "npl.h"
#include <stdint.h>

typedef struct NplNetSlot NplNetSlot;

int npl_net_slot_try_acquire(int64_t handle, NplNetSlot **out);
void npl_net_slot_release(NplNetSlot *s);
int npl_net_slot_is_closing(NplNetSlot *s);
os_sock_t npl_net_slot_fd(NplNetSlot *s);
int64_t npl_net_require_handle(NplVal v, const char *who);

/* Notify any active poll-sets referencing this socket handle that it is closing. */
void npl_net_pollset_notify_close(int64_t handle);

#endif /* NPL_NET_INTERNAL_H */
