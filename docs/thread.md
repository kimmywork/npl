# Threads and Concurrency

NPL provides two coexisting concurrency models plus the SRFI 226 thread/interrupt
adapter:

- **Native OS threads (`(npl thread)` / `(srfi 18)`)**: 1:1 OS threads backed by
  pthreads, advertising the `srfi-18` feature.
- **Virtual threads (`(npl thread virtual)`)**: M:N lightweight heap-suspended
  threads multiplexed over a work-stealing carrier pool, advertising the
  `virtual-threads` feature.
- **SRFI 226 threads and interrupts (`(srfi 226 thread)` / `(srfi 226)`)**:
  multiple-value joins, absolute-time/boolean timeouts, and nested interrupt
  masking, advertising the `srfi-226` feature.

Use [`(npl atomic)` / `(srfi 230)`](atomic.md) for lock-free shared counters,
flags, boxes, and atomic pairs across native and virtual threads.

## Native Threads (`(npl thread)` / `(srfi 18)`)

```scheme
(import (scheme base) (npl thread))

(define t (make-thread (lambda () 42) 'worker))
(thread-start! t)
(thread-join! t) ; => 42
```

### Execution and Dynamic State

- Each thread created with `make-thread` / `thread-start!` runs on its own OS
  thread with its own stack bounds and safepoint polls (at direct procedure
  entries, loop backedges, allocations, and trampoline dispatch).
- A new thread inherits its creator's dynamic environment with fresh per-thread
  parameter bindings, a fresh initial exception handler, and an empty
  `dynamic-wind` stack.
- Uncaught exceptions are captured as an `uncaught-exception` object and
  re-raised by `thread-join!`.
- `thread-terminate!` is cooperative: the target observes cancellation at its
  next safepoint, abandons any owned mutexes, and acknowledges termination
  before `thread-terminate!` returns. Terminating the primordial thread exits
  the process.

### Exports

- **Threads**: `current-thread`, `thread?`, `make-thread`, `thread-name`,
  `thread-specific`, `thread-specific-set!`, `thread-start!`, `thread-yield!`,
  `thread-sleep!`, `thread-terminate!`, `thread-join!`
- **Mutexes**: `mutex?`, `make-mutex`, `mutex-name`, `mutex-specific`,
  `mutex-specific-set!`, `mutex-state`, `mutex-lock!`, `mutex-unlock!`
- **Condition variables**: `condition-variable?`, `make-condition-variable`,
  `condition-variable-name`, `condition-variable-specific`,
  `condition-variable-specific-set!`, `condition-variable-signal!`,
  `condition-variable-broadcast!`
- **Time**: `current-time`, `time?`, `time->seconds`, `seconds->time`
- **Exceptions**: `current-exception-handler`, `with-exception-handler`,
  `raise`, `join-timeout-exception?`, `abandoned-mutex-exception?`,
  `terminated-thread-exception?`, `uncaught-exception?`,
  `uncaught-exception-reason`

### Timeouts

`thread-join!`, `thread-sleep!`, `mutex-lock!`, and `mutex-unlock!` accept:
- a `time` object (absolute point on the monotonic clock),
- an exact or inexact real number (relative seconds), or
- `#f` for no timeout (`thread-sleep!` rejects `#f`).

An already-reached timeout checks the synchronization condition first without
blocking. `thread-join!` returns its optional `timeout-val` on timeout, or
raises `join-timeout-exception` when omitted.

### Mutexes and Condition Variables

Mutexes are non-recursive and have four states: `unlocked/not-abandoned`,
`unlocked/abandoned`, `locked/not-owned`, and `locked/owned`. If a thread
terminates while owning a mutex, the mutex becomes `unlocked/abandoned` and the
next successful `mutex-lock!` raises an `abandoned-mutex-exception` after
acquiring ownership.

SRFI 18 waits on a condition variable using `mutex-unlock!`, which atomically
unlocks the mutex and enqueues the thread without re-locking on wake:

