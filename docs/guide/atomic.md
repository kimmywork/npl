# Count work with atomics

Use an atomic fixnum box when several workers update one integer. A plain read, increment, and write is not one operation, even if each individual access is safe.

```scheme
(import (scheme base) (scheme write) (npl atomic) (npl thread))

(define completed (make-atomic-fxbox 0))
(define (record-work)
  (atomic-fxbox+/fetch! completed 1))

(define first (make-thread record-work))
(define second (make-thread record-work))
(thread-start! first)
(thread-start! second)
(thread-join! first)
(thread-join! second)
(write (atomic-fxbox-ref completed))
(newline)
```

The output is `2` regardless of scheduling. `atomic-fxbox+/fetch!` returns the old count; the read after both joins returns the final count. The default order is sequentially consistent. Keep that default unless you have a reason to use another order and understand the synchronization it does not provide.

Compare-and-swap returns the observed old value instead of a boolean. Atomic pairs read or update two fields as one unit; they do not make a larger sequence of operations transactional. Use a mutex for multi-step invariants and normal Scheme integers if you need arbitrary precision. See [SRFI 230](https://srfi.schemers.org/srfi-230/srfi-230.html) for the complete API and [runtime models](../reference/architecture.md) for the implementation.

## Assign a unique ticket with fetch-and-add

A counter is more useful if its old values are results, not just a final total. The previous value is a unique ticket because each fetch-and-add advances the same box indivisibly. This is the pattern checked by the repository's `tests/unit/atomic-threads.scm`.

```scheme doc-run
(import (scheme base) (scheme write) (npl atomic) (npl thread))

(define next-ticket (make-atomic-fxbox 0))
(define (ticket) (atomic-fxbox+/fetch! next-ticket 1 (memory-order relaxed)))
(define (collect-tickets) (list (ticket) (ticket) (ticket)))

(define first (make-thread collect-tickets))
(define second (make-thread collect-tickets))
(thread-start! first)
(thread-start! second)
(define issued (append (thread-join! first) (thread-join! second)))
(define seen (make-vector 6 #f))
(for-each
  (lambda (n)
    (when (vector-ref seen n) (error "duplicate ticket" n))
    (vector-set! seen n #t))
  issued)
(write (list (atomic-fxbox-ref next-ticket) seen))
(newline)
;; (6 #(#t #t #t #t #t #t))
```

The test deliberately ignores interleaving. The counter protects ticket allocation only, not anything you may associate with the ticket afterward. `relaxed` is enough for that single-location invariant and the join publishes the worker results to the caller. If you need to publish related data to another live task, use the publication pattern below.

### Update flags packed in a fixnum

A fixnum box can hold a bit mask when readers only need to observe flags. Starting from `8`, `(atomic-fxbox-ior/fetch! state 6)` returns `8` and stores `14`. `(atomic-fxbox-xor/fetch! state 2)` returns `14` and stores `12`. `atomic-fxbox-and/fetch!` keeps selected bits. Prefer readable field names or an atomic pair if flags are no longer independent. Arithmetic updates check for overflow and leave the box unchanged on error; they do not promote the boxed integer to a bignum.

## Claim a one-way latch with an atomic flag

A flag is useful when one caller needs to claim a one-way event. `test-and-set!` returns the **old** boolean. Resetting it has consequences: a later caller can claim it again. Below the results are gathered only after both workers finish.

```scheme doc-run
(import (scheme base) (scheme write) (npl atomic) (npl thread))

(define claimed (make-atomic-flag))
(define (claim) (if (atomic-flag-test-and-set! claimed) 0 1))
(define a (make-thread claim))
(define b (make-thread claim))
(thread-start! a)
(thread-start! b)
(write (+ (thread-join! a) (thread-join! b)))
(newline)
(atomic-flag-clear! claimed)
(write (claim))
(newline)
;; 1
;; 1
```

Do not turn this into an application spinlock. It does not park waiters, recover from an owner's failure, or ensure fair progress. A mutex is the ordinary tool for a protected critical section. If a winning claim means that a task **started** work, use another state or a join to tell whether it **finished**.

## Replace a value only if it is still the one you observed

A box holds any Scheme value. `atomic-box-set!` stores without returning the previous object; `atomic-box-swap!` unconditionally replaces and returns it. Compare-and-swap is useful when a stale or equal-looking value should not replace the current one. It compares with `eq?`, not `equal?`.

```scheme doc-run
(import (scheme base) (scheme write) (npl atomic))

(define initial (list 'draft))
(define equal-but-separate (list 'draft))
(define next (list 'published))
(define state (make-atomic-box initial))

(define wrong (atomic-box-compare-and-swap! state equal-but-separate next))
(write (list (eq? wrong equal-but-separate) (eq? (atomic-box-ref state) initial)))
(newline)
(define observed (atomic-box-compare-and-swap! state initial next))
(write (list (eq? observed initial) (eq? (atomic-box-ref state) next)))
(newline)
;; (#f #t)
;; (#t #t)
```

Do not test the result merely for truth: the result is the observed object, which can itself be `#f`. For a retry loop, read the old object, compute a pure candidate, attempt CAS, and retry after a stale observation. Keep side effects outside that loop. CAS cannot detect that a location changed from A to B and back to A; if that matters, store a version with the value or use a lock.

## Keep a version and payload together

Use an atomic pair when consumers need both fields from the same observation. Separately reading a version and payload from two boxes could combine different updates. This example adapts the pair cases from `tests/unit/atomic.scm`.

```scheme doc-run
(import (scheme base) (scheme write) (npl atomic))

(define snapshot (make-atomic-pair 0 'draft))
(define (show thunk)
  (write (call-with-values thunk list))
  (newline))

(show (lambda () (atomic-pair-swap! snapshot 1 'ready)))
(show (lambda ()
        (atomic-pair-compare-and-swap! snapshot 0 'draft 2 'failed)))
(show (lambda ()
        (atomic-pair-compare-and-swap! snapshot 1 'ready 2 'sent)))
(show (lambda () (atomic-pair-ref snapshot)))
;; (0 draft)
;; (1 ready)
;; (1 ready)
;; (2 sent)
```

The failed and successful CAS return the same observed pair here; distinguish them by comparing both observed fields to the expected ones. `atomic-pair-set!` is unconditional, `swap!` returns the old pair, and `ref` gives one snapshot as two values. An atomic pair is an opaque object, not a cons cell. For larger state, consider an immutable snapshot in a box or a mutex.

## Publish work with release and acquire

Use the default sequentially consistent order until a narrower order has a clear job. In the following one-producer, one-consumer example, the producer constructs data first, then publishes the object with a release store. The reader processes the data only after an acquire load observes that store.

```scheme doc-run
(import (scheme base) (scheme write) (npl atomic) (npl thread))

(define slot (make-atomic-box #f))
(define receiver
  (make-thread
    (lambda ()
      (let wait ()
        (let ((payload (atomic-box-ref slot (memory-order acquire))))
          (if payload
              (list (car payload) (cdr payload))
              (begin (thread-yield!) (wait))))))))
(thread-start! receiver)
(atomic-box-set! slot (cons 'rows 3) (memory-order release))
(write (thread-join! receiver))
(newline)
;; (rows 3)
```

The consumer never mutates the published object and the producer does not change it after publication. This short example uses yielding polling to make the handoff visible. Use a condition variable or a queue for long waits. A release store does not guarantee a reader has already seen it, and an acquire load that still sees the initial value has not received the payload.

| Order | Typical role |
| --- | --- |
| `sequentially-consistent` | Default; includes a single total order for SC operations. |
| `relaxed` | Atomicity of this location only, as in ticket allocation. |
| `release` | Publish prior writes with an atomic store or applicable read-modify-write. |
| `acquire` | Consume publication with a load or applicable read-modify-write. |
| `acquire-release` | Both sides of a read-modify-write protocol. |

The operation validates which orders it accepts; use `(memory-order name)` to spell the order. `atomic-fence` requires an explicit order and works in concert with operations on an atomic object; it does not turn an ordinary field into an atomic variable. Avoid replacing a working publication protocol with standalone fences without a concrete reason.

## Know which cost you are buying

Native and virtual threads can share these objects. NPL uses scalar fast paths for supported non-default orders, but pairs, fences, and sequentially consistent scalar operations use a shared ordering domain and are not promised to be lock-free. `NPL_ATOMIC_FORCE_LOCKED=1` is useful when comparing the fallback against the ordinary implementation. Re-run the same workload in both modes and check the same output before comparing performance.

For the full range of operations and return values, cross-check [SRFI 230](https://srfi.schemers.org/srfi-230/srfi-230.html) and the existing `tests/unit/atomic.scm` and `tests/unit/atomic-threads.scm`. Try extending the ticket example to use virtual workers and verify the uniqueness invariant again, rather than expecting an identical interleaving.
