# Debugging and runtime diagnostics

First reduce the failure to a program with explicit imports and record stdout, stderr, status, tool versions, and the revision. Run it with both `npli` and `nplc`; if the results differ, preserve both before changing code.

## Narrow down the failure

1. **Reader or expansion**: Capture the smallest token sequence, directive, or macro expansion that fails. Test both the port reader and the relevant frontend path.
2. **Native only**: Run `nplc --emit=deps input.scm`, then inspect `--emit=mir` and `--emit=ssa`. Keep intermediate files with `--keep-temps` if QBE or linking fails.
3. **Evaluator only**: Reproduce from a fresh `npli` session. Disable the bytecode cache with `NPL_NO_ORGASM_CACHE=1` to separate a stale cache issue from a VM issue.
4. **Both paths**: Inspect shared expansion, library resolution, and runtime entry points. Add a [fixture](testing.md#expect-fixtures) that fails before the fix.

## Inspect a live process

| Switch | Output |
| --- | --- |
| `NPL_STATS=1` | Counters at exit and snapshots on `SIGUSR1` on supported Unix hosts. |
| `NPL_PROFILE=1` | CPU samples at an interval of one millisecond; set `NPL_SAMPLING_PROFILE_OUT` for folded stacks. |
| `NPL_CRASH_BACKTRACE=1` | Best-effort native backtrace and diagnostic state on fatal signals, then re-raise the original signal. |

Start a reproducer with `NPL_STATS=1` and send `kill -USR1 PID` to that process after its runtime has initialized. The handler notifies a dedicated snapshot thread; it does not allocate or format the dump. A snapshot is approximate and can be inconsistent while state changes.

- **Heap**: Compare `alloc.live_bytes` after collections and `alloc.free_bin_steps_max` for excessive free-list scans.
- **GC**: Compare `gc.minor_collections`, `gc.full_collections`, and `gc.stw_park_micros_max` to distinguish churn from slow safepoint arrival.
- **Threads and I/O**: Inspect `sched.threads_blocked`, `sched.cancel_latency_micros_max`, and `io.poller_waiters`. Use repeated snapshots to separate a transient wait from a leak.

Sampler and crash-handler stacks are best effort; never assume a short stack rules out a call path. The POSIX signal features are intended for supported Unix hosts. For timing methodology see [Performance](performance.md).

## Use a sanitizer build

```sh
cmake -S . -B build-asan -G Ninja -DNPL_ENABLE_ASAN=ON
cmake --build build-asan --target atomic_test
ASAN_OPTIONS=detect_leaks=0 ./build-asan/runtime/atomic_test
```

Use a distinct build directory for `NPL_ENABLE_TSAN=ON`; the options cannot be combined. Disabling leak detection is useful for targeted tests that retain allocator arenas, not for investigations of leaks. The GC scans stack words conservatively; keep existing sanitizer annotations narrow rather than suppressing reports wholesale.

To add a counter, update `NplDiagCounters` in `runtime/diag.h`, record it through `NPL_DIAG_ADD` or `NPL_DIAG_MAX` at a cold site, and include it in `npl_diag_dump`. Keep instrumentation out of the per-object allocation fast path.
