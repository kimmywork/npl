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

## Capture a continuation, not a result

A continuation describes what remains to be done with the value at a point in the program. In `(+ 10 HERE)`, the immediate remaining work is adding ten. `call/cc` passes that continuation to a procedure. Calling it supplies the value at the capture site and discards the continuation of the call to that continuation.

```scheme doc-run
(import (scheme base) (scheme write))

(define (first-negative values)
  (call/cc
    (lambda (return)
      (for-each (lambda (x) (when (< x 0) (return x))) values)
      #f)))

(write (list (first-negative '(2 5 -3 -9))
             (first-negative '(2 5 9))))
(newline)
(write (+ 10 (call/cc (lambda (k) (+ 100 (k 2))))))
(newline)
;; (-3 #f)
;; 12
```

The call to `return` exits the traversal even though it occurs inside a callback. In the arithmetic example, `k` feeds `2` into the surrounding `+ 10`. The inner `+ 100` never finishes. If the callback instead returned `2` normally, the result would also be `12`, but no work in the callback would have been abandoned. Favor an ordinary loop or return value when it expresses the same control flow; continuations matter when the code that decides to leave is several calls away.

## Route nonlocal exits to an explicit boundary

A prompt installs a boundary and a handler under a tag. An abort finds the nearest active prompt **with that tag**, unwinds intervening extents, and invokes the handler. Two tags with the same diagnostic name are distinct objects.

```scheme doc-run
(import (scheme base) (scheme write) (srfi 226 prompt))

(define request (make-continuation-prompt-tag 'request))
(define inner (make-continuation-prompt-tag 'request))
(define log '())
(define result
  (call-with-continuation-prompt
    (lambda ()
      (call-with-continuation-prompt
        (lambda ()
          (dynamic-wind
            (lambda () (set! log (cons 'open log)))
            (lambda () (abort-current-continuation request 404 'missing))
            (lambda () (set! log (cons 'close log)))))
        inner
        (lambda args 'wrong-handler)))
    request
    list))
(write (list result (reverse log)))
(newline)
(write (call-with-continuation-prompt
         (lambda () (abort-current-continuation request (lambda () 'retried)))
         request))
(newline)
;; ((404 missing) (open close))
;; retried
```

With an explicit handler, the abort arguments become that handler's arguments. The default handler instead expects a single thunk and invokes it under a reinstated prompt, useful for an operation that needs to restart under the same boundary. An unmatched tag is a continuation violation; the diagnostic name does not make a tag global. Aborts should carry a result intended for the prompt, not substitute for reporting arbitrary exceptions to callers.

## Compare composable and non-composable captures

Capture a prefix up to a prompt. A **non-composable** capture replaces the current prefix up to a matching prompt when invoked. A **composable** capture acts like a procedure that runs the saved prefix and returns to the invocation site.

```scheme doc-run
(import (scheme base) (scheme write)
        (srfi 226 prompt)
        (only (srfi 226 continuation)
              call-with-composable-continuation
              call-with-non-composable-continuation)
        (srfi 226 inspection))

(define tag (make-continuation-prompt-tag 'arithmetic))

(define (attempt capture)
  (call-with-continuation-prompt
    (lambda ()
      (+ 10
         (capture
           (lambda (k)
             (call-with-continuation-prompt
               (lambda () (* 2 (k 3)))
               tag))
           tag)))
    tag))

(write (list (attempt call-with-composable-continuation)
             (attempt call-with-non-composable-continuation)))
(newline)
(write (call-with-continuation-prompt
         (lambda ()
           (call-with-composable-continuation
             (lambda (k) (list (continuation? k)
                               (non-composable-continuation? k)))
             tag))
         tag))
(newline)
;; (36 23)
;; (#t #f)
```

For the composable case, `(k 3)` runs the captured `(+ 10 ...)` and yields `13` to multiplication. The outer capture then returns `26`, and the original pending addition runs too. For the non-composable case, invoking `k` replaces the multiplication at the inner delimiter, leaving `13` as that prompt's value; the original pending addition makes `23`. The extra delimiter is deliberate: it gives both variants an explicit invocation boundary.

The continuation component also provides `return-to` to pass a value explicitly and `call-in-continuation` to execute a thunk in the target control context. `call-in-initial-continuation` starts under an isolated prompt chain. A continuation barrier allows outward escapes but rejects later attempts to jump into a protected extent that is no longer active.

```scheme doc-run
(import (except (scheme base) call/cc call-with-current-continuation)
        (scheme write) (srfi 226 prompt)
        (only (srfi 226 continuation)
              call/cc call-in-continuation call-in-initial-continuation
              continuation-prompt-available?))

(define tag (make-continuation-prompt-tag 'outer))
(write
  (call-with-continuation-prompt
    (lambda ()
      (list (continuation-prompt-available? tag)
            (call-in-initial-continuation
              (lambda () (continuation-prompt-available? tag)))))
    tag))
(newline)
(write
  (call/cc
    (lambda (k)
      (call-in-continuation k (lambda () (* 2 21))))))
(newline)
;; (#t #f)
;; 42
```

