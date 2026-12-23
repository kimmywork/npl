# Performance and profiling NPL

Measure against a baseline revision and record the workload, toolchain seed, CPU, build type, backend, and relevant environment. Separate startup, compilation, and steady-state execution rather than comparing one combined time.

## Establish a baseline

From the checkout root, after [building the SDK](testing.md):

```sh
build/bin/npli tools/bench.scm --runs 5 closures
```

The harness reports compile time and wall/CPU summaries for the implementations it runs. Supply the same workload and repeat count for the base and candidate; install the comparison runtimes if you intend to use them. For networking or scheduler work, use `tools/bench_net_http.py` or `tools/bench_threads.py` and record concurrency and request size. Historical throughput from a different host is not a budget for a new build.

On Linux, `python3 tools/bench_scheduler_gc.py --runs 3` emits JSON for a mixed I/O and CPU workload, one million allocations, cancellation of sleeping native threads, and same-frame continuation mark operations. It runs each workload at 1, 4, and 8 carriers with `NPL_STATS=1`. See the [scheduler and GC baseline](../scheduler-gc-baseline.md) for reproduction details and which results did not justify changes.

## Pick the measurement

| Question | Tool | Readout |
| --- | --- | --- |
| Where does native execution spend CPU time? | `NPL_PROFILE=1` and `NPL_SAMPLING_PROFILE_OUT=/tmp/npl.folded` | Sampled self-time and folded stacks; not exact counts. |
| Is the slowdown allocation, GC, scheduling, or I/O? | `NPL_STATS=1` | Runtime counters and pause maxima; can also be requested while the process runs. |
| Did the test exercise the changed compiler or evaluator path? | Instrumented toolchain / `npl coverage` | Source line, branch, and condition hit counts; not timing. |

For a compiler regression, time the same input with the ordinary compiler, sample the compiler process, then compare `--emit=mir` and `--emit=ssa` output to identify a stage or code generation change. For an evaluator regression check whether the bytecode cache is warm; rerun with `NPL_NO_ORGASM_CACHE=1` to control it. For GC regressions compare collection counts and `gc.stw_micros_max`, then separate time parking mutators (`gc.stw_park_micros_max`) from time spent in the overall pause.

The sampler is bounded and best effort; limited stack depth or missing symbols can hide useful frames. Use a symbolized build with frame pointers where possible and run uninstrumented before claiming a speedup. See [runtime diagnostics](diagnostics.md) for exact switches and [Testing and CI](testing.md#execution-coverage) for the coverage SDK.

## Decide which phase regressed

- **Startup**: Run a small program that does almost no work. Keep toolchain paths, filesystem cache assumptions, dynamic linkage and environment the same. A change to import transitive dependencies may be visible here but not in an already running REPL.
- **Compilation**: Time the compile and link independently of the executable. If only full builds regress, compare `--emit=ssa` with the production output mode to narrow down driver, QBE, and linker costs. Keep standard library and module artifacts consistent between revisions.
- **Steady state**: Give both processes the same warm-up and request mix before measuring. For services also record concurrency, elapsed time, throughput, and latency under load; a faster median can hide worse tail behavior.

Compare repeated runs and keep the raw measurements. Avoid meaningful speedup claims when the difference is smaller than the variation between repeats. A profile identifies where to investigate and is not a substitute for the baseline comparison with profiling off.

## Interpret allocator, scheduler, and poller changes together

If allocation rises, compare `alloc.tlab_refills` and `alloc.live_bytes` after collections. Many more refills with stable live bytes suggests churn; increasing live bytes calls for a retention hypothesis. If GC wall pauses rise, check `gc.stw_park_micros_max` separately from total pause time. Slow safepoint arrival differs from a slow scan after threads are already parked.

For a throughput loss with stable CPU consumption, compare outstanding poller waiters and blocked OS threads. A virtual thread can be parked normally while other virtual threads progress. Use repeated snapshots at the same concurrency and time in the workload, and distinguish queues that drain at shutdown from state that remains registered. Compare changes on the same hosts; crossing from a loopback test to a network benchmark changes much more than the scheduler.

A useful evidence bundle includes a workload and exact options, repeated timing, a before/after profile or snapshot, and a correctness check. If changing native code, include the appropriate sanitizer check. If changing code generation, keep the seed revision and the emitting compiler in the report, not just the runtime's revision.
