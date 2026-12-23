# Testing and CI

Use the smallest suite that can reject your change, then run broader checks if the change crosses a frontend or runtime boundary. Run commands from the repository root with Git, CMake, Ninja, a host C toolchain, and Guile 3 for the independent fixture oracle.

## Build and run

```sh
cmake -S . -B build -G Ninja
cmake --build build --target npli
build/bin/npli tools/run-tests.scm --suite unit --suite property
build/bin/npli tools/run-tests.scm --skip-current-fixed-point
```

Omit the last flag for the full gate including the relay. `--suite NAME` is repeatable. `NPL_NO_BUILD=1` reuses a complete prebuilt test tree; do not set it until the targets needed by the selected suite exist.

## Test layers

| Suite or check | Location | Use it to verify |
| --- | --- | --- |
| `unit` and `property` | `tests/unit/`, `tests/property/` | Library and tooling contracts; invariants under generated inputs. |
| `fixtures` | `tests/fixtures/` and `tools/expect-runner.scm` | Observable stdout, stderr, and status across native and interpreted execution; optional Guile oracle. |
| `compiler` | `src/compiler/tests/` and `tools/compiler-checks/` | Language/SRFI acceptance, compiler diagnostics, runtime behavior, FFI and separate artifacts. |
| `repl` | `src/repl/tests/` and `tools/repl-suites.sld` | Interactive transcripts and script behavior. |
| `runtime` and `toolchain` | `runtime/`, `tests/runtime/`, `tools/toolchain/` | GC, threads, I/O, native links, driver flags, install layout, and numeric oracles. |
| `libraries` | `tools/libraries.sld` and `tools/libraries-tests.scm` | Export origins, alias and library metadata, dependency direction, duplicates. |
| `fixed-point` | `tools/check_current_fixed_point.sh` | Byte-identical compiler self-compilation across generations. |
| Outside the local suite selection | `tools/run-chibi.scm`, `tools/diff_formal.py`, `tools/ast-grep/` | Independent R7RS behavior, differential checks for the Lean model, and structural lint. |

To reproduce weighted CI shards, run the compiled `build/tools/run-tests` helper from a full SDK build:

```sh
./build/tools/run-tests --suite unit --suite property --shard 2/4
./build/tools/run-tests --suite compiler --compiler-group language --shard 2/3
```

Fixture shards use `--suite fixtures --shard K/N` with one-based indices. Compiler sharding is for the `language` group; `runtime` and `contracts` are separate compiler groups. The Stage-1 job additionally builds a compiler from working-tree sources instead of treating the pinned bootstrap compiler as evidence of new code generation behavior.

## Unit test framework

Use `(npl test)` (also `(srfi 64)`), name assertions, and end standalone test scripts with `finish-tests` so a failed assertion fails the command. Compiler suites that include `framework.scm` run the same implementation. The compatibility API is not a full external SRFI 64 runner model: `test-error` checks that an error was raised rather than matching the optional type, and runner accessors are backed by the local harness. When error type matters, assert it explicitly with `guard`.

## Property tests

Use `(npl test property)` for invariants, such as a round trip, agreement with a simpler oracle, or equivalence of two operations. Record and replay the `property-seed` for failures. A small fixed regression should complement a generated property when the shrinker exposes a specific boundary.

## Expect fixtures

Use a fixture when the same program has to behave the same way under `npli` and `nplc`. Start from an adjacent `tests/fixtures/` directory and its `fixture.meta`; keep `behavior.scm` and expected results independent of the implementation under test. Record expected stdout, stderr, and status. Retain the Guile oracle if it owns comparable behavior; set `oracle=none` only if the behavior requires NPL extensions or Guile is not a suitable oracle. In that case state why and derive the expectations from the standard or documented NPL behavior, not by accepting unreviewed output. Register the fixture with the gate as appropriate.

### Fixture metadata and independent expectations

| Key | Required | Meaning |
|---|---|---|
| `name` | yes | fixture name in report lines |
| `native` | yes | source for the native lane |
| `repl` | yes | stdin transcript for npli |
| `repl-body` | no | appended to `repl.in` with a final `(exit)` |
| `guile` | unless `oracle=none` | Guile script (usually a private-library wrapper) |
| `oracle` | no | `none` skips Guile and reports `oracle-unavailable` |
| `guile-defect` | no | space-separated Guile versions to skip (`oracle-known-defect`) |
| `guile-defect-reason` | with `guile-defect` | required explanation |
| `expected-out` | yes | expected stdout |
| `expected-err` | yes | expected stderr |
| `expected-status` | yes | expected exit status |

