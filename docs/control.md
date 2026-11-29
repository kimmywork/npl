# Control features (SRFI 226 prototype)

`(npl control)` implements the first SRFI 226 control layer: continuation
prompts, `abort-current-continuation`, non-composable and composable
continuations, `call-in-continuation`/`call-in`/`return-to`, continuation
barriers, continuation predicates, `unwind-protect`, derived `reset`/`shift`,
and continuation marks. Component libraries and singular SRFI aliases are
available:

```scheme
(import (except (scheme base) call/cc call-with-current-continuation)
        (npl control))

(import (srfi 226 prompt))             ; prompts and violations
(import (srfi 226 continuation))       ; continuation kinds
(import (srfi 226 shift-reset))        ; reset / shift
(import (srfi 226 inspection))         ; continuation predicates
(import (srfi 226 parameter))          ; parameter kinds and parameterizations
(import (srfi 226 fluid))              ; fluids (except (scheme base) set!)
(import (srfi 226 thread-local))       ; thread locals
(import (srfi 226 continuation-mark))  ; continuation marks
```

The component export is a **T4-A/T4-B prototype**, not a complete SRFI 226
release. The composite `(srfi 226)` and the `srfi-226` feature are deliberately
not advertised yet.

## Import conflict

SRFI 226 redefines `call/cc` and `call-with-current-continuation` as ordinary
procedures so they can be wrapped and inspected. `(scheme base)` exports the
primitive control operators under the same names, so an importing program must
exclude one set:

```scheme
(import (except (scheme base) call/cc call-with-current-continuation)
        (npl control))
```

## Prompts and aborts

```scheme
(define tag (make-continuation-prompt-tag 'work))

(call-with-continuation-prompt
  (lambda ()
    (+ 1 (abort-current-continuation tag 'cancel)))
  tag
  list)                                  ; => (cancel)
```

The default abort handler reinstalls the prompt and calls the thunk passed to
`abort-current-continuation`. A custom handler receives the abort objects. A
missing tag raises a `continuation-violation?` condition whose prompt tag is
available through `continuation-violation-prompt-tag`.

`(default-continuation-prompt-tag)` is a zero-argument procedure returning the
singleton default tag; `continuation-prompt-tag?` recognizes both explicit and
default tags.

## Non-composable and composable continuations

```scheme
(+ 1 (reset (* 2 (shift k 4))))          ; => 5
(+ 1 (reset (* 2 (shift k (k 4)))))      ; => 9
(+ 1 (reset (* 2 (shift k (k (k 4))))))  ; => 17
```

`call-with-non-composable-continuation` cuts the current continuation back to
the nearest matching prompt and reinstates the captured prefix there.
`call-with-composable-continuation` appends the prefix to the current
continuation and returns its values to the caller. The reference examples that
distinguish the two kinds produce `990` and `6930` respectively and are part of
the acceptance suite.

`call/cc` and `call-with-current-continuation` from `(npl control)` return
inspected, non-composable continuations. `continuation?` and
`non-composable-continuation?` are backed by an explicit registry, so ordinary
procedures do not satisfy them.

## Parameter kinds, parameterizations, and `temporarily`

Two parameter APIs coexist deliberately:

- `(scheme base)` `make-parameter` / `parameterize` keep the SRFI 18/SRFI 39
  compatibility semantics. Each thread owns its binding chain; a binding
  created by another thread is shadowed by copy-on-write, and the shared
  default value is never written. Existing `(npl thread)` inheritance clones
  this chain at `make-thread` time.
- `(npl control parameters)` / `(srfi 226 parameter)` `make-parameter` is an
  SRFI 226 **ordinary** parameter. Its cells are shared through a
  parameterization, including across threads and foreign continuations.
  `make-thread-parameter` instead creates an **inheritable thread parameter**
  whose value belongs to the invoking logical thread.

`parameter?` recognizes both kinds. `parameterize` is the shared `(scheme
base)` expansion; the runtime selects the representation by parameter kind.
The SRFI 226 component's `make-parameter` is a procedure, not a syntax
binding. A program that imports both APIs must rename one of them (or use
`(except (scheme base) make-parameter)`).

