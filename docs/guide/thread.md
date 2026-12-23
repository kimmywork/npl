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

SRFI 18 joins accept a relative timeout in seconds, a time object, or `#f`. The [SRFI 226](../reference/srfis.md#srfi-226-components) thread adapter has a different contract: absolute time or `#f`, plus multiple-value joins and interrupt controls. Do not mix the two APIs implicitly.

## Choose a thread model before writing the worker

An OS thread is a good starting point for a small number of long-lived workers or when calling a blocking native interface. Each owns an OS stack and the OS can schedule several in parallel. Make the number of workers explicit rather than creating one thread per input item. An uncaught exception becomes a worker failure observed by `thread-join!`; a successful start is not proof the job completed.

A virtual thread is a logical task that runs on a carrier until it parks or yields. Pick it for many mostly waiting jobs: TCP connections, retry delays, or work that waits on another virtual task. A virtual thread does not grant extra CPU cores, and an arbitrary blocking call can monopolize a carrier. `virtual-thread-block!` runs bounded blocking work on the helper pool instead; regular virtual sleeps and virtual-to-virtual joins do not consume helpers.

Opening a FIFO or a file on a slow filesystem can block before the first read or write. The runtime lets a collection proceed while the native thread is in that open call, but the call still occupies its current carrier. Use a dedicated native worker for an unbounded wait, or the helper pool for bounded work. A GC-safe blocked region does not make an arbitrary OS call interruptible.

When a bounded operation needs a custom port callback or a blocking file open, put the entire open/read/close sequence inside one `virtual-thread-block!` thunk, and return the data rather than the open port. This keeps the carrier available for other virtual threads. For a timer alone, use `virtual-thread-sleep!` rather than occupying a helper.

| Workload | Start with | Reason |
| --- | --- | --- |
| A few independent CPU jobs | Fixed number of OS threads | Simple ownership and parallel execution. |
| Hundreds of sleeping or socket-waiting tasks | Virtual threads | Waiting tasks can release carriers under supported operations. |
| Blocking C attached to an otherwise virtual service | `virtual-thread-block!` or a dedicated native worker | Keep arbitrary waits off the carrier. |
| A producer handing state to a native consumer | Mutex plus condition variable | The shared predicate, not a notification, determines readiness. |

## Keep an invariant with a mutex

Save as `locked-update.scm`. Two workers transfer units between accounts. The mutex belongs to the two-field invariant, not to one variable. Even the observer takes the same lock when it needs a consistent snapshot.

```scheme doc-run
(import (scheme base) (scheme write) (npl thread))

(define lock (make-mutex 'accounts))
(define left 100)
(define right 0)

(define (with-lock thunk)
  (dynamic-wind
    (lambda () (mutex-lock! lock))
    thunk
    (lambda () (mutex-unlock! lock))))

(define (transfer n)
  (with-lock
    (lambda ()
      (if (< left n)
          (error "not enough units" n)
          (begin
            (set! left (- left n))
            (set! right (+ right n)))))))

(define a (make-thread (lambda () (transfer 25))))
(define b (make-thread (lambda () (transfer 35))))
(thread-start! a)
(thread-start! b)
(thread-join! a)
(thread-join! b)
(write (with-lock (lambda () (list left right (+ left right)))))
(newline)
;; (40 60 100)
```

Every worker performs both updates before a second worker can enter. The example uses `dynamic-wind` so an error in `transfer` releases the lock. Never call a user callback or perform slow I/O while holding a lock unless the surrounding API requires it and you understand the consequences. SRFI 18 mutexes are not recursive: reacquiring the same lock from a nested call can stall. If a thread terminates while it owns a mutex, the next claimant gets an abandoned-mutex exception after obtaining ownership; the previous owner's updates may be incomplete, so do not simply resume work with that state.

## Wait for work without busy polling

Save as `mailbox.scm`. This mailbox distinguishes an empty slot from a value using a separate predicate, so `#f` can itself be delivered later if needed. This example has one producer and one consumer.

```scheme doc-run
(import (scheme base) (scheme write) (npl thread))

(define lock (make-mutex 'mailbox))
(define ready (make-condition-variable 'mailbox-ready))
(define full? #f)
(define item #f)

(define (publish value)
  (mutex-lock! lock)
  (set! item value)
  (set! full? #t)
  (condition-variable-signal! ready)
  (mutex-unlock! lock))

(define (receive)
  (let wait ()
    (mutex-lock! lock)
    (if full?
        (let ((result item))
          (set! full? #f)
          (mutex-unlock! lock)
          result)
        (begin (mutex-unlock! lock ready) (wait)))))

(define consumer (make-thread receive))
(thread-start! consumer)
(publish '(report 3))
(write (thread-join! consumer))
(newline)
;; (report 3)
```

The lock prevents a publication from slipping between the check and waiter registration. `(mutex-unlock! lock ready)` atomically unlocks and waits; on return the caller has **not** retaken the lock. The loop reacquires it and checks `full?` again. This also handles a producer arriving before the consumer first waits. To generalize it, use a queue and a closed flag, notify one consumer for an item and broadcast when closing to wake everyone. Recheck the predicate after every wake; broadcasting does not reserve a job for any particular worker.

## Give the caller a deadline without losing the worker

The result of a timed join is separate from the lifetime of the task. This example waits until the main thread explicitly opens the gate, so the first join always times out regardless of scheduling.

```scheme doc-run
(import (scheme base) (scheme write) (npl thread))

(define gate (make-mutex))
(mutex-lock! gate)
(define worker
  (make-thread
    (lambda ()
      (mutex-lock! gate)
      (mutex-unlock! gate)
      'finished)))
(thread-start! worker)
(write (thread-join! worker 0 'pending))
(newline)
(mutex-unlock! gate)
(write (thread-join! worker))
(newline)
;; pending
;; finished
```

SRFI 18 accepts relative seconds, an absolute time on the monotonic clock, or `#f` for an unbounded join. A passed deadline still checks whether the worker is already done. If you omit the timeout value, a timeout is an exception. Choose a sentinel that cannot also be returned by your worker. Timeouts do not cancel the worker. Use cooperative shutdown with an explicit signal first; outbound native calls and unreleased resources complicate forced termination.

## Compose virtual tasks

Save as `virtual-tree.scm`. A parent starts two child jobs and joins each while mounted as a virtual thread. Its own caller can be the main native thread.

```scheme doc-run
(import (scheme base) (scheme write) (npl thread virtual))

(define (start-job label)
  (let ((task (make-virtual-thread
               (lambda ()
                 (virtual-thread-sleep! 0.01)
                 (virtual-thread-yield!)
                 (list label (virtual-thread? (current-virtual-thread))))
               label)))
    (virtual-thread-start! task)
    task))

(define parent
  (make-virtual-thread
    (lambda ()
      (let* ((a (start-job 'fetch))
             (b (start-job 'parse))
             (first-result (virtual-thread-join! a))
             (second-result (virtual-thread-join! b)))
        (list first-result second-result)))))
(virtual-thread-start! parent)
(write (virtual-thread-join! parent))
(newline)
;; ((fetch #t) (parse #t))
```

The child order in the result comes from the order of the joins, not the scheduler. Try running with `NPL_VTHREAD_CARRIERS=1`. The parent cannot keep the only carrier while waiting, so the children still get to run. A worker can migrate between carriers. Thread-local data tied to Scheme tasks should follow the logical thread, not an OS thread ID.

`NPL_VTHREAD_CARRIERS` sets the size of the carrier pool; `NPL_VTHREAD_MAX_HELPERS` bounds the number of blocking-helper threads. The pool starts on demand, so applications that use only scheduler-native waits create no helpers. Tune against a measured workload instead of treating either variable as a concurrency limit for incoming requests. Use batching, a queue, or a request limit to bound application work.

## Use the SRFI 226 adapter when you need multiple values

Avoid importing both thread interfaces under the same unqualified names. Here the adapter returns two values directly, instead of asking the worker to return a container.

```scheme doc-run
(import (scheme base) (scheme write)
        (prefix (srfi 226 thread) t:))

(define worker
  (t:make-thread (lambda () (values 'ready 2))))
(t:thread-start! worker)
(write (call-with-values (lambda () (t:thread-join! worker)) list))
(newline)
;; (ready 2)
```

Use SRFI 226 time values for its deadlines, not relative numbers. Its nested interrupt masks defer queued interrupts until the level returns to zero. A queued interrupt can wake a condition-variable waiter; it is not the same as replacing its `thread-specific` value. Prefer simple shared predicates and explicit shutdown for ordinary worker pools.

Ordinary continuations are not a portable way to move work between threads. The native runtime has a tested cross-thread reentry path for particular continuations: their dynamic environment is reinstated on the invoking thread, not the source OS thread. Do not rely on that behavior in code that must also run under `npli`. Continuation barriers, resource ownership, and thread-local state remain separate concerns; see [Control](control.md).

## Practice and debug

1. Make the mailbox return a list of three results. Add a second consumer and ensure each item is removed exactly once while holding the lock.
2. Name each task and add a timeout at the caller boundary. Keep success, timeout, and failure distinct rather than using `#f` for all three.
3. Run the virtual example with one carrier, then with the default. Do not add a sleep to make a producer/consumer test pass: use the predicate and notification instead.

If the process hangs, check whether you joined a thread before starting it or waited while holding a lock the worker needs. A condition-variable hang often means a change to the readiness predicate was not made under the same lock. For stalls that reproduce only under load, capture [runtime diagnostics](../reference/diagnostics.md) and follow [the performance workflow](../reference/performance.md).