### Adding a fixture

1. Create `tests/fixtures/<name>/` with `behavior.scm`, `native.scm`,
   `repl.in`, `guile.scm` (unless `oracle=none`), `expected.out`,
   `expected.err`, and `fixture.meta`.
2. Add `<name>` to `tests/fixtures/manifest.scm`. This is the only list to
   update; the runner discovers fixture directories through the manifest.
3. Run `build/bin/npli tools/expect-runner.scm tests/fixtures/<name>`.

Fixtures outside the gate (`core-bindings`, `smoke`, `integer-io`,
`port-wrappers`) are still runnable directly with the same command.

## CI tiers

| Trigger | Verification |
| --- | --- |
| PR to `master` | `Linux gate` remains the stable aggregate check. Documentation-only PRs skip the SDK build; other PRs run ordinary suites selected by changed paths. Runtime, QBE backend, runtime harness and CI workflow changes add one fixed-4-KiB smoke step to the existing runtime job, not another job or a matrix. Bootstrap-sensitive changes retain the fixed-point check. PRs do not run the full GC pressure matrix or collect whole-repository coverage. |
| Push to `master` | Full ordinary Linux suites, formal witnesses, and strict bootstrap fixed point. The verified seed must publish after the Linux gate and fixed-point job succeed; the master publication gate fails on a skipped or failed publish. No automatic GC pressure matrix, whole-repository instrumentation, or sanitizers on each push. |
| Nightly, Monday through Saturday at 08:41 UTC | Runtime tests, precise-root and concurrent error regressions, 4 KiB nursery tests at 1, 4, and 8 carriers, ASan and TSan. Does not publish a seed. |
| Sunday at 08:41 UTC | Full verification, small-nursery verification, sanitizers, profiler contracts and whole-repository execution coverage. |
| Manual dispatch | Full verification, small-nursery verification and sanitizers. The `coverage` toggle defaults to on; turning it off omits repository instrumentation and its profiler contract job. |

Fixture and unit shards use deterministic cost estimates from CI logs. These estimates affect test placement, not selection, and a single unsharded run retains the original order.

The fixed-4-KiB smoke step uses prebuilt native tests for error status, root relocation, FFI handles, write barriers and waiter lifetime. It sets `NPL_GC_NURSERY_FIXED=1`, which disables growth of the nursery budget; individual allocations and concurrent thread-local buffers can still exceed that budget. On scheduled and manual runs, separate runtime steps exercise concurrent errors and 1, 4 and 8 carriers.

The full small-nursery matrix runs only on Sundays or manual dispatch, independently of the manual coverage toggle. It reuses the ordinary SDK and reruns executable suites with `NPL_GC_NURSERY_BYTES=4096` (adaptive from a 4 KiB initial size) and `NPL_GC_VERIFY=10`. Tests that explicitly select their own heap configuration retain those settings. The strict three-generation bootstrap comparison remains a separate job. `NPL_SUITE_CHILD_DEADLINE_SECONDS=900` applies only to child processes in the stress matrix; ordinary suites keep their 120-second default. The matrix runtime shard archives the scheduler measurements as `scheduler-gc-samples`.

## Execution coverage

On the weekly coverage run and an instrumented manual dispatch, CI builds an instrumented SDK alongside the ordinary pinned SDK. This measures execution of the compiler, evaluator/REPL, CLI, imported libraries, and CI tools as well as programs they compile or interpret. Fixed-point, separate-module, and canonical SSA comparisons still inspect uninstrumented outputs. The instrumented producer itself can emit ordinary code.

The aggregator refuses missing or empty shards and incompatible profiles. It inventories tracked Scheme sources and reports **mapped but not hit** separately from **not mapped**. The second can indicate an unsupported instrumentation path or an unmapped file, not dead code. Anonymous input has no file location; runtime-only reader directives can force uninstrumented interpretation. Pure C sanitizer binaries, structural lint, and independent external oracles do not count as Scheme execution coverage.

The aggregate CI floors are **84% line, 70% branch, and 69% condition** across mapped repository sites, not per-file or changed-line thresholds. The separate profiler contract job checks native/evaluator parity, concurrent counts, stale-source rejection, and report threshold behavior. See [Tests and coverage](../guide/toolchain/testing.md) for running coverage on your own package.

To inspect a CI run, download `repository-execution-coverage` at the exact tested source revision:

