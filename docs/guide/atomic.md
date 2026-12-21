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