An ordinary parameterization is a mapping from parameter objects to mutable
cells. Capturing with `current-parameterization` is shallow: the snapshot
records the exact current binding/cell-list heads and shares every existing
cell by identity; no cell is copied. Installing the snapshot again therefore
preserves in-place updates. A parameter first observed through a snapshot
gets a default cell in that snapshot, while the surrounding parameterization
stays isolated; the cell is remembered on the next installation.

```scheme
(define p (make-parameter 0))
(define ps (current-parameterization))
(call-with-parameterization ps (lambda () (p 1)))
(call-with-parameterization ps p)          ; => 1
(p)                                        ; => 0 outside the snapshot
```

Parameterize creates fresh cells for the parameters it binds. Leaving (by
normal return, raise, or continuation escape) restores the exact enclosing
parameterization object and legacy chain, not a clone, so continuation
re-entry sees the extent's own cells and mutations.

Creation-time inheritance differs by kind:

- a new thread created inside an explicit `parameterize` /
  `call-with-parameterization` shares that parameterization object, so
  ordinary cells are shared; a thread created under the private initial
  parameterization receives a fresh initial one, so a top-level `temporarily`
  mutation is not inherited;
- inheritable thread parameters and thread locals copy the creator's current
  cell value at `make-thread` / `make-virtual-thread` time, not at start;
  a non-inheritable thread local starts each thread from its initial value;
- a thread parameter always selects the invoking logical thread's cell, even
  when a parameterization captured on another thread is installed. A snapshot
  captured on the same logical thread also remembers that thread's
  thread-parameter cells (for example, a `parameterize` cell captured by a
  nested `current-parameterization`), so reinstalling it there restores them;
  a foreign thread keeps its own cell. Invoking a continuation after its
  source thread ended therefore works for ordinary shared cells and uses the
  invoker's thread cell. Virtual-thread save/restore carries both tables with
  the logical thread across carriers.

`temporarily` accepts any parameter-like procedure. Each entry and exit
exchanges the pending values with the current values through `dynamic-wind`;
a converter runs again when a value is installed, so a non-idempotent
converter can transform the restored value (the SRFI 226 `+1` example ends at
`3`, not the initial `2`).

### Synchronization contract

Ordinary cell values and legacy binding values use pointer-sized
acquire/release loads and stores; the slow write barrier takes the heap lock
and never allocates. A parameterization's cell list is extended by
compare-and-swap on the list head: allocation happens outside any lock, a
losing inserter retries against the winner's list, and one shared default cell
is published for concurrent first access. The chain order, cell identity and
GC barrier are preserved. Thread parameter/thread-local cells belong to one
logical thread and follow its save/restore; they are not shared mutable state.
Lock order is parameter cell list (atomic, no mutex) before the heap lock in
the write barrier; no parameter path blocks while holding the heap lock, and
no allocation happens with a parameter lock held. `runtime/parameter_test`
runs concurrent snapshot installation, default-cell creation, legacy
clone-vs-set! and forced collections.

## Fluids

`(npl control fluids)` / `(srfi 226 fluid)` implements fluids on the shared
hygienic binding and assignment expansion:

```scheme
(import (except (scheme base) set! make-parameter)
        (npl control fluids))

(define-fluid counter 0)
(define-thread-fluid local 5)
(define-fluidified alias (fluid-parameter counter))

(set! counter (+ counter 1))               ; calls the parameter setter
(fluid-let ((counter 10) (local 20)) ...)
(fluid-let* ((counter 10) (alias (+ counter 1))) ...)
```

A bare fluid reference reads the parameter cell; operator position calls the
procedure stored in the cell; `set!` invokes the parameter setter. The
expander records the fluid as a hygienic value binding, so lexical shadowing,
renamed imports, prefixed imports and continuation re-entry use the same
binding/assignment path as ordinary variables. The evaluator has no
name-based fluid lookup. `define-fluid` creates an ordinary shared-cell
parameter, `define-thread-fluid` a thread parameter, and `define-fluidified`
associates a fluid with an existing parameter object. `fluid-let` is parallel
`parameterize`; `fluid-let*` evaluates each later expression with the earlier
bindings installed. Converter count and exceptions follow `parameterize`:
conversion happens before the extent is installed.

The component exports a fluid-aware `set!` syntax per the SRFI library list,
so import it with `(except (scheme base) set!)`. `fluid-parameter` is also
provided even though the specification's library listing omits it; it is the
supported way to obtain the associated parameter object.

