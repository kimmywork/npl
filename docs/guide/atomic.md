# Atomic Operations (SRFI 230)

`(npl atomic)` implements [SRFI 230](https://srfi.schemers.org/srfi-230/srfi-230.html), with `(srfi 230)`
as a re-export-only alias. The feature identifier `srfi-230` is advertised by
`(features)` and accepted by `cond-expand`.

```scheme
(import (scheme base) (npl atomic))

(define counter (make-atomic-fxbox 0))
(atomic-fxbox+/fetch! counter 1 (memory-order relaxed))
(atomic-fxbox-ref counter) ; => 1
```

The library is independent of `(npl thread)` and `(npl thread virtual)`, so
native threads and virtual threads can share the same atomic flags, boxes,
fixnum boxes, and pairs.

## API Surface

| Family | Operations |
|---|---|
| Orders | `(memory-order name)` syntax, `memory-order?`; symbols `relaxed`, `acquire`, `release`, `acquire-release`, `sequentially-consistent` |
| Flag | `make-atomic-flag`, `atomic-flag?`, `atomic-flag-test-and-set!`, `atomic-flag-clear!` |
| Box | `make-atomic-box`, `atomic-box?`, `atomic-box-ref`, `atomic-box-set!`, `atomic-box-swap!`, `atomic-box-compare-and-swap!` |
| Fixnum box | `make-atomic-fxbox`, `atomic-fxbox?`, `atomic-fxbox-ref`, `atomic-fxbox-set!`, `atomic-fxbox-swap!`, `atomic-fxbox-compare-and-swap!`, `atomic-fxbox+/fetch!`, `atomic-fxbox-/fetch!`, `atomic-fxbox-and/fetch!`, `atomic-fxbox-ior/fetch!`, `atomic-fxbox-xor/fetch!` |
| Pair | `make-atomic-pair`, `atomic-pair?`, `atomic-pair-ref`, `atomic-pair-set!`, `atomic-pair-swap!`, `atomic-pair-compare-and-swap!` |
| Fence | `atomic-fence` (requires an explicit memory order) |

### Semantics

- Every operation with an optional memory-order argument defaults to
  `sequentially-consistent`; `atomic-fence` requires an explicit order.
- `(memory-order name)` validates the identifier spelling at compile time
  independently of lexical bindings and expands to the corresponding symbol.
- Compare-and-swap returns the observed previous value(s) on both success and
  failure (never a boolean). Box CAS compares with `eq?`; fixnum-box CAS
  compares fixnums; pair CAS compares both fields with `eq?` and returns both
  observed values.
- Pair `ref`, `swap!`, and `compare-and-swap!` operate on both fields as one
  indivisible snapshot and return two values.
- All five fixnum `/fetch!` operations return the previous fixnum value.

## Memory Ordering and Execution Model

- Scalar flag, box, and fixnum-box operations with `relaxed`, `acquire`,
  `release`, or `acquire-release` execute on lock-free per-location C11
  `__atomic_*` fast paths.
- Sequentially consistent scalar operations, all `atomic-pair` operations, and
  `atomic-fence` share a single atomic-domain lock (using safepoint-aware
  trylock+poll acquisition), ensuring one total order across mixed scalar and
  pair operations and indivisible two-field snapshots.
- Setting `NPL_ATOMIC_FORCE_LOCKED=1` forces all operations onto the locked
  reference path for diagnostics or differential testing.
- Direct calls to `(npl atomic)` procedures use compiler fixed-arity
  specialization (`case-lambda`), avoiding rest-argument heap allocations on
  every call.

## Fixnum Range and GC Integration

- Fixnum boxes store signed 62-bit fixnums. Checked arithmetic (`+/fetch!`,
  `-/fetch!`) raises an error before modifying the box if the result would
  overflow the fixnum range.
- Atomic boxes (1 managed edge) and atomic pairs (2 managed edges) integrate
  with the collector's write barrier and root observed values across allocation
  so failed CAS results remain valid across collections.

## Verified Performance

Steady-state measurements from `tools/bench_threads.py` (Windows 11, 12 CPUs,
compiled native executables, median of 5 runs, startup excluded):

| Workload | Operations | NPL (`nplc`) | Throughput |
|---|---:|---:|---:|
| `atomic-fxbox+/fetch!` relaxed (1 thread) | 500,000 | 6.90 ms (13.8 ns/op) | 72.5M ops/s |
| `atomic-fxbox+/fetch!` relaxed (4 OS threads, contended) | 400,000 | 11.43 ms (28.6 ns/op) | 35.0M ops/s |
