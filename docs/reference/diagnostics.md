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

## Diagnostic output format and counter interpretation

The counters are grouped by subsystem:

| key | meaning |
|---|---|
| `alloc.tlab_refills` | times a thread-local buffer was refilled |
| `alloc.free_bin_steps` / `_max` | free-bin list entries walked, total and worst single search |
| `alloc.chunk_maps` | `mmap` calls for new chunks |
| `alloc.large_allocations` | allocations served by a dedicated region instead of a buffer |
| `alloc.chunks` / `alloc.chunk_bytes` | current chunk count and mapped bytes |
| `alloc.live_bytes` / `alloc.live_objects` | reachable heap after the last collection |
| `gc.full_collections` / `gc.minor_collections` | collection counts |
| `gc.stw_micros_total` / `_max` | stop-the-world time, cumulative and worst single pause |
| `gc.stw_park_micros_total` / `_max` | time waiting for mutators to reach a safepoint, cumulative and worst single wait |
| `gc.block_parks` | native-thread GC-block regions entered (`npl_gc_block_begin`) |
| `gc.stack_scan_bytes_total` / `_max` | aligned bytes actually read by the conservative scan of parked stacks, cumulative and largest one; excludes exact root slots, saved registers, the collecting thread's active stack, and heap-copied stacks |
| `gc.stack_exact_bytes_skipped` | aligned bytes in parked stacks visited as exact roots instead of read by the conservative scan |
| `gc.remembered_peak` | largest remembered set seen at a minor collection |
| `sched.vthreads_created` | virtual threads created |
| `sched.vthreads_parked` | carriers currently parked with no work |
| `sched.threads_attached` / `sched.threads_blocked` | attached native threads, and how many have published a GC-blocked snapshot |
| `sched.cancel_requests` | cooperative thread cancellation requests issued |
| `sched.cancel_latency_micros_max` | worst observed latency from cancel request to target thread acknowledgement |
| `io.poller_waiters` | waiters currently linked in the poller |
| `io.poller_waits` / `io.poller_wakeups` | waits entered and poller wakeups raised |

`alloc.free_bin_steps_max` is the first thing to look at for an allocator
regression: a jump from single digits to hundreds means `take_free_block` is
walking bins instead of hitting the head of one, which is what a fragmented
free list or a wrong bin index looks like.

### On demand: `SIGUSR1`

```
$ NPL_STATS=1 ./build/runtime/gc_stress &
$ kill -USR1 $!
diag-dump begin
diag reason=signal
diag alloc.tlab_refills=24
...
diag-dump end
```

On macOS `SIGINFO` (Ctrl-T in a terminal) does the same.

The handler does one thing: writes a byte to a pipe. A dedicated thread reads
the pipe and formats the snapshot. That is deliberate, because the reason to
ask for a snapshot is usually that the process is stuck, and a handler that
tried to format text, allocate, or take the heap lock would join it. The
snapshot thread deliberately reads subsystem state without their locks — a
snapshot taken of a moving target is approximate, and approximate is what is
available.

When `NPL_STATS=1` is set, the same table is printed at `atexit`, so a test
that fails can be diagnosed from its log alone.

### Cost when off

`npl_diag_stats` is a plain `int` read with `__ATOMIC_RELAXED` and a branch in
`NPL_DIAG_ADD`. The allocation fast path (a TLAB bump) has no counter at all;
only refills, free-bin searches, chunk maps and large allocations do, so the
per-object cost is unchanged. `NPL_DIAG_MAX` only enters a compare-exchange
loop when the value actually grows.

## Sampling profiler (`NPL_PROFILE=<ms>`)

```
$ NPL_PROFILE=1 NPL_SAMPLING_PROFILE_OUT=/tmp/repl.folded ./build/bin/npli
...
diag-profile samples=412
diag-profile self  31.2% 129 Repl_Loop
...
```

The period is in milliseconds (default 1). At exit the profiler prints the 20
hottest innermost functions as self-time, and, when `NPL_SAMPLING_PROFILE_OUT` is set,
writes one `a;b;c 1` line per sample. Those lines are what `flamegraph.pl`
consumes:

```
flamegraph.pl /tmp/repl.folded > /tmp/repl.svg
```

The sampler is best effort, and the code says so. `backtrace()` is not
guaranteed async-signal-safe; the first call may allocate, so init makes one
call before installing the handler, the ring and the depth are fixed and
pre-touched, and a sample that cannot be taken is dropped rather than allowed
to allocate inside the handler. Frames are resolved with `backtrace_symbols`
at exit, where allocating is fine.

Build with `-fno-omit-frame-pointer` (the runtime already does) or the stacks
will be short and misleading.

## Crash introspection (`NPL_CRASH_BACKTRACE=1`)

On `SIGSEGV`, `SIGABRT` or `SIGBUS` the handler writes the counter table, then
`backtrace_symbols_fd` of the faulting stack, then restores the default
handler and re-raises. Re-raising keeps the original exit status, so a test
harness still sees "killed by signal 11" and CI still fails the job.

```
diag-crash begin
diag-dump begin
diag reason=crash
...
diag-dump end
0   diag_test  0x0000000104a2f3c8 crash_handler + 56
1   libsystem_platform.dylib 0x0000000194b3a584 _sigtramp + 56
...
diag-crash end
```

It runs in a signal handler, so it is subject to the same honesty as the
profiler: `backtrace` may allocate, and a corrupt stack may produce a short or
wrong trace. It is still the only trace available when nothing can attach.

## Windows diagnostic limits

Windows has no `SIGUSR1`, no `setitimer` and no `backtrace`. `NPL_STATS=1`
still collects counters and prints them at exit (the snapshot is written
through `WriteFile`), but there is no signal trigger and no sampler; the
switches degrade to the parts that exist rather than failing the build.
`runtime/diag_test.c` compiles to a stub that reports SKIP there.
