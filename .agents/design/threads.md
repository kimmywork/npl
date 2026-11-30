# Threads and control: remaining work

## P0 — Close correctness and coverage gaps

- [ ] **Parameter snapshots:** Add a stress test in which the owner writes the *same legacy binding* that another thread clones for capture or inheritance. Force GC during the race; check observed values, binding order and isolation of subsequent writes. Concurrent readers of a fixed source chain do not exercise this case.
- [ ] **Generated stop flag:** Establish a memory-ordering contract between generated QBE loads of `npl_gc_stop_requested` and runtime atomic stores. Select a proven emission or runtime accessor; inspect machine code and verify that optimized direct loops and backedges observe GC and cancellation requests on each executed target.
- [ ] **Blocked-thread roots:** Refactor `npl_gc_block_begin` so the published register snapshot and stack range remain valid until `npl_gc_block_end`. Keep register-only and stack-only roots alive across a blocked libc call and concurrent collections; exercise exclusion and cancellation around the blocking interval.
- [ ] **Worker stack bounds:** Derive usable stack bounds from the actual worker stack and its guard pages on macOS and Linux. Exercise deep direct and CPS recursion and overflow recovery on small native, helper and carrier stacks.
- [ ] **Late-loaded runtime identity:** Load a native package *after* startup through the supported accessor path. Verify one registry, heap and TLS context across executable, runtime and package; cover static/shared link modes on macOS and Linux. Do not count target code emission as execution.

## T4 — Complete [SRFI 226](../../docs/reference/srfi-226.html)

### T4-E — Initial continuations, promises and conditions

- [ ] Implement `call-in-initial-continuation` for program and thread roots, and give each interactive REPL evaluation its own boundary. Test isolation from the caller's control state and from previous evaluations.
- [ ] Implement SRFI 226 promises over the shared lazy/force machinery without changing R7RS promise semantics. Capture the parameterization at `delay`; force in an initial continuation and atomically commit zero or more values or an exception. Do not hold a lock across user code or require the body to run exactly once. Test concurrent and recursive force, escape, termination, stored exceptions and bounded-space tail forcing.
- [ ] Implement the exception and condition components: handler-stack access, continuable and non-continuable raises, `guard`, and condition payloads for parameterizations, marks and handlers. Specify the NPL condition mapping; test constructor, predicate and accessor identity across component libraries.

### T4-F — Time, threads and interrupts

- [ ] Add NPL time/thread adapters over the scheduler. Implement `seconds+`, absolute timeouts or `#f`, multiple-value joins, continuable thread conditions and scheduled termination. Reject SRFI 18-only arguments without changing the SRFI 18 API.
- [ ] Implement the extensible thread type. Verify that `current-thread`, mutex ownership and condition accessors identify the same object. Qualify native threads first; test equivalent outcomes across virtual-thread migration before exposing that adapter.
- [ ] Queue and GC-root interrupt thunks on the target logical thread. Deliver at an unlocked CPS boundary, preserving the interrupted computation's values. Implement nested `current-interrupt-level` masking and a handoff for long direct loops; masking must not inhibit GC.
- [ ] Wake interruptible condition-variable waits without losing the atomic unlock/enqueue transition, implicitly re-locking or restarting the wait. Test eventual delivery, completed targets, interrupt thunks that raise or escape, and races with GC, cancellation and scheduled termination.

### T4-G — Qualify and publish the complete library

- [ ] Audit every R7RS component name and export against the specification and errata. Publish the composite `(srfi 226)` library and `srfi-226` feature only after the inventory and semantics pass; document compatibility differences.
- [ ] Port reference examples to shared compiler/evaluator fixtures for each new component. Supplement them with native concurrency, foreign continuation invocation after source exit, and virtual migration tests. Run full acceptance on macOS/Linux in static/shared modes; verify the current compiler fixed point after frontend changes without modifying the permanent bootstrap chain.

## P1–P4 — Runtime and scheduler improvements

