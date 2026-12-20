# In-process diagnostics

The runtime can be observed from inside the process. That is not a
convenience: the environments this project runs in deny `ptrace`, so `gbd`,
`lldb` and `sample` cannot attach to a hung or crashing test. `lldb -p` fails
with "attach failed", and a CI job that deadlocks gives no stack, no counters
and no indication of which subsystem stalled. Everything here exists so the
process can answer those questions itself.

Three switches, all off by default:

| variable | what it enables |
|---|---|
| `NPL_STATS=1` | counters, a `SIGUSR1` snapshot on demand, and a summary at exit |
| `NPL_CRASH_BACKTRACE=1` | a `SIGSEGV`/`SIGABRT`/`SIGBUS` handler that prints a native backtrace and the last GC state |
| `NPL_PROFILE=<ms>` | a `SIGPROF` sampling profiler; `NPL_SAMPLING_PROFILE_OUT=<path>` also writes FlameGraph folded stacks |

They are independent: `NPL_PROFILE=1` alone arms the profiler, `NPL_STATS=0`
turns the counters off even if something else exported the variable.

## Counters and snapshots (`NPL_STATS=1`)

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
| `gc.stack_scan_bytes_total` / `_max` | bytes conservatively scanned per parked stack |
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

## Sanitizer builds

```
cmake -S . -B build-asan -G Ninja -DNPL_ENABLE_ASAN=ON
ninja -C build-asan
ASAN_OPTIONS=detect_leaks=0 ./build-asan/runtime/atomic_test
```

`NPL_ENABLE_ASAN` adds `-fsanitize=address,undefined -fno-omit-frame-pointer`;
`NPL_ENABLE_TSAN` adds `-fsanitize=thread`. They are mutually exclusive and
the configure step rejects turning both on.

Two interactions matter:

- The conservative stack scan in `runtime/gc.c` is annotated
  `no_sanitize("address")`. It reads words that are not objects, and ASan
  would otherwise report every non-pointer it inspects. The annotation is on
  `mark_words`, the only loop that does the reading.
- The collector keeps chunks mapped for the life of the process, so leak
  detection reports the heap at exit as reachable-but-unfreed. Run with
  `ASAN_OPTIONS=detect_leaks=0` unless you are chasing a leak in the runtime
  itself.

Verified configurations: `NPL_ENABLE_ASAN=ON` passes `atomic_test`,
`safepoint_test`, `io_poller_test` and `parameter_integrity_test`.

ThreadSanitizer is expected to report the deliberately racy diagnostic reads
(a snapshot may read a counter while it changes) and the conservative stack
scan, which is why the snapshot is not part of the TSan configuration's pass
criteria.

## Windows

Windows has no `SIGUSR1`, no `setitimer` and no `backtrace`. `NPL_STATS=1`
still collects counters and prints them at exit (the snapshot is written
through `WriteFile`), but there is no signal trigger and no sampler; the
switches degrade to the parts that exist rather than failing the build.
`runtime/diag_test.c` compiles to a stub that reports SKIP there.

## Adding a counter

1. Add the field to `NplDiagCounters` in `runtime/diag.h`.
2. Update it at the site with `NPL_DIAG_ADD(field, n)` or
   `NPL_DIAG_MAX(field, n)`.
3. Print it in `npl_diag_dump` in `runtime/diag.c`.

Keep updates on cold paths. A counter in the allocation bump itself would cost
more than the number is worth; a counter per refill is free.
