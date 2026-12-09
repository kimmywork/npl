/*
 * virtual-thread-helper.h — the helper-worker pool that runs a virtual
 * thread's synchronous blocking work off the carriers.
 *
 * A virtual thread that must block submits a thunk here and parks; a helper
 * pthread runs the thunk on its own C stack and hands the virtual thread back
 * to the scheduler with the result. No carrier is blocked and the suspended
 * virtual thread keeps no C frame.
 */
#ifndef NPL_VIRTUAL_THREAD_HELPER_H
#define NPL_VIRTUAL_THREAD_HELPER_H

#include "thread-sched.h"

/* Read NPL_VTHREAD_MAX_HELPERS. Called once, before the pool starts. */
void npl_vthread_helper_configure(void);
/* Spawn the initial helpers. Called once, from the carrier start path. */
void npl_vthread_helper_start(void);
/* Queue a virtual thread's `work` thunk for a helper. */
void npl_vthread_helper_submit(NplVirtualThread *vt);
/* Stop accepting work, wake every helper and join them. */
void npl_vthread_helper_shutdown(void);

#endif /* NPL_VIRTUAL_THREAD_HELPER_H */
