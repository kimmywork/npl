# Verification

Build the toolchain once and run the NPL test runner from the checkout root.

```bash
cmake -S . -B build -G Ninja
cmake --build build --target npli
build/bin/npli tools/run-tests.scm --skip-current-fixed-point
build/bin/npli tools/run-tests.scm
```

Runner options:

- `--suite NAME` (repeatable) runs only the named suite(s): `fixed-point`,
  `libraries`, `runtime`, `toolchain`, `repl`, `compiler`, `fixtures`,
  `unit`, `property`.
- `--shard K/N` runs 1-based round-robin shard `K` of `N` for `fixtures`.
- `NPL_NO_BUILD=1` reuses a prebuilt `build/` tree without invoking CMake/Ninja
  (used by parallel CI verification jobs after the build job).
- `--skip-current-fixed-point` skips the gen1/gen2/gen3 relay check.
- `--skip-legacy` runs only the fixture manifest, unit, and property suites.
- `--properties-only` runs only the property suites (it skips fixtures,
  unit self-tests, and legacy adapters).

The runner prints one `PASS`/`SKIP`/`FAIL` line per stage and exits with the
number of failures. Legacy shell checks are called as adapters; fixture and
property discovery is already NPL-native. `NPL_TEST_LC_ALL` overrides the
UTF-8 locale used for Guile comparisons.

The main gate no longer includes a frozen bootstrap chain: the permanent
chain and stage0 were removed, and their freeze commits are recorded in
`docs/bootstrap.md`.

## Test layers

| Layer | Location | Purpose | Driver |
|---|---|---|---|
| Unit/acceptance | `src/compiler/tests/` | compiler and runtime behavior, negative contracts, C extensions | `(tools compiler-acceptance)`, `(npl test)` |
| Framework self-tests | `tests/unit/` | `(npl test)` behavior | `(npl test)` |
| Expect fixtures | `tests/fixtures/` | identical observable result on native, npli, and Guile | `(npl test expect)` |
| Property tests | `tests/property/` | deterministic generated inputs | `(npl test property)` |
| Numeric oracle | `tests/numeric/` | exact numeric substrate against Guile | `(tools toolchain)` |
| Upstream suite | `tests/chibi/` | independent chibi R7RS suite | `tools/run-chibi.scm` |
| Library metadata | `(tools libraries)` | exports, imports, cycles, layering, alias re-exports, final export origins | `tools/run-tests.scm` |
| Native link modes | `(tools link-modes)` | static/shared artifacts, dependencies, size and import footprint | `tools/run-tests.scm` |
| Toolchain checks (NPL) | `(tools toolchain)` | current fixed point, GC, numeric oracle, driver, install, core consistency | `tools/run-tests.scm` |
| Repository execution coverage | `Repository execution coverage` CI job | combined runtime coverage and uncovered-source inventory across the Scheme test jobs | `tools/ci/coverage-inventory.sh` |
| Toolchain checks (legacy) | `tools/check_*.sh` | relay cancellation | shell adapters (remaining migration debt) |

`tests/fixtures/` now contains both R7RS cases and NPL extension cases
(`native-packages`, `native-zlib`, `unix`, `time`, `match-extensions`,
`syntax-case-npl`, ...). The directory name is historical; the fixture
manifest and `fixture.meta` describe the behavior, not an R7RS-only claim.

## Unit test framework

`(npl test)` is an SRFI 64-compatible framework; `(srfi 64)` is an alias.
The implementation is `lib/npl/test/core.scm`. Historical suites include
`src/compiler/tests/framework.scm`, which includes the same core, so both
import styles share one implementation.

```scheme
(import (scheme base) (npl test))

(test-begin "arithmetic")
(test-equal "addition" 4 (+ 2 2))
(test-assert (> 3 2))
(test-error (car '()))
(test-skip 1)
(test-end "arithmetic")
(finish-tests "arithmetic")   ; NPL gate summary + exit status
```

Forms: `test-begin`, `test-end`, `test-assert`, `test-equal`, `test-eqv`,
`test-eq`, `test-inexact`, `test-error`, `test-expect-fail`, `test-skip`,
`test-group`, `test-group-with-cleanup`, `finish-tests`, and the runner count
accessors. `test-identity` and the legacy
`(test-equal "name" (lambda () expr) expected)` form are NPL extensions so
existing suites keep working.

`finish-tests` keeps the historical output and exit status:

```
PASS <suite> <count>
FAILED <suite> <failures>/<total>
```

New suites can import `(npl test)` and call `finish-tests`; the old
`(include "framework.scm")` form remains valid.

The implementation follows SRFI 64's immediate model. A later layer can add
SRFI 269-style first-class `test`/`suite` definitions for filtering and
re-running subsets; the fixture manifest already separates discovery from
execution. `test-error` accepts an error-type argument but currently only
checks that an error was raised; `test-inexact` compares with `=`.