In the first case the prompt is active around the caller but not in the initial continuation. In the second, the thunk runs in the target context and its result is delivered to the saved continuation. Use ordinary calls when dynamic context should remain unchanged.

## Use shift/reset when the captured work is itself useful

`reset` creates the delimiter. `shift` hands you a composable procedure for the context up to that delimiter and begins evaluating its body after dropping the original context. This makes the choice to discard, reuse, or repeat that context visible.

```scheme doc-run
(import (scheme base) (scheme write)
        (srfi 226 shift-reset) (srfi 226 prompt))

(define tag (make-continuation-prompt-tag 'choice))
(write (list (reset (+ 10 (shift k 5)))
             (reset (+ 10 (shift k (k 5))))
             (reset (+ 10 (shift k (k (k 5)))))
             (reset-at tag (+ 10 (shift-at tag k (list (k 1) (k 2)))))))
(newline)
;; (5 15 25 (11 12))
```

The first expression never uses `k`, so the addition disappears. Each `k` application in the following examples runs one copy of the addition. `reset-at` and `shift-at` choose a specific tag instead of the default delimiter. Try changing the pending operation to string construction; now `k` represents “finish assembling this message.” Each invocation **repeats** the captured work, including any effects. Do not iterate over a continuation that owns a file or transaction unless the lifetime rules explicitly support reentry.

## Clean up on escape and reject unsafe reentry

`dynamic-wind` runs the before thunk on entry or reentry and the after thunk on exit. Use it with reversible setup and teardown. A one-shot resource needs a different contract: the `with-resource` form from `(npl ffi)` releases once and does not recreate a handle on reentry.

```scheme doc-run
(import (except (scheme base) call/cc call-with-current-continuation) (scheme write)
        (only (srfi 226 continuation)
              call/cc call-with-continuation-barrier continuation-violation?))

(write (call/cc
         (lambda (out)
           (call-with-continuation-barrier (lambda () (out 'escaped))))))
(newline)
(write (guard (condition
                ((continuation-violation? condition) 'blocked))
         ((call-with-continuation-barrier (lambda () (call/cc values))) 'again)))
(newline)
;; escaped
;; blocked
```

The first continuation existed outside the barrier, so crossing out is allowed. The second would restore a point inside a barrier that has already returned. Rejecting that transition avoids treating a closed extent as still active.

## Handle an exception or resume a continuable raise

An exception handler is dynamically scoped. `with-exception-handler` installs a procedure while a thunk runs. For `raise-continuable`, the handler's return value is the result at the raising site. For `raise`, the handler must transfer control away, usually with `guard` or an explicit escape; returning normally is itself an error.

```scheme doc-run
(import (scheme base) (scheme write)
        (only (srfi 226 condition) condition make-message-condition
              make-who-condition message-condition? condition-message))

(define (read-limit configured)
  (if configured configured (raise-continuable 'missing-limit)))

(write (with-exception-handler
         (lambda (reason)
           (if (eq? reason 'missing-limit) 20 (raise reason)))
         (lambda () (+ 2 (read-limit #f)))))
(newline)
(write (guard (e
                ((message-condition? e) (condition-message e)))
         (raise (condition (make-who-condition 'read-limit)
                           (make-message-condition "invalid limit")))))
(newline)
;; 22
;; "invalid limit"
```

The first handler supplies a documented default; processing resumes at `read-limit`. The second operation has no usable result, so `guard` unwinds it and returns the message. SRFI 226 compound conditions let different handlers recognize different aspects of the same error. Test the condition predicate rather than parsing a formatted error string. Use the exception component when you also need to inspect `exception-handler-stack`; qualify its imports if the base bindings overlap.

## Attach context to an ongoing computation

A continuation mark is metadata attached to a semantic continuation frame. Use a private key to attach a request or trace identifier without passing it through every argument list. Nested non-tail calls retain outer marks; marking again in tail position replaces the previous mark for the same key on that frame.

```scheme doc-run
(import (scheme base) (scheme write) (srfi 226 continuation-mark))

(define trace (make-continuation-mark-key 'trace))
(define (marks)
  (continuation-mark-set->list (current-continuation-marks) trace))
(define (read-inner)
  (with-continuation-mark trace 'query (marks)))

(write (with-continuation-mark trace 'request (list (read-inner))))
(newline)
(write (with-continuation-mark trace 'request (read-inner)))
(newline)
;; ((query request))
;; (query)
```

