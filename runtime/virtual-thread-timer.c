/*
 * virtual-thread-timer.c — sleep timers are now unified onto io-poller.c's
 * O(log N) NplIoDeadlineHeap, eliminating the dedicated O(N) linked-list
 * timer thread. These lifecycle hooks remain as zero-overhead no-ops so
 * carrier startup/shutdown stays decoupled.
 */
#include "virtual-thread-timer.h"

int npl_vthread_timer_start(void) { return 1; }
void npl_vthread_timer_shutdown(void) {}