```scheme
(let loop ()
  (mutex-lock! m)
  (if (condition-is-true?)
      (begin (do-work) (mutex-unlock! m))
      (begin (mutex-unlock! m cv) (loop))))
```

## Virtual Threads (`(npl thread virtual)`)

Virtual threads suspend at CPS boundaries into heap-allocated one-shot
continuations, retaining no C stack frame while parked.

```scheme
(import (scheme base) (npl thread virtual))

(define t
  (make-virtual-thread
    (lambda ()
      (virtual-thread-sleep! 0.05)
      (virtual-thread-yield!)
      42)))
(virtual-thread-start! t)
(virtual-thread-join! t) ; => 42
```

### API

- `make-virtual-thread thunk [name]`
- `virtual-thread? obj`
- `current-virtual-thread` (returns the mounted virtual thread, or `#f`)
- `virtual-thread-start! vt`
- `virtual-thread-yield!` (suspends transparently without running `dynamic-wind` thunks)
- `virtual-thread-join! vt` (parks directly on `vt` when called from a virtual thread, using zero helper threads)
- `virtual-thread-sleep! timeout` (parks on the scheduler's dedicated timer thread, using zero helper threads)
- `virtual-thread-block! thunk` (offloads arbitrary blocking C/FFI work onto the bounded helper pool without blocking a carrier)

### Scheduler Configuration

- **Carrier pool**: uses local-first enqueue with bounded work stealing by idle
  carriers. The default carrier count is derived from available CPUs (capped at
  4 by default to avoid queue-lock contention) and can be overridden via
  `NPL_VTHREAD_CARRIERS` (1–256).
- **Helper pool**: bounded by `NPL_VTHREAD_MAX_HELPERS` (default 64) for
  blocking `virtual-thread-block!` thunks. Virtual sleeps and virtual-to-virtual
  joins do not consume helper threads.

## SRFI 226 Threads and Interrupts (`(srfi 226 thread)`)

`(srfi 226 thread)` (also re-exported by `(srfi 226)`) provides:
- `make-thread`, `thread-start!`, `thread-yield!`, `thread-terminate!`,
  `thread-schedule-terminate!`, `thread-join!` (supports multiple return values
  and accepts only absolute `time` objects or `#f` as timeouts).
- `current-interrupt-level`, `disable-interrupts!`, `enable-interrupts!`, and
  `thread-interrupt!` (queues interrupt thunks independently of
  `thread-specific`, wakes condition-variable waiters, and delivers pending
  thunks when the interrupt level returns to 0).

## Cross-Thread Continuations

A `call/cc` continuation captured on one thread can be invoked on another,
including after the source thread has exited. Invocation reinstates the saved
dynamic environment (parameters, `dynamic-wind` stack, exception handlers) on
the invoking thread while `current-thread` remains the invoking thread.

## GC, I/O, and Concurrency Safety

- The collector is a stop-the-world conservative collector. Mutators publish
  register snapshots and stack bounds at safepoints; blocking libc calls park
  through a safe blocked-state transition so collections never stall.
- Ports use striped per-port locks, and symbol interning and FFI memory each
  use dedicated subsystem locks, so unrelated ports, symbol interning, and GC
  progress independently while another thread blocks on a pipe or file.
- Unsynchronized concurrent mutation of ordinary shared Scheme objects is
  outside the contract; use mutexes or `(npl atomic)`.

## Verified Performance

Steady-state measurements from `tools/bench_threads.py` (Windows 11, 12 CPUs,
compiled native executables, median of 5 runs, startup excluded):

| Workload | Operations | NPL (`nplc`) | Throughput |
|---|---:|---:|---:|
| Native thread create/start/join | 500 | 55.86 ms (111.7 us/op) | 8,951 ops/s |
| Virtual thread create/start/join | 2,000 | 11.01 ms (5.51 us/op) | 181,651 ops/s |
| Virtual thread yield ring (16 tasks) | 32,000 | 21.37 ms (668 ns/op) | 1,497,391 ops/s |
| Contended mutex lock/unlock (4 OS threads) | 100,000 | 87.59 ms (876 ns/op) | 1,141,688 ops/s |