## Thread locals

`(npl control thread-locals)` / `(srfi 226 thread-local)` provides
`make-thread-local`, `thread-local?`, `tlref` and `tlset!`. The optional
inheritable flag defaults to `#f`: a non-inheritable local starts every thread
from its initial value, while an inheritable local seeds a new thread from its
creator's current value; `tlset!` affects future children of the current
thread. Thread parameters use the same cell table with inheritable semantics.
Cell tables are per logical thread and follow native/virtual save/restore.

## Continuation marks

`(npl control marks)` / `(srfi 226 continuation-mark)` implement the SRFI 226
continuation-mark component over the shared semantic frames:

```scheme
(import (except (scheme base) call/cc call-with-current-continuation)
        (npl control)
        (npl control marks))

(define key (make-continuation-mark-key 'work))
(with-continuation-mark key 'value
  (continuation-mark-set-first #f key 'missing))    ; => value

(with-continuation-marks ((key 'a) (other 'b))
  (continuation-mark-set->list* #f (list key other) 'missing))

(call-with-immediate-continuation-mark key values 'absent)
```

- Syntax: `with-continuation-mark`, `with-continuation-marks`.
- Queries: `continuation-marks`, `current-continuation-marks`,
  `continuation-mark-set?`, `continuation-mark-set->list`,
  `continuation-mark-set->list*`, `continuation-mark-set->iterator`,
  `continuation-mark-set-first`.
- Keys: `make-continuation-mark-key`, `continuation-mark-key?`; any object is
  also a valid key.  Keys are identity keys (two printed names are distinct),
  and the hidden identity cell keeps two generated keys unequal under
  `equal?`.
- The prompt condition types (`&continuation`,
  `make-continuation-violation`, `continuation-violation?`,
  `continuation-violation-prompt-tag`) are re-exported by this component, so
  the marks and prompt sublibraries share one violation type.

Marks attach to compiler-emitted semantic frames (`NplContinuationSegment`).
A frame stores a persistent `(key . value)` list with identity-key
replacement; a tail `with-continuation-mark` copies the current frame with a
new mark list, while a non-tail continuation gets a fresh frame.  Same-key
replacement in a tail loop therefore keeps a constant number of frames and
one mark entry.  Frames are immutable, so `continuation-marks` snapshots and
multi-shot/composable invocations keep the marks captured at their creation
point.

Queries walk the captured segment chain up to the requested prompt.  The
delimiter is decided from each frame's origin prompt, so a prompt separates
marks even when helper activations or copy-on-write nodes mean the delimiter's
origin segment object is not a direct parent of the query frame.  The default
prompt covers the whole chain; a fresh tag with no delimiter raises a
continuation violation.  `list*` and `iterator` preserve nearest-first frame
order, one vector per frame that has at least one requested key, with the
absent-value argument for missing keys.

The following runtime-created transitions now install a semantic frame for
captures inside their thunks: wind before/after thunks, parameter converters,
and promise force steps.  Native and evaluated code share the frame, mark
list and continuation objects.

## Implementation boundary

The compiler now emits an explicit **continuation segment** at every
non-direct user procedure call boundary while a prompt is active. A segment
wraps the local CPS continuation and records its semantic parent, a stable
frame id, and the nearest enclosing prompt. The chain is the shared
compiler/evaluator representation used by prompts and barriers:

- `NplDynamicContext` captures the current segment and the prompt chain;
  the existing wind/context transfer reinstates both on the invoking thread;
- `NplThreadContext` roots the current segment, and virtual-thread
  save/restore carries it with the other dynamic state;
- a prompt frame records its origin segment and a barrier flag;
- each segment also carries persistent continuation-mark metadata; frame
  copies keep their id, so tail marks replace in place while snapshots and
  captured continuations keep the old list;
- `NplDynamicContext`, wind frames, virtual-thread save/restore and the wind
  transition carry the evaluator's effective mark-scope frame alongside the
  segment chain; the evaluator adapter restores it around helper calls;
- `call/cc` capture and invocation go through the segment wrapper, so a
  captured prefix retains non-tail frame boundaries rather than an opaque
  one-piece closure;
- the evaluator's native control operators use the same captured-continuation
  and wind-transfer path.

