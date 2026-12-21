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
