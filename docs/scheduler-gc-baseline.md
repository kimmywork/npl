# Scheduler and precise GC: controlled Linux baseline

This follow-up covers [#75](https://github.com/kimmywork/npl/issues/75) and [#76](https://github.com/kimmywork/npl/issues/76). Compare the published master build at `dd118583` with the runtime changes in this PR. Measurements are from an x86-64 Linux sandbox with two logical CPUs, GCC and a RelWithDebInfo build. The 4- and 8-carrier cases are intentionally oversubscribed and are not estimates for a machine with 4 or 8 physical cores.

## Reproduce the comparison

Build both revisions and run the same `tools/bench_scheduler_gc.py` driver and `bench/workloads/scheduler-gc.scm` workload from the candidate checkout. Point `--compiler` to each revision's built toolchain; keep the library search path and native linkage matched to that build. The driver sets `NPL_STATS=1`, a 64 KiB nursery, and 1, 4, then 8 carriers for each workload. It writes the individual timing samples, RSS high-water, GC/allocator/poller counters and all 32 caller-observed cancellation samples per cancellation run as JSON.

```sh
python3 tools/bench_scheduler_gc.py --compiler build/bin/nplc --runs 3 > candidate.json
```

The mixed run uses a delayed FIFO writer outside the process, loopback TCP, a deliberately blocking Scheme custom input-port callback and eight allocation workers. The allocation-only run constructs one million pairs across eight workers and verifies the returned values. The cancellation workload terminates and waits for 32 native workers intended to be asleep; it measures the public call through return in addition to the narrower coordinator acknowledgement counter. The marks case has eight keys in one continuation frame and runs 20,000 lookups or vector copies.

## Runtime comparison

Each cell is baseline → candidate, median of three runs per cell. Time and latency are in µs; RSS is process high-water KiB from a child supervisor, not live NPL heap. A single measured compile-and-link took 1.77 s → 1.82 s. The runs were not an isolated throughput benchmark; treat small deltas, particularly RSS and cancellation latency, as noise.

| Workload | Carriers | Wall | RSS KiB | STW total | STW max | Park total | Park max | Block parks | Cancel count | Cancel max |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Mixed | 1 | 228659 → 230786 | 13656 → 13660 | 9375 → 10150 | 66 → 95 | 18 → 13 | 1 → 1 | 26 → 27 | 0 → 0 | 0 → 0 |
| Mixed | 4 | 254949 → 138071 | 13660 → 13656 | 149591 → 16650 | 131579 → 1880 | 135723 → 2449 | 131489 → 1289 | 31 → 34 | 0 → 0 | 0 → 0 |
| Mixed | 8 | 212234 → 145525 | 13660 → 13656 | 134624 → 24555 | 107242 → 2776 | 115837 → 7363 | 107149 → 2259 | 44 → 41 | 0 → 0 | 0 → 0 |
| Allocation | 1 | 194037 → 214674 | 13660 → 13584 | 47863 → 52786 | 103 → 206 | 57 → 76 | 1 → 1 | 13 → 13 | 0 → 0 | 0 → 0 |
| Allocation | 4 | 702930 → 276157 | 13660 → 13652 | 106392 → 70944 | 4674 → 220 | 44640 → 11821 | 4532 → 161 | 23 → 19 | 0 → 0 | 0 → 0 |
| Allocation | 8 | 808930 → 759785 | 13600 → 13656 | 181220 → 136844 | 4619 → 3008 | 111625 → 58113 | 4554 → 2925 | 67 → 65 | 0 → 0 | 0 → 0 |
| Cancellation | 1 | 233599 → 225198 | 13656 → 13656 | 12 → 11 | 12 → 11 | 0 → 0 | 0 → 0 | 166 → 166 | 32 → 32 | 16 → 8 |
| Cancellation | 4 | 234046 → 217191 | 13660 → 13656 | 11 → 11 | 11 → 11 | 0 → 0 | 0 → 0 | 166 → 166 | 32 → 32 | 17 → 7 |
| Cancellation | 8 | 254912 → 230822 | 13584 → 13652 | 12 → 12 | 12 → 12 | 0 → 0 | 0 → 0 | 166 → 166 | 32 → 32 | 14 → 14 |

### Conservative scanning

The earlier counter measured the whole parked-stack span. The candidate measures actual aligned conservative loads and reports exact-slot bytes skipped separately, on the same parked-stack scope. Totals include changing numbers and depths of parked stacks, so subtracting across runs is not a measure of the optimization in isolation. The new skip counter is the within-run saving against scanning every aligned slot.

| Workload | Carriers | Parked-stack bytes before → actual bytes after | Exact slot bytes skipped after |
| --- | ---: | ---: | ---: |
| Mixed | 1 | 4027760 → 4392080 | 0 |
| Mixed | 4 | 8948336 → 9492128 | 8848 |
| Mixed | 8 | 16430416 → 15938896 | 2080 |
| Allocation | 1 | 19597056 → 18686208 | 0 |
| Allocation | 4 | 49816736 → 48168096 | 7056 |
| Allocation | 8 | 88976240 → 98724976 | 10544 |
| Cancellation | 1, 4, 8 | 0 → 0 | 0 |

There are two distinct changes. A FIFO open previously kept a mutator active inside libc. It now publishes a blocked region before entering libc, and the FIFO regression forces a collection before creating the writer. Separately, the conservative scanner now walks the sorted exact-root addresses alongside the stack. It neither loads those exact words nor performs a binary lookup for each pair-shaped candidate. These results do not prove a general pause or throughput win: parked-stack volume grows in some cases, and the 1-carrier allocator is slower in this sample.

### Continuation marks trial

| Carriers | Lookup baseline → trial µs | Copy baseline → trial µs |
| ---: | ---: | ---: |
| 1 | 19317 → 19294 | 31850 → 34705 |
| 4 | 18744 → 18915 | 32339 → 34658 |
| 8 | 18669 → 19333 | 33250 → 37777 |

The same measurement batch included a Scheme trial that filled result vectors directly instead of constructing a temporary list. Copying was slower at all three carrier settings, so the trial was reverted; only a regression for repeated/absent keys, false values, and fresh result vectors remains. No carrier defaults or cancellation algorithms were changed based on these timings.

### Blocking I/O on a carrier versus a helper

The `fifo-direct` and `fifo-helper` modes read one byte from the same FIFO with an independent, delayed writer. The `custom-direct` and `custom-helper` modes read one byte through a custom port callback that sleeps for 30 ms. The timer starts before submitting the blocking worker and stops when the second virtual thread (the runnable probe) executes. It includes task submission and any carrier startup, so it is neither pure enqueue-to-run latency nor total I/O time. The probe does not wait for the worker and several carriers can race to run it.

These are medians from five runs per mode on two Linux vCPUs, in microseconds:

| Carriers | FIFO direct → helper | Custom port direct → helper |
| ---: | ---: | ---: |
| 1 | 135354 → 166 | 30227 → 141 |
| 4 | 257 → 2000 | 190 → 190 |
| 8 | 296 → 257 | 279 → 265 |

With one carrier, a helper makes progress possible while the I/O waits. With spare carriers or CPU oversubscription there is no consistent latency win from offloading a single operation. These numbers justify isolating bounded blocking work, not increasing the default carrier count. Helpers now start only when blocking work is submitted; the native waiter regression covers cancellation and waiter-list removal after collection.

Reproduce with `python3 tools/bench_scheduler_gc.py --runs 5 --mode fifo-direct --mode fifo-helper --mode custom-direct --mode custom-helper`. Use `--runtime` with `NPL_NATIVE_PATH` set to the matching native packages to compare two archives while keeping the Scheme compiler and workload fixed.

### Eager versus on-demand helpers

The table compares the eager and on-demand helper archives on the same host, with five runs per carrier count and the same Scheme program and 64 KiB starting nursery. The allocation workload performs one million allocations per run. Each row reports the median of the per-run values. Other verification was running on the two-vCPU host, so the timings are not a controlled throughput comparison.

| Carriers | Allocation runtime (ms) | Block parks | Max STW park (ms) | Parked-stack scan (MB) | Max native cancel (µs) |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 448 → 616 | 14 → 11 | 0.001 → 0.001 | 19.93 → 5.56 | 14 → 287 |
| 4 | 747 → 575 | 22 → 21 | 12.21 → 6.38 | 47.88 → 45.14 | 3357 → 42 |
| 8 | 726 → 854 | 65 → 62 | 6.06 → 10.27 | 88.72 → 74.38 | 4669 → 1815 |

The cancellation column uses the separate 32-cancellation workload. Less parked-stack scanning is consistent with not starting idle helpers, but not proof that the same reduction holds for every scheduler mix. Wall time and maximum STW park are mixed, and the cancellation samples do not establish a stable latency win. Keep carrier count and helper cap unchanged until an isolated, larger-host run can separate oversubscription from scheduler costs.

## What is and is not precise

- **Escaping closures**: The native harness checks a young nested pair moves and the closure reads its forwarded value. It checks the original root count after normal return and after an exception through a native callback.
- **Independently compiled global**: Compile the producer library and consumer into separate objects, publish the interface through `.nplm`, link them, then collect before reading the imported slot. The test rejects a pass unless the inner address changed and its contents and root count are correct.
- **Process-lifetime global slot table**: Compiler-emitted tables are visited and forwarded separately from per-thread roots. Their slots no longer enter the sort used to skip exact stack words. A regression initializes a table on a foreign pthread, detaches it, collects on another thread, and checks that the pair is still allocated and intact.
- **FFI**: A scoped C handle is tested across young-pair forwarding. The Scheme → C → Scheme regression verifies normal return and a caught exception; unwind restores the saved handle count and the surviving handle-scope pointer. Equal handle counts do not imply equal scope boundaries.
- **Conservative remainder**: Only explicitly registered exact stack words are excluded. There is no whole-frame exemption yet. Unknown C frames, register snapshots, unregistered generated values and copied continuation stacks retain conservative coverage. Whole-frame proof and an independent 4+ core/macOS measurement are still open. The skipped-byte counts are not evidence that old-generation compaction or parallel marking should be started.

## macOS arm64 follow-up

macOS 15.5, ten logical CPUs, 16 KiB pages. The same compiler and workload linked the published `0f3e8b8` archive and the locally built `0350b52` runtime. Each cell is the median of seven runs with `NPL_STATS=1` and a 64 KiB starting nursery. These were separate batches on a development machine, and the baseline overlapped the start of local verification. Build provenance and host load limit attribution to individual scheduler changes.

| Carriers | Million allocations wall (ms) | RSS (MiB) | Total STW park (ms) | Max STW park (µs) | Block parks | Parked-stack scan (MB) |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 194 → 160 | 8.6 → 8.4 | 0.054 → 0.034 | 1 → 1 | 14 → 12 | 15.94 → 15.33 |
| 4 | 1281 → 413 | 22.1 → 55.9 | 901 → 126 | 16763 → 392 | 21 → 18 | 41.09 → 107.46 |
| 8 | 844 → 990 | 26.8 → 76.3 | 549 → 485 | 15181 → 3282 | 34 → 33 | 68.92 → 238.65 |

| Carriers | FIFO probe direct → helper (µs) | Custom port probe direct → helper (µs) | Native cancel max (µs) | Caller cancel p50 / p95 / p99 (µs) |
| ---: | ---: | ---: | ---: | ---: |
| 1 | 119028 → 31 | 35044 → 34 | 707 → 14 | 20 / 951 / 9324 → 8 / 27 / 40 |
| 4 | 44 → 55 | 52 → 48 | 683 → 15 | 28 / 2550 / 5782 → 8 / 23 / 58 |
| 8 | 86 → 90 | 96 → 120 | 54 → 11 | 21 / 522 / 2252 → 9 / 109 / 752 |

The probe columns compare direct and helper modes within `0350b52`. Each cancellation run issued 32 native thread requests. Percentiles pool the 224 caller-observed samples per carrier configuration and use nearest ranks. The candidate's loopback TCP, FIFO, custom port and allocation mix took 204 / 112 / 120 ms at 1 / 4 / 8 carriers, with maximum STW park medians of 1 / 1455 / 2219 µs. Same-frame mark lookup took about 14 ms and copy about 24 ms per 20,000 operations. Compile-and-link took 2.14 s with the older archive and 1.91 s with the newer archive, one sample each.

For this workload, offloading the blocking operation freed the sole carrier. With four or eight carriers the probe completed in tens of microseconds in either mode. At eight carriers the newer allocation batch traded lower maximum STW park for higher runtime, RSS and scan volume. The exact-slot skip counter for allocation measured 0 / 89728 / 243608 bytes in the candidate. Carrier and helper defaults stay at their existing values. A controlled comparison would alternate matched builds and measure saturated helpers and virtual-thread I/O cancellation.