```sh
gh run download RUN_ID -n repository-execution-coverage -D coverage-artifact
genhtml --branch-coverage --rc check_data_consistency=0 \
  coverage-artifact/repository-coverage/lcov.info \
  --output-directory coverage-html
```

Open `coverage-html/index.html` for line and branch views. The `genhtml` switch permits independent line and branch counts; it does not change the CI threshold. Read `summary.txt` or `summary.json` for NPL's independent conditions, `inventory.json` for map coverage, and the raw inventory logs for scan failures. `NPL_PROFILE_REQUIRED=1` turns a profile-write failure into a hard failure in instrumented jobs.

### Triage a coverage failure before changing a threshold

1. Confirm the final job received each expected profile shard. A failed or missing producer invalidates the combined result; rerun that producer rather than lowering the floor.
2. Open the aggregate summary and check the failing metric. LCOV renders line and branch results, but reports independent condition sites only through the NPL text or JSON report.
3. For an uncovered file, check whether it has a source map. An unmapped file points to source discovery, instrumentation, a loader fallback, or a revision mismatch. A mapped zero-hit file instead needs a test or a path that loads and runs the code.
4. Re-run the smallest relevant suite against the same source revision, with comparable probe flags. Native profiles normally use whole-program instrumentation; preserve ordinary builds for ABI, separate-compilation, and relay comparisons.
5. Check the compile and runtime budgets separately. Slow compilation of an instrumented program is not itself a runtime watchdog failure. Profile data must be written before making any coverage claim.

The inventory includes tracked Scheme files from the libraries, compiler/REPL, CLI, related tools, examples, and formal witnesses; fixture inputs are not counted as production coverage. The aggregator supplies zero-count maps for additional libraries without running their initializers. Runtime-only read directives can force a script through the ordinary reader even though loaded libraries still contribute probes. At the source level, standalone atoms need not be independent line sites, and final tail operands of short-circuit forms are not wrapped solely to force a condition counter. Consult the profile contract rather than assuming coverage means that each display line was independently instrumented.

## Validate a change

- **Docs**: Run `npm ci` and `npm run docs:build` in `docs/`; execute changed runnable examples.
- **Library**: Add a unit or property case; add a fixture when both backends need to agree. Run `libraries` when library metadata or export ownership changes.
- **Runtime**: Run the affected runtime and toolchain suites, including GC/sanitizer checks as applicable.
- **Frontend or compiler**: Check both backends, run compiler acceptance, and use [Bootstrap and seed maintenance](bootstrap.md) if the change affects canonical compiler output or seed compatibility.

## Check library metadata

`(tools libraries)` walks every file under `lib/`, reads all `.sld`
definitions and their includes, and derives the binding graph from the
source. It checks:

- every export is defined exactly once locally, or resolves through an
  import (including `(npl internal primitive)` and C-backed bindings);
- duplicate exports, duplicate definitions, and export/import collisions;
- import conflicts by binding origin, including `only`/`except`/`prefix`/
  `rename` and alias re-exports;
- cycles in the library import graph;
- layer rules: internals -> scheme -> npl -> demo/srfi, with SRFI aliases
  not importing other SRFIs.

No alias table is maintained: an alias export is valid when its origin
resolves through the canonical library. The old `check_srfi_exports.py`
table was removed.

`(tools libraries)` runs three definition checks in the gate:

1. **Export origins** (`check-export-origins`). Each external name is
   followed through the import graph to its final `define:KEY#NAME`,
   `define-c-primitive:KEY#NAME`, `define-c-function:KEY#NAME`, or
   `primitive:NAME`. Re-exporting one definition is never a conflict. A name
   that reaches different definitions must be listed, with its defining
   libraries, in `tools/libraries/export-origin-exceptions.scm`; only names
   a SRFI or R7RS library exports may be listed, and the report says "add an
   exception" for those and "rename one definition" for anything else.
   Listed overlaps are printed as notes. A listed name that no longer
   conflicts fails as stale, so the list only shrinks.
   `npli tools/export-origins.scm` runs it standalone. The compiler reports
   a co-import of two such definitions as `conflicting imported binding:
   NAME (from (LIB A) and (LIB B))`.
2. **Duplicate definitions** (`check-duplicate-definitions`). Every
   top-level definition in `lib/` and `tools/` is normalized
   (`tools/libraries/identity.scm`: bound variables renamed by position;
   `and`/`when`/`unless`/`cond` rewritten to `if`; `(<= 0 x)`,
   `(not (negative? x))` rewritten to `(>= x 0)`). It fails when the same
   name has the same normalized definition in two source files (define once
   and import it), when one normalized definition of non-trivial size
   appears under different names, when a library outside `scheme/` and
   `srfi/` only forwards to another `npl/` library's export, and when two
   source files define different private helpers with one name. A file
   included by several libraries counts once.

