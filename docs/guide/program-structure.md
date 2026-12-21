# Records, multiple values, and errors

A record gives a value a name and a small set of fields. Use multiple values when a procedure needs to return several results to its immediate caller without introducing a persistent data type. Use an error when the procedure cannot satisfy its contract.

## Parse a reading

Save as `reading.scm` and run `npli reading.scm`:

```scheme
(import (scheme base) (scheme write))

(define-record-type <reading>
  (make-reading sensor value)
  reading?
  (sensor reading-sensor)
  (value reading-value))

(define (parse-reading sensor text)
  (let ((number (string->number text)))
    (if (real? number)
        (values (make-reading sensor number) 'ok)
        (error "expected a real reading" sensor text))))

(define (show-reading sensor text)
  (guard (condition
           ((error-object? condition)
            (display (error-object-message condition))
            (newline)))
    (let-values (((reading status) (parse-reading sensor text)))
      (write (list (reading-sensor reading) (reading-value reading) status))
      (newline))))

(show-reading 'outside "21")
(show-reading 'outside "offline")
```

The first line is `(outside 21 ok)`. The second is `expected a real reading`. The record's constructor, predicate, and field accessors are declared explicitly; no mutator is generated because none was declared.

`let-values` binds the two results separately; `call-with-values` lets you send them directly to another procedure. `guard` handles the expected error-object case and leaves unmatched conditions to propagate. At a resource boundary, pair acquisition with cleanup on both normal and nonlocal exits; see [I/O](io.md) and [dynamic scope](control.md).

## Give a mutable field an explicit contract

```scheme doc-run
(import (scheme base) (scheme write))

(define-record-type <queue-state>
  (%make-state pending limit)
  queue-state?
  (pending queue-pending set-queue-pending!)
  (limit queue-limit))

(define (enqueue-count! state)
  (let ((next (+ 1 (queue-pending state))))
    (if (> next (queue-limit state))
        (values #f 'full)
        (begin (set-queue-pending! state next) (values #t 'accepted)))))

(define q (%make-state 0 1))
(write (call-with-values (lambda () (enqueue-count! q)) list))
(newline)
(write (call-with-values (lambda () (enqueue-count! q)) list))
(newline)
(write (queue-pending q))
(newline)
;; (#t accepted)
;; (#f full)
;; 1
```

An expected “full” result is not exceptional and leaves the state unchanged. A mutator is a separate binding that can be kept private in a [library](libraries.md). Expose controlled operations rather than letting every caller change record fields. The example is not synchronized: wrap the check and update under the same mutex if the state will be shared. That is a stronger invariant than making only the write atomic.

### Sequence effects around multiple values

Use `let*-values` when one result drives the next acquisition; `let-values` does not make sibling bindings visible in each other's initializers. A list is one value, while `(values x y)` supplies two to a continuation. A producer passed to `call-with-values` must be a thunk; call it inside the thunk instead of evaluating it early in argument position. If you need to store multiple outputs for later use, collect them explicitly into a list, vector, or record.

### Decide which errors a boundary owns

Test the predicate you own, inspect its fields, and leave unrelated errors alone. Catching everything and returning `#f` conflates “not found,” malformed input, and programmer mistakes. Prefer to add context once at the boundary that knows it; use [Control](control.md) for a continuable raise or a compound condition with several independently useful parts.