## Property tests

`(npl test property)` follows the SRFI 252 shape; `(srfi 252)` is an alias.
Generators are thunks, and `property-seed` makes runs deterministic.

```scheme
(import (scheme base) (npl test) (npl test property))

(test-property (lambda (a b) (= (+ a b) (+ b a)))
               (list (exact-integer-generator) (exact-integer-generator))
               200)
(test-property-error (lambda (x) (error "boom" x))
                     (list (exact-integer-generator)))
(finish-tests "pbt")
```

Built-in generators: `boolean-generator`, `bytevector-generator`,
`char-generator`, `exact-integer-generator`/`integer-generator`,
`exact-real-generator`, `real-generator`, `number-generator`,
`rational-generator`, `complex-generator`, `string-generator`,
`symbol-generator`. A custom generator is any thunk returning a value or an
eof object.

`test-property` runs one recorded test per property, not one per generated
input. Failures report the generated values. `test-property-expect-fail`,
`test-property-skip`, `test-property-error`, and
`test-property-error-type` cover the other SRFI 252 outcomes.

Add a property suite as `tests/property/<name>.scm`; the runner discovers it
with `glob`.

## Expect fixtures

A fixture directory contains `fixture.meta`, a native source, a REPL input,
expected stdout/stderr/status, and optional Guile settings. `(npl test
expect)` compiles and runs the native source, feeds the REPL transcript, runs
the Guile oracle when requested, and compares all three surfaces.

The implementation is `lib/npl/test/expect.sld`; the CLI is
`tools/expect-runner.scm`.

### `fixture.meta`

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

## Library metadata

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

## Execution coverage

The repository coverage job replaces the static export-name-in-assertion
check and its baseline.
The ordinary SDK is still built from the verified seed. A separate SDK
compiles the compiler, REPL/evaluator, project CLI and CI helpers with probes.
Executing one of these binaries records its own implementation and relevant
internal libraries. SDK build scopes avoid instrumenting the entire imported
standard library in every helper executable; runtime test targets cover
shared libraries separately. In addition,
the semantic compiler tests, native fixtures, formal differential test, and
unit and property suites instrument the programs they compile and run.
Coverage tests allow up to four minutes for an instrumented native
compilation without changing the two-minute runtime-test watchdog.
CI also sets `NPL_PROFILE_INTERPRETED=1` so script and interactive
interpreter tests can record repository libraries they evaluate. Anonymous
input without a source-file location is not attributed to a repository file.
If the frontend cannot parse an interpreted file (for example it uses a
registered runtime-only reader directive), evaluation uses the ordinary
stream reader and that file has no source probes. Loaded libraries can
still contribute coverage.
Checks that inspect normal SSA, separate-module artifacts, or reproducible
bootstrap output keep those outputs uninstrumented; an instrumented compiler
can emit ordinary code. The fixed-point job builds the bundle emitted by a
profiled producer and checks that its next generation emits the exact
canonical SSA. Probes can change the order in which the profiled producer
numbers independent SSA temporaries in its own output.

The build-tool replay, formal, library, runtime, toolchain, REPL, compiler,
both fixture shards, unit/property, fixed-point and profiler contract jobs
publish separate profile shards. CI opts into `NPL_PROFILE_REQUIRED=1`,
so an active profiler's output failure also fails the process instead of
silently leaving a partial shard. Unit and property tests run in four weighted
matrix shards. Compiler acceptance runs three weighted language/SRFI shards
plus separate runtime, contracts, and Stage-1 shards; related configurations
that reuse a binary stay together. Matrix fail-fast is disabled, so a failed
job can be rerun independently while keeping successful shards. Test timings
affect scheduling only. For example:

```sh
./build/tools/run-tests --suite unit --suite property --shard 2/4
./build/tools/run-tests --suite compiler --compiler-group language --shard 2/3
```

The final job rejects missing or empty execution shards,
incompatible shared sites and source revisions, and missing hits in required
compiler, frontend, evaluator, REPL and CLI surfaces. It inventories tracked
Scheme sources in `lib/`, `src/`, `apps/`, and supporting tools, formal
witnesses and examples (excluding test fixtures),
registers zero-count maps for additional libraries without running their
initializers, and reports files with zero hits separately from files with
no map. CI requires at least 84% line, 70% branch and 69% condition
coverage in the merged profile. These are repository-wide floors on mapped
sites, not separate thresholds on changed lines. The three-library
contract checks use their own thresholds.
Pure C sanitizer binaries, structural lint and external oracles
do not contribute Scheme coverage. Publishing the bootstrap release is a
post-gate deployment, not a coverage-producing test stage. Metadata,
duplicates and export origins remain in the original job; it no longer
maintains a coverage list of export names or exceptions.