| Item | Work and acceptance criterion |
|---|---|
| P1a — Ports | Replace the global I/O lock with per-port synchronization and handle leases. Race close against blocked reads, writes, errors and cancellation; unrelated ports and GC must progress. |
| P1b — Other shared resources | Separate symbol interning and FFI/directory lifetime locks. Verify independent operations can overlap, close/free cannot invalidate an active borrow, and nested reader recovery preserves outer cleanup. |
| P2a — Work stealing | Prefer local enqueue; let idle carriers steal with bounded attempts and wakeups. Check skewed queues for lost or duplicate execution; retain deterministic migration tests. |
| P2b — Carrier count | Derive a configurable default from available CPUs and container limits. Measure latency and throughput across carrier counts, including one carrier. |
| P2c — Helpers and timers | Move timers, virtual joins and scheduler-aware waits off helpers before bounding the pool. Define admission or compensation for nested blocking FFI work. Test thousands of sleeps and nested joins with bounded native thread counts and no deadlock. |
| P3 — Nonblocking I/O and waits | Add an epoll/kqueue completion path for sockets and pipes, with logical-owner wait descriptors for transparent virtual waits. Verify exactly one resume across readiness, timeout, cancel, close and descriptor reuse; test partial I/O, EOF and EINTR. Keep regular files and arbitrary blocking FFI helper-backed. |
| T3-D / P4 — Profile-led optimization | Evaluate optional whole-pair specialization against the locked [SRFI 230](../../docs/reference/srfi-230.html) reference; require mixed scalar/pair ordering, untorn observations and GC barriers on supported targets. Pursue mark/prompt lookup caching or allocator/GC lock changes only for measured bottlenecks. |

## B0–B12 — Build the benchmark and release evidence

- [ ] **B0 harness:** Extend `tools/bench.py` reporting and add concurrency workloads in NPL. Compare against `bf6d497` where the workload exists and against each change's parent. Record revision/dirty state, seed hash, build flags, host/CPU limits, GC and scheduler settings, workload seed, raw counters, checksum, status and timeout. Publish reproducible JSON/CSV and a Markdown summary; retain failed samples.
- [ ] **Sampling:** Separate startup from steady state with a worker start barrier. Interleave baseline/candidate runs with fixed work, at least three warmups and 15 independent process samples. Report dispersion and confidence intervals; derive p99 from operation latencies (target 100,000 events), not process timings. Include one carrier and more workers than carriers; cap native thread and memory use.
- [ ] **Workload matrix:** Collect the following measurements on comparable configurations:

| ID | Workload and measurements |
|---|---|
| B1 | Single-thread workloads and compiler self-build: wall/CPU time, compile time and SSA size. |
| B2 | Native and virtual creation/start/join: lifecycle latency, throughput, peak native threads and memory per parked task. |
| B3 | Yield rings and skewed CPU queues: resume latency, steals, migrations, queue depth and carrier utilization. |
| B4 | Sleep fan-out, nested joins and blocking helpers: wake overshoot, runnable latency, helper count and queue depth. |
| B5 | Mutex contention and condition-variable signal/broadcast: handoff rate, wait p99, CPU and wake amplification. |
| B6 | All atomic kinds and orders, locked versus optimized: hot, disjoint and adjacent objects; retries, failed-CAS cost and pointer barriers. |
| B7 | Concurrent allocation and pointer publication: throughput, request-to-last-park versus collection time, heap-lock wait and live bytes after GC. |
| B8 | Prompt/abort and multi-shot continuations over varying depths: separate capture and application latency, allocations and retained heap. |
| B9 | Tail/non-tail marks, parameter/fluid/thread-local lookup and extent churn: query scaling and live metadata after full GC, with and without retained continuations. |
| B10 | Independent pipes with one stalled pipe; socket echo with mixed CPU/I/O: throughput, blocked carriers and arrival-to-completion p99 including queueing. |
| B11 | Concurrent force, masked interrupts and cross-thread transfer: result consistency, arbitration cost, delivery latency and retained state. |
| B12 | Create/yield/block/capture/cancel soak with GC and resource close: stalled progress, live heap/RSS trend, descriptors and native thread counts. |

- [ ] **Release gates:** Run short correctness/progress and artifact checks in CI; run the full matrix on dedicated hosts, including macOS/Linux static/shared builds and B12 soaks before release. Calibrate regression triggers against B0 noise (proposed: >5% single-thread median or >10% p99). Require a measured benefit or a resource/progress improvement without semantic regressions.