`build/bin/npli tools/run-tests.scm --suite libraries` builds the native `library_checks` target
with Ninja on Linux and macOS. CI builds it before packing the toolchain and
runs `build/tools/library-checks --suite` in the library job. The checker shares
one source index across metadata, duplicate and origin checks. Each run reads
current library bodies and includes. The executable also runs
`tools/libraries-tests.scm` against small trees, including the stale-exception,
source-edit and re-export cases. Windows runs the same suite with npli.

Shared tooling helpers live in `(npl util)` (paths, `exact-natural?`) and
`(npl test util)` (files, processes, environment); string searches come from
`(npl string)`.

## What the repository checks beyond library APIs

`(tools toolchain)` runs the current fixed-point relay, GC stress, numeric
oracle, driver, install-layout, and core-consistency checks through
`run-process*` and file assertions. They are normal NPL functions, not shell
subprocesses.

`(tools repl-suites)` is the NPL REPL/script acceptance layer. `check_relay_scripts.sh` exercises process-group cancellation during bootstrap relay.

## Compiler suites and contracts

Run `build/bin/npli tools/run-tests.scm --suite compiler` from the checkout root.
`(tools compiler-acceptance)` builds a compiler from `build/bootstrap/current.ssa`,
compiles, links and runs the fixtures, and checks SSA and C extension output.
`tools/compiler-checks/{suites,runtime-errors,diagnostics}.dat` record expected
output and errors. `build/bin/npli tools/check-full-compiler.scm` also runs the
standalone runtime thread harnesses.

Run `build/bin/npli tools/bench.scm --runs 3 closures` for a four-implementation
comparison. On Darwin and Linux (pidfd-capable kernels), `(npl process)` provides
`(run-process/measured argv input output stderr timeout-ms)`. The pair returned
contains exit status and CPU microseconds from waiting for that child. Timeout
kills its process group, reaps the child and returns status 124. File redirections
follow `run-process*`. SRFI 170 supplies the POSIX environment and directory
operations and explicitly leaves subprocess management outside its scope.

## The seed and relay

`build/bootstrap/current.ssa` is the compiler's own source compiled to QBE SSA. A
change to compiler sources, the shared frontend used by the compiler, or the
runtime ABI must be checked against the relay. A change to an ordinary user
library that cannot affect the compiler or bootstrap does not require seed
rotation.

```bash
tools/check_current_fixed_point.sh   # verify only
tools/update_current_ssa.sh          # verify, then update the seed pins
```

The relay prints the canonical seed line count and SHA-256; seed updates are
tracked in git history.

## Parallel-build smoke and working-tree compiler

Linux CI runs two additional regression gates:

- **`tools/ci/parallel-build-smoke.sh`**: builds and tests a multi-library schema-3 package with `npl -j 4 build` (cold and warm) and `npl -j 4 test`, then verifies default-on ORGASM bytecode caching under `$NPL_HOME/cache/orgasm` and cleanup via `npl cache clean`.
- **Stage-1 compiler regression (`tests/compiler-checks/pr65-73-stage1-regression.scm` and `tests/unit/pr65-73-audit-regression-test.scm`)**: builds a Stage-1 `nplc` from `src/compiler/main.scm` and verifies MIR/SROA, ORGASM VM/optimizer, reader, Unicode, lint, and rainbow fixes.

## Write regressions that separate the possible causes

For a binding or reader change, write a small explicit fixture first. It should have enough imports to run under a separate client and a case that a stale seed or evaluator would fail. If the behavior is portable Scheme, keep the Guile lane; if it is an NPL extension, document the independent rationale for each expected output. Do not copy native stdout into the expected file until you have checked it against that rationale.

For a runtime bug, split “reaches the code” from “asserts the contract.” A GC regression needs a surviving value across the relevant allocation or safepoint. A scheduler regression needs completion under a bounded wait, and should not rely on arbitrary sleep ordering. An FFI regression should exercise invalid arguments and cleanup as well as a successful call, and cover both the static executable and dynamically loaded path when the change affects both.

For a numeric or representation change, use deterministic edge cases as well as a property or an independent oracle. A named assertion makes it possible to connect a failure with a specific boundary after sharding.