Download the `repository-execution-coverage` artifact from the Actions run.
In a checkout of the exact source revision tested by that run, use
[`genhtml`](https://manpages.ubuntu.com/manpages/noble/man1/genhtml.1.html)
from LCOV to render the line and branch counts:

```sh
gh run download RUN_ID -n repository-execution-coverage -D coverage-artifact
genhtml --branch-coverage --rc check_data_consistency=0 \
  coverage-artifact/repository-coverage/lcov.info \
  --output-directory coverage-html
```

NPL tracks line and branch probes independently, so a line may run without
the branch on it being evaluated. The `genhtml` setting above disables its
consistency check for that case; it does not change CI's threshold check.
Open `coverage-html/index.html` to drill into uncovered lines and branch
outcomes by file. The LCOV export does not include NPL's independent
condition counts; see `summary.txt` for missed condition sites by line and
column, or `summary.json` for machine-readable counts. Use `inventory.json`
to distinguish files mapped with no hits from files with no probe map. A
missing map is not evidence that the file is dead. Failed fallback scans
are included under `repository-coverage/inventory-raw/log/`.

The profiler contract job also checks native/interpreted parity, exact
concurrent counts, stale-source rejection and threshold failures. It builds
the parity inputs with the ordinary SDK, then measures the coverage CLI
while verifying those inputs. The final aggregator itself is not measured
in the report it is writing.

```sh
npl test --coverage --backend npli --coverage-out coverage/interpreted.nplprofraw
npl test --coverage --backend nplc --coverage-out coverage/native.nplprofraw
npl coverage merge coverage/interpreted.nplprofraw coverage/native.nplprofraw -o coverage/merged.nplprofraw
npl coverage report coverage/merged.nplprofraw --format text --out coverage/summary.txt \
  --format json --out coverage/summary.json --format lcov --out coverage/lcov.info \
  --min-line 70 --module lib/example.sld --min-branch 50
```

`npl test --coverage` inventories unexecuted `.sld` modules under the chosen
source directory (`lib/` by default if present, otherwise `src/` if present).
Use `--source-dir` to change it. `*-test.scm` is excluded by default; project
`.nplcovignore` and repeatable `--ignore` rules use relative glob patterns,
with `!` to reinclude a matching path. Bare filenames match in any directory.
The report exits 3 if a threshold fails and still writes the requested reports.
Merge rejects mixed source fingerprints for the same path by default.

For standalone programs, run `npli --profile program.scm`, or build with
`nplc --profile program.scm -o program` and then run the executable with
`NPL_ENABLE_PROFILING=1`. Set `NPL_PROFILE_OUT` to a path with `%p` (PID)
or `%t` (timestamp) to keep concurrent results separate. Set
`NPL_PROFILE_ROOT` to the project root if the process runs from elsewhere.
Native profiling currently uses a whole-program build, not separate module
artifacts. Final potentially tail-calling short-circuit operands are not
wrapped as conditions. Line probes attach to compound expressions, so
standalone reader atoms need not appear as their own line. In interpreted
code, probes execute directly in the VM without adding continuation frames.

## Toolchain checks in NPL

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
change to `src/compiler/` or the runtime ABI requires a relay; `lib/` changes
do not.

```bash
tools/check_current_fixed_point.sh   # verify only
tools/update_current_ssa.sh          # verify, then update the seed pins
```

The relay prints the canonical seed line count and SHA-256; seed updates are
tracked in git history.

## What to run for a change

| Change | Required |
|---|---|
| `lib/**` only | `build/bin/npli tools/run-tests.scm --skip-current-fixed-point`; add/extend a unit, property, or expect test |
| `src/compiler/**` | as above plus `tools/update_current_ssa.sh` (two-step if codegen changed) |
| `runtime/**` | as above plus the `runtime GC` suite in `(tools toolchain)`; ABI changes need a relay |
| `tools/**` | the affected check plus `tools/check_relay_scripts.sh` |
| documentation only | every `](…)` target under `docs/` and `.agents/design/` exists |

Before a milestone, run the gate on macOS and Linux
(`build/bin/npli tools/check-linux.scm --skip-current-fixed-point`), plus
`build/bin/npli tools/run-chibi.scm --native`.

## Parallel Build Smoke Test & Stage-1 Compiler Regression

Linux CI runs two additional regression gates:

- **`tools/ci/parallel-build-smoke.sh`**: builds and tests a multi-library schema-3 package with `npl -j 4 build` (cold and warm) and `npl -j 4 test`, then verifies default-on ORGASM bytecode caching under `$NPL_HOME/cache/orgasm` and cleanup via `npl cache clean`.
- **Stage-1 compiler regression (`tests/compiler-checks/pr65-73-stage1-regression.scm` and `tests/unit/pr65-73-audit-regression-test.scm`)**: builds a Stage-1 `nplc` from `src/compiler/main.scm` and verifies MIR/SROA, ORGASM VM/optimizer, reader, Unicode, lint, and rainbow fixes.
