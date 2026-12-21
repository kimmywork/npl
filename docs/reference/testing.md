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

## Execution coverage

CI builds an instrumented SDK alongside the ordinary pinned SDK. This measures execution of the compiler, evaluator/REPL, CLI, imported libraries, and CI tools as well as programs they compile or interpret. Fixed-point, separate-module, and canonical SSA comparisons still inspect uninstrumented outputs. The instrumented producer itself can emit ordinary code.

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

## Validate a change

- **Docs**: Run `npm ci` and `npm run docs:build` in `docs/`; execute changed runnable examples.
- **Library**: Add a unit or property case; add a fixture when both backends need to agree. Run `libraries` when library metadata or export ownership changes.
- **Runtime**: Run the affected runtime and toolchain suites, including GC/sanitizer checks as applicable.
- **Frontend or compiler**: Check both backends, run compiler acceptance, and use [Bootstrap and seed maintenance](bootstrap.md) if the change affects canonical compiler output or seed compatibility.
