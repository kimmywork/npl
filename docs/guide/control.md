# Control Operators (SRFI 226)

NPL implements [SRFI 226](https://srfi.schemers.org/srfi-226/srfi-226.html) control operators,
providing both the composite `(srfi 226)` library (advertising the `srfi-226`
feature) and each individual R7RS component library:

| Component | NPL Library | Purpose |
|---|---|---|
| `(srfi 226 prompt)` | `(npl control prompts)` | Prompt tags, `call-with-continuation-prompt`, `abort-current-continuation` |
| `(srfi 226 continuation)` | `(npl control continuations)` | Delimited/composable/non-composable continuations, `call-in-initial-continuation`, barriers, `dynamic-wind`, `unwind-protect` |
| `(srfi 226 inspection)` | `(npl control inspection)` | `continuation?`, `non-composable-continuation?` |
| `(srfi 226 shift-reset)` | `(npl control shift-reset)` | `reset`, `reset-at`, `shift`, `shift-at` |
| `(srfi 226 continuation-mark)` | `(npl control marks)` | Tail-preserving continuation marks and mark-set queries |
| `(srfi 226 parameter)` | `(npl control parameters)` | Ordinary and thread parameters, first-class parameterizations, `temporarily` |
| `(srfi 226 fluid)` | `(npl control fluids)` | `define-fluid`, `define-thread-fluid`, `fluid-let`, `fluid-let*`, `fluid-parameter` |
| `(srfi 226 thread-local)` | `(npl control thread-locals)` | Per-logical-thread cells (`make-thread-local`, `tlref`, `tlset!`) |
| `(srfi 226 promise)` | `(npl control promises)` | Concurrent, parameterization-capturing multi-value promises |
| `(srfi 226 condition)` | `(npl control conditions)` | Compound conditions and standard condition predicates/accessors |
| `(srfi 226 exception)` | `(npl control exceptions)` | `with-exception-handler`, `exception-handler-stack`, `raise`, `raise-continuable`, `guard` |
| `(srfi 226 time)` | `(npl control time)` | `current-time`, `time?`, `seconds+` |
| `(srfi 226 thread)` | `(npl control threads)` | Multi-value `thread-join!`, absolute timeouts, `current-interrupt-level`, `thread-interrupt!` |

## Prompts and Delimited Continuations

```scheme
(import (scheme base) (srfi 226 prompt) (srfi 226 shift-reset))

(define tag (make-continuation-prompt-tag 'exit))

(call-with-continuation-prompt
  (lambda ()
    (+ 1 (abort-current-continuation tag 41)))
  tag
  (lambda (v) (+ v 1))) ; => 42

(reset (+ 10 (shift k (k (k 5))))) ; => 25
```

- **Non-composable continuations** (`call/cc`, `call-with-non-composable-continuation`)
  cut the current continuation back to the nearest matching prompt and reinstate
  the captured prefix there.
- **Composable continuations** (`call-with-composable-continuation`) append the
  captured prefix to the invoking continuation and return its values to the
  caller; multi-shot activations remain independent.
- **Continuation barriers** (`call-with-continuation-barrier`) prevent jumping
  into a barrier that is not active in the invoking continuation while allowing
  outward escapes.
- **Initial continuations** (`call-in-initial-continuation`) execute a thunk
  inside an isolated prompt chain and barrier, hiding the caller's prompts and
  control state.

## Continuation Marks

```scheme
(import (scheme base) (srfi 226 continuation-mark))

(define key (make-continuation-mark-key 'trace))

(with-continuation-mark key 'outer
  (with-continuation-mark key 'inner
    (continuation-mark-set->list (current-continuation-marks) key)))
; => (inner) — tail mark replaces outer mark in constant space
```

Tail-position `with-continuation-mark` replaces any existing mark for the same
key on the current frame without growing the continuation; non-tail marks stack
and are returned in innermost-first order.

## Parameters, Fluids, and Thread Locals

- **`(srfi 226 parameter)`**:
  - `make-parameter` creates an **ordinary parameter** whose cells are shared
    across threads and continuations that install the same parameterization
    (`current-parameterization` / `call-with-parameterization`).
  - `make-thread-parameter` creates an inheritable per-logical-thread parameter.
  - `temporarily` dynamically swaps values on any parameter-like procedure.
  - `(scheme base)`'s `make-parameter` retains R7RS/SRFI 39 per-thread
    copy-on-write semantics.
- **`(srfi 226 fluid)`**: lexical syntax (`define-fluid`, `define-thread-fluid`,
  `fluid-let`, `fluid-let*`, `fluid-parameter`) over parameter objects.
- **`(srfi 226 thread-local)`**: per-logical-thread cells (`make-thread-local`,
  `tlref`, `tlset!`) that follow virtual-thread migration across carriers.

## Promises, Conditions, and Exceptions

- **`(srfi 226 promise)`** captures the active parameterization at `delay`,
  forces inside a continuation barrier, and atomically commits zero or more
  values or a raised exception via `(npl atomic)` without holding a lock across
  user code. `delay-force` forces tail chains in bounded space. R7RS
  `(scheme lazy)` promises remain unchanged.
- **`(srfi 226 condition)`** and **`(srfi 226 exception)`** provide compound
  conditions (`condition`, `simple-conditions`, `&message`, `&who`,
  `&irritants`, `&serious`, `&violation`, `&assertion`,
  `&implementation-restriction`, `&non-continuable`) alongside
  `with-exception-handler`, `exception-handler-stack`, `raise`,
  `raise-continuable`, and `guard`.

## Time, Threads, and Interrupts

- **`(srfi 226 time)`** exports `current-time`, `time?`, and `seconds+`.
- **`(srfi 226 thread)`** adapts `(npl thread)` with multiple-value
  `thread-join!`, strict absolute-`time`-or-`#f` timeouts, SRFI 226 thread
  condition predicates/accessors, nested `current-interrupt-level` masking
  (`disable-interrupts!` / `enable-interrupts!`), and `thread-interrupt!`
  (which wakes blocked condition-variable waiters without clobbering
  `thread-specific`). See [thread.md](thread.md) for the underlying native and
  virtual thread models.
