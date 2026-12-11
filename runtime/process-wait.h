#ifndef NPL_PROCESS_WAIT_H
#define NPL_PROCESS_WAIT_H

#include <stdint.h>
#include <sys/types.h>

/* The caller owns an unreaped process-group leader and parks the NPL thread.
 * This function consumes the child on every return, including setup failure. */
int npl_wait_measured(pid_t child, int64_t deadline_ms, int64_t *cpu_us);
#endif
