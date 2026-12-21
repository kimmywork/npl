# Performance and profiling NPL

Measure against a baseline revision and record the workload, toolchain seed, CPU, build type, backend, and relevant environment. Separate startup, compilation, and steady-state execution rather than comparing one combined time.

## Establish a baseline

From the checkout root, after [building the SDK](testing.md):

```sh
build/bin/npli tools/bench.scm --runs 5 closures
```

The harness reports compile time and wall/CPU summaries for the implementations it runs. Supply the same workload and repeat count for the base and candidate; install the comparison runtimes if you intend to use them. For networking or scheduler work, use `tools/bench_net_http.py` or `tools/bench_threads.py` and record concurrency and request size. Historical throughput from a different host is not a budget for a new build.

## Pick the measurement

| Question | Tool | Readout |
| --- | --- | --- |
| Where does native execution spend CPU time? | `NPL_PROFILE=1` and `NPL_SAMPLING_PROFILE_OUT=/tmp/npl.folded` | Sampled self-time and folded stacks; not exact counts. |
| Is the slowdown allocation, GC, scheduling, or I/O? | `NPL_STATS=1` | Runtime counters and pause maxima; can also be requested while the process runs. |
| Did the test exercise the changed compiler or evaluator path? | Instrumented toolchain / `npl coverage` | Source line, branch, and condition hit counts; not timing. |

For a compiler regression, time the same input with the ordinary compiler, sample the compiler process, then compare `--emit=mir` and `--emit=ssa` output to identify a stage or code generation change. For an evaluator regression check whether the bytecode cache is warm; rerun with `NPL_NO_ORGASM_CACHE=1` to control it. For GC regressions compare collection counts and `gc.stw_micros_max`, then separate time parking mutators (`gc.stw_park_micros_max`) from time spent in the overall pause.

The sampler is bounded and best effort; limited stack depth or missing symbols can hide useful frames. Use a symbolized build with frame pointers where possible and run uninstrumented before claiming a speedup. See [runtime diagnostics](diagnostics.md) for exact switches and [Testing and CI](testing.md#execution-coverage) for the coverage SDK.
