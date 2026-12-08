# Async I/O and Control-Path Performance Roadmap

This document tracks the next-phase runtime and compiler work that follows the
completed multithreading, virtual-thread, atomic, and SRFI 226 baseline.

## Track A — Nonblocking I/O and Readiness Scheduling

### A1 — Evented Poller Substrate (`epoll` / `kqueue` / `WSAPoll`)
- Add a dedicated nonblocking readiness poller (`epoll` on Linux, `kqueue` on
  macOS, `WSAPoll`/IOCP on Windows) for pipes and sockets.
- Keep regular files and arbitrary blocking FFI calls on the bounded helper
  pool so carrier threads never block on disk or foreign syscalls.

### A2 — Logical-Owner Wait Descriptors
- Associate each suspended pipe/socket wait with a logical-owner descriptor
  that guarantees **exactly one resume** across readiness, timeout,
  cancellation, port close, and file-descriptor reuse.
- Cover partial reads/writes, `EOF`, and `EINTR` restarts without stalling
  unrelated ports or carriers.

### A3 — Per-Port Handle Leases
- Add lightweight handle leases on top of the striped port locks so closing a
  port races cleanly against blocked nonblocking reads/writes and errors.

## Track C — Control and Atomic Fast Paths

### C1 — Fast Delimited Prompts (`call-with-continuation-prompt` / `abort`)
- Current steady-state baseline: `~1,833 ns/op` (`91.7 ms` / 50k ops), vs
  Racket `~178 ns/op` and Guile `~23 ns/op`.
- Root cause: every prompt installation currently captures a full `call/cc`
  dynamic context and allocates multiple closures/packets even when the
  continuation is never captured or re-invoked.
- Target: introduce a lightweight C-side prompt/escape frame fast path for
  non-escaping prompts and direct abort-to-prompt unwinding without full
  `call/cc` allocation; aim for `< 250 ns/op`.

### C2 — Fast `parameterize` Extents
- Current steady-state baseline: `~2,234 ns/op` (`223 ms` / 100k ops), vs
  Guile `~176 ns/op` and Racket `~202 ns/op`.
- Root cause: `parameterize` expands through full `dynamic-wind` plus three
  vectors, three closures, and extent registration on every entry/exit.
- Target: add a fast extent push/pop path for ordinary parameters when no
  continuation is captured inside the extent, materializing full extent
  records lazily on continuation capture; aim for `< 300 ns/op`.

### C3 — Optional Lock-Free Atomic Pair Specialization
- Evaluate 128-bit CAS (`cmpxchg16b` / `ldaxp`+`stlxp`) for `atomic-pair-*`
  against the locked reference path on supported targets while preserving
  mixed scalar/pair sequentially-consistent ordering and GC write barriers.

## Track V — Continuous Benchmark and Soak Gates

### V1 — Expanded Benchmark Matrix and Reporting
- Extend `tools/bench_threads.py` with independent-pipe/socket I/O latency
  workloads, allocation + STW GC pause tracking, operation-level p99
  histograms, and reproducible JSON/Markdown regression diffs.

### V2 — Release Soak and Regression Thresholds
- Add a multi-minute mixed create/yield/sleep/abort/cancel soak with
  continuous GC and port close checks verifying bounded RSS, file descriptors,
  and native thread counts across Windows, Linux, and macOS.
