# Profile a running program

First decide what you want to measure. A sampling profile estimates where time was spent. Execution probes count which source sites ran; they do not measure where CPU time went.

## Sample a slow workload

Build your application normally and run a representative input. On Linux and macOS, collect samples from the process itself:

```sh
nplc workload.scm -o workload
NPL_PROFILE=1 NPL_SAMPLING_PROFILE_OUT=/tmp/workload.folded ./workload
```

`1` is the sampling period in milliseconds. Use a workload long enough to collect samples; inspect `diag-profile self` on stderr and open the folded stacks in a FlameGraph-compatible viewer. Rerun without the profiler for timing comparisons. For allocation and GC counts, run separately with `NPL_STATS=1`.

## Count source execution instead

```sh
NPL_PROFILE_OUT=eval.nplprofraw npli --profile workload.scm
nplc --profile workload.scm -o workload-instrumented
NPL_ENABLE_PROFILING=1 NPL_PROFILE_OUT=native.nplprofraw ./workload-instrumented
npl coverage report native.nplprofraw --format text
```

The standalone instrumented build does not use separate modules. Use `%p` in `NPL_PROFILE_OUT` for a separate output per process. For project-wide coverage run [`npl test --coverage`](testing.md); for maintainers comparing compiler or runtime changes use the [performance reference](../../reference/performance.md).
