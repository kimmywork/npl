# Run work concurrently

Use `(npl thread)` for OS threads and `(npl thread virtual)` for lightweight tasks that can park during supported waits. Both start with a thunk. Join each worker you start so the calling code gets its result and can observe failures.

## Start and join a worker

```scheme
(import (scheme base) (scheme write) (npl thread) (npl thread virtual))

(define native (make-thread (lambda () (* 6 7)) 'arithmetic))
(thread-start! native)
(write (thread-join! native))
(newline)

(define virtual
  (make-virtual-thread
    (lambda ()
      (virtual-thread-sleep! 0.01)
      'ready)))
(virtual-thread-start! virtual)
(write (virtual-thread-join! virtual))
(newline)
```

Run as a script with `npli`. The lines are `42` and `ready`. The native worker owns an OS thread; the virtual worker's sleep lets its carrier work on another task. An arbitrary blocking C call is not a virtual-thread parking operation.

## Protect shared state

Prefer passing a result through a join when no sharing is needed. Use a [single atomic operation](atomic.md) for a shared counter and a mutex for an invariant across several objects. For a condition variable in `(npl thread)`, `(mutex-unlock! mutex cv)` releases the mutex and waits; it does not reacquire the mutex on wakeup. Acquire it again and recheck the predicate in a loop. A wakeup is not proof that the condition is still true.

SRFI 18 joins accept a relative timeout in seconds, a time object, or `#f`. The [SRFI 226](../reference/srfis.md#srfi-226-components) thread adapter has a different contract: absolute time or `#f`, plus multiple-value joins and interrupt controls. Do not mix the two APIs implicitly. Continuations also cannot be used to jump from one logical thread into another.