Prompts and composable invocation still use **runtime prompt frames** plus a
per-thread one-shot meta-continuation override:

- a prompt frame holds its tag, handler, escape/terminal continuation, outer
  return continuation, origin segment, and barrier flag; the frame chain lives
  in `NplThreadContext`, is captured by `NplDynamicContext`, and is reinstated
  by the existing wind/context transfer;
- invoking a composable continuation installs the invoker's continuation as a
  one-shot override in the invoking thread's runtime context, then applies the
  captured prefix on the **same logical thread**;
- the delimiter's outer prompt link is spliced to the invoking prompt chain
  for the duration of the activation. The captured prefix keeps its own winds,
  handlers, parameters and inner prompts, while the invoking continuation's
  prompts remain visible: `continuation-prompt-available?` sees them, aborts
  to their tags reach their handlers, and the delimiter remains the nearest
  same-tag prompt;
- when the prefix reaches the prompt terminal, it consumes the override,
  removes the splice and returns its values to the invoker; the invoker's
  later return through the same prompt uses the ordinary terminal;
- non-composable invocation installs the nearest cut prompt's escape as the
  override, so the prefix is reinstated at that cut point;
- virtual-thread save/restore carries the prompt chain and overrides with its
  other dynamic state.

This removes the earlier helper-native-thread re-entry and the user-visible
`thread-specific` override. Logical thread identity is preserved, virtual
workers are not blocked by a carrier join, outer winders are not re-entered by
a cross-thread transfer, and multiple values/multi-shot composition use the
same path. Prompt frames survive a captured `call/cc`, and
`tests/unit/control-virtual.npl` exercises 990/6930, `reset`/`shift`,
barriers and call-in inside virtual threads on M=1 and M=4 carriers.

Continuation barriers are prompt frames with an inaccessible tag and a barrier
mark. Capture records the prompt prefix; a non-composable invocation rejects a
jump that would reinstate a barrier frame absent from the invoker's current
chain, while outward escapes remain allowed. A composable capture whose prefix
contains a barrier raises a continuation violation. Barrier identity is frame
identity, not a depth counter.

`call-in-continuation` uses a control packet. The captured continuation first
performs its normal dynamic-context transfer; the generated continuation then
installs this activation's prompt override in the *target* environment and
either delivers the packet's values to the saved successor or calls the
supplied procedure with that successor. `call-in` and `return-to` are the
non-composable conveniences. Composable call-in uses the invocation's
`return-k`, so the captured prefix's terminal returns to the caller while the
procedure itself runs at the capture point. Every invocation has an independent
return relation; captured descriptions are immutable.

`prompt_overrides` is part of `NplDynamicContext`. A non-local exit transfers to
its target context and drops overrides that belonged to the abandoned
activation; an aborted composition therefore leaves no pending override for a
later invocation. Installing the override after the transfer (rather than
before) is what makes that lifecycle correct.

User-visible continuations are runtime `BOX_CONTINUATION` objects carrying
their kind, origin prompt, tag, prompt prefix and graft entry. Compiled code and
evaluated library instances therefore share continuation identity and
predicates; there is no per-library strong registry retaining discarded
wrappers.

Each program, native thread and virtual thread installs a runtime default
prompt at its initial continuation. The root prompt stores the dynamic
environment outside itself. An abort to the default root performs the normal
wind/context transfer first, so intervening `dynamic-wind` after thunks run
and the default handler sees the root parameters, handlers and prompt chain;
the handler's result then completes the program or thread. Generated main runs
under `npl_program_run`, whose C landing pad also unwinds a root abort raised
inside a nested synchronous callback (for example a hash/equivalence
procedure). Native threads complete through their termination jump and virtual
threads through the carrier's mount landing pad; a single value is the join
result and zero/multiple values arrive as the runtime values object. Full R7RS
`call/cc` remains undelimited: installing the default prompt does not silently
change existing `call/cc` behavior.

Remaining T4-C+ limits:

