# Scope settings and control flow

Use `parameterize` for a temporary setting, `guard` for expected failures, and `dynamic-wind` for cleanup across nonlocal exits. Reach for a delimited prompt only when ordinary returns or error handling cannot express where control should resume.

## Set a value for one operation

```scheme
(import (scheme base) (scheme write))

(define prefix (make-parameter "app"))
(define (log-message message)
  (display (string-append (prefix) ": " message))
  (newline))

(parameterize ((prefix "import"))
  (log-message "loading"))
(log-message "ready")
```

This prints `import: loading`, then `app: ready`. The caller changes the setting for the dynamic extent of the body, including procedures it calls, without permanently mutating the default.

## Abort back to a prompt

```scheme
(import (scheme base) (scheme write) (srfi 226 prompt))

(define stop (make-continuation-prompt-tag 'stop))
(write
  (call-with-continuation-prompt
    (lambda () (+ 100 (abort-current-continuation stop 42)))
    stop
    (lambda (value) value)))
(newline)
```

This prints `42`, not `142`. The abort discards the pending addition and passes its argument to the matching prompt's handler. A private tag prevents unrelated prompts from intercepting the exit. Import only the component you need, particularly if it exports names also provided by `(scheme base)`.

See [SRFI 226 components](../reference/srfis.md#srfi-226-components) for prompts, marks, promises, parameters, and the thread adapter. SRFI 226's ordinary parameters can share cells by parameterization; they are not interchangeable with `(scheme base)` parameters across threads.
