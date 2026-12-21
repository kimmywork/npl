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

## Build a workload before interpreting the profile

Save this as `workload.scm`. It repeats a predictable CPU operation and prints the final check value, while keeping setup and reporting outside the inner loop.

```scheme doc-run
(import (scheme base) (scheme write))

(define (sum-squares n)
  (let loop ((i 1) (total 0))
    (if (> i n) total (loop (+ i 1) (+ total (* i i))))))

(let loop ((repetitions 40) (last 0))
  (if (= repetitions 0)
      (begin (write last) (newline))
      (loop (- repetitions 1) (sum-squares 30000))))
;; 9000450005000
```

Increase repetitions until you get enough samples to compare; do not interpret a single sample or a tiny process dominated by startup. The names visible in the stack depend on generated symbols and frame retention, so a hot runtime primitive may be clearer than the Scheme name that called it. Use the same input and build type in both runs. If a change shifts time from one function to another without improving end-to-end wall time, do not report the shift as an overall speedup.

### Separate CPU, waiting and memory behavior

A CPU profile usually tells little about a process mostly waiting on sockets or mutexes. Collect elapsed time and inspect `NPL_STATS=1` counters in another run. If GC counts increase, compare input size and live bytes before assuming a leak; if elapsed time goes up while CPU time stays stable, check waits and scheduling with the [diagnostic counters](../../reference/diagnostics.md). Save the exact command, SDK version and output beside each measurement so a later run can reproduce the comparison.