- evaluated user closures are direct-style native procedures, not
  compiler-emitted CPS segments.  The shared runtime continuation objects,
  prompt frames and native control operators cover capture/invocation across
  the native/evaluated boundary.  The evaluator mark adapter installs an
  effective mark frame and restores it across helper calls, so ordinary
  evaluator marks, immediate lookup, captured snapshots, wind/converter/
  promise captures and tail replacement match compiled code.  Non-tail call
  frames introduced by evaluator helper activations are not always distinct
  mark frames, so `continuation-mark-set->list*`/`->iterator` frame grouping
  for evaluated code can merge frames that compiled code separates.  The
  compiler suite covers the exact native grouping; the common fixture covers
  the evaluated value-level surface;
- the interactive REPL uses the process root prompt; a per-evaluation REPL
  default boundary belongs with the later initial-continuation work;
- evaluated non-tail helper activations can still merge mark frames that
  compiled code keeps distinct; the native suite covers exact grouping and
  the evaluated value-level surface is covered by the common fixture;
- promises, condition payloads and the SRFI 226 thread/time/interrupt
  adapters remain future increments. Parameters, parameterizations, fluids,
  thread locals and continuation marks are implemented as described above.
  The promise force step installs a semantic frame so marks and captures
  inside a forced thunk are visible; the full promise result/arbitration state
  machine remains T4-E work.

The frontend/backend segment and mark emission changes the compiler's own
emitted SSA.  The merged C+D sources were relayed once with the
codegen-transient mode of `tools/update_current_ssa.sh --relay-codegen`;
the installed seed is gen2 with `gen2 == gen3` (449,882 lines, SHA-256
`44a6a958…`).  The permanent bootstrap compiler, stage0 and
`bootstrap/runtime/` are untouched.

## Verification

- `src/compiler/tests/control.npl` — all current exports, prompt/abort,
  custom/default handlers, missing tags, prompt frames captured by `call/cc`,
  `reset`/`shift`, multi-shot composition, 990/6930, predicates, multiple
  values, `dynamic-wind`, `unwind-protect`, barrier escape/rejection,
  `call-in-continuation`/`call-in`/`return-to`, composable call-in, default
  prompt captures and aborted-activation cleanup.
- `src/compiler/tests/control-parameters.npl` — parameter snapshots,
  `call-with-parameterization`, `temporarily`, restoration on raise and
  continuation exit.
- `src/compiler/tests/control-marks.npl` — 28 assertions: mark sets,
  list/list*/iterator/first, absent values, identity and duplicate keys,
  tail replacement/frame-id stability, non-tail accumulation, immediate
  versus outward lookup, delimiter filtering and missing-tag violations,
  captured snapshots, composable multi-shot use, wind/parameter-converter/
  promise captures, apply/values, direct calls, mutual tail recursion,
  native/evaluated interop and a GC-stress loop.
- `tests/fixtures/control-marks` — deterministic nplc/npli differential
  surface through `(npl control marks)` and the
  `(srfi 226 continuation-mark)` alias.
- `tests/unit/control-parameter-kinds.npl`,
  `control-parameter-snapshot.npl` and `control-parameter-virtual.npl` —
  ordinary shared cells, inheritable thread parameters, creation-time
  inheritance, foreign continuation invocation after source-thread
  termination, snapshot default/thread cells, and virtual migration on
  M=1/M=4 carriers.
- `tests/unit/control-fluids.npl` and `control-fluids-imports.npl` — fluid
  definitions, fluid `set!`, lexical shadowing, parallel/sequential binding,
  converter count and exceptions, continuation re-entry, thread fluids and
  renamed imports.
- `runtime/parameter_test.c` — concurrent snapshot cell creation,
  clone-vs-set! synchronization and forced collections.
- `tests/unit/control-virtual.npl` — composition, `reset`/`shift`, barriers
  and call-in inside virtual threads on M=1 and M=4 carriers.
- `tests/unit/control-default-prompt.npl` — program, native-thread and
  virtual-thread default prompt roots, omitted-tag captures and default
  handler aborts.
- `tests/unit/control-b0.npl` — single-value root return, root abort unwind and
  handler result for native/virtual threads, root abort across a synchronous
  hash callback, parameterization cell persistence, and the program-level root
  landing pad.
- `tests/fixtures/control`, `tests/fixtures/control-parameters`,
  `tests/fixtures/control-parameter-kinds` and
  `tests/fixtures/control-fluids` — deterministic nplc/npli surface through
  all component aliases, including barrier, call-in, parameter-kind and fluid
  cases.
- `runtime`/thread gates are unchanged and run in the normal full gate.