The first outer frame is still needed to construct the list and keeps its mark; the second call is in tail position. Marks do not define evaluation policy and should not be used to pass ordinary mandatory inputs. Use `continuation-mark-set-first` for a nearest value, or inspect a captured continuation with `continuation-marks`.

## Choose parameter visibility and promise timing

The R7RS `parameterize` example at the start is usually enough for a setting scoped to a call. SRFI 226 adds first-class parameterizations and distinct ordinary/thread parameters. An ordinary parameter shares cells when the same parameterization is installed; a thread parameter inherits values but has a logical-thread-specific cell. `temporarily` swaps parameter-like values for a dynamic extent. A `fluid-let` is the same idea written with identifiers, and thread locals from `(srfi 226 thread-local)` store data by logical task rather than carrier.

```scheme doc-run
(import (except (scheme base) make-parameter parameterize)
        (scheme write) (srfi 226 parameter) (srfi 226 promise))

(define language (make-parameter 'en))
(define message
  (parameterize ((language 'fr))
    (delay (values (language) 'ready))))

(write (list (language) (call-with-values (lambda () (force message)) list)))
(newline)
(write (parameterize ((language 'de))
         (call-with-values (lambda () (force message)) list)))
(newline)
;; (en (fr ready))
;; (fr ready)
```

The SRFI 226 promise captures the parameterization at delay time and commits its result at force time. It can memoize multiple values or a raised exception. Concurrent force shares the committed outcome instead of running the thunk once per reader; the forcing thunk is not executed under a global user-code lock. Use `delay-force` for a tail chain of promises. These are SRFI 226 guarantees, not a blanket claim about every `(scheme lazy)` implementation.

For time and deadlines, see the adapter in [Threads](thread.md); for the component import map see [SRFI 226](../reference/srfis.md#srfi-226-components).

## Return to a saved point inside the same program form

An escape continuation is often used only once, while still inside the form that captured it. A saved continuation can instead reenter an extent. Here the first exit returns normally from the wind body, then the saved continuation reenters it once; an outer continuation stops the replay before it can loop.

```scheme doc-run
(import (scheme base) (scheme write))

(define trace '())
(define saved #f)
(define (record! item) (set! trace (cons item trace)))

(define result
  (call/cc
    (lambda (finish)
      (dynamic-wind
        (lambda () (record! 'enter))
        (lambda ()
          (let ((phase (call/cc (lambda (k) (set! saved k) 'first))))
            (record! phase)
            (when (eq? phase 'second) (finish 'done))))
        (lambda () (record! 'leave)))
      (saved 'second))))

(write (list result (reverse trace)))
(newline)
;; (done (enter first leave enter second leave))
```

Reentry does not roll back mutation: the log contains both visits. The new value replaces the result of the inner `call/cc`, and `dynamic-wind` runs the before and after thunks on the crossing. Keep the capture and reentry in one form when testing both execution modes; separate REPL inputs and `load` forms have interaction boundaries a compiled program does not share.

### Compare fluids and thread locals in a shared program

```scheme doc-run
(import (except (scheme base) set!)
        (scheme write) (srfi 226 fluid) (srfi 226 thread-local)
        (only (npl thread) make-thread thread-start! thread-join!))

(define-fluid request-mode 'normal)
(define scratch (make-thread-local 'initial))
(define (mode) request-mode)
(write (list (fluid-let ((request-mode 'preview)) (mode)) (mode)))
(newline)
(tlset! scratch 'parent)
(let ((worker (make-thread
                (lambda ()
                  (let ((before (tlref scratch)))
                    (tlset! scratch 'child)
                    (list before (tlref scratch)))))))
  (thread-start! worker)
  (write (list (thread-join! worker) (tlref scratch)))
  (newline))
;; (preview normal)
;; ((initial child) parent)
```

A fluid is dynamically rebound but written like a variable. `fluid-let` initializes bindings in parallel; `fluid-let*` allows a later initializer to see an earlier binding. Import the fluid `set!` explicitly when assigning to fluids. `define-thread-fluid` instead supplies the fluid syntax for a thread parameter, whose current value can be inherited. A simple thread-local slot starts from its initializer in a new logical thread and is separate from the parent's slot.

## Force the same delayed result in two workers

```scheme doc-run
(import (scheme base) (scheme write) (srfi 226 promise)
        (only (npl thread) make-thread thread-start! thread-join!))

(define result (delay (cons 'ready 42)))
(define left (make-thread (lambda () (force result))))
(define right (make-thread (lambda () (force result))))
(thread-start! left)
(thread-start! right)
(let* ((a (thread-join! left))
       (b (thread-join! right)))
  (write (list (eq? a b) a))
  (newline))
;; (#t (ready . 42))
```

The identity check distinguishes a shared committed value from two separately allocated equal pairs. To test failure, replace the delayed expression with `(error "not ready")` and use `guard` around each force in its worker. Repeated force raises the cached condition rather than silently returning a success.
