# NPL ast-grep Lint Suite (C + Scheme/NPL + shell + YAML)

Turns recurring agent and code-review defects into generalized structural AST
rules using [ast-grep](https://ast-grep.github.io/) +
[tree-sitter-scheme](https://github.com/6cdh/tree-sitter-scheme) (for `.npl`,
`.sld`, `.scm`) alongside ast-grep's built-in `c`, `bash` and `yaml` parsers.

`bash` and `yaml` were added because every finding in PR #13 lived in
`tools/*.sh` and `.github/workflows/ci.yml`, which were previously unscanned:
a `while read` loop dropped the final line, and a `tee` pipeline without
`pipefail` published empty outputs so every downstream `if:` gate skipped —
both turned CI silently green.

## Quick Start

1. Install `ast-grep` (`npm install -g @ast-grep/cli@0.51.3` or `cargo install ast-grep`).
2. Build the local `tree-sitter-scheme` parser into `.cache/ast-grep/` (gitignored):
   - Windows (PowerShell): `.\tools\ast-grep\setup.ps1`
   - Linux / macOS: `./tools/ast-grep/setup.sh`
3. Run rule unit tests + full scan:
   - Windows (PowerShell): `.\tools\ast-grep\lint.ps1`
   - Linux / macOS: `./tools/ast-grep/lint.sh`
   - Direct CLI: `ast-grep scan --custom-languages allow runtime src lib tools .github`

## Severity and the CI gate

`ast-grep scan` exits non-zero **only** for `severity: error`. `warning` and
`hint` print but pass, which is how a rule that needs per-hit human triage ships
without blocking merges. Use `error` only when every hit is a defect:

- `error` — the pattern is unambiguous, or it is a pure regression guard with
  zero live hits.
- `warning` — detection is structural but "is this a defect here?" needs
  judgment (loop bounds, lock ownership, whether a call happens before or after
  an allocation). Say so in the `note:`.

## Boundary with Repository Library Checks

- **Per-file structural invariants (fast, <1s)** live here in `tools/ast-grep/rules/`
  and run on every PR in the `AST lint` CI job—including
  `scheme-no-redefine-shared-util`, which prevents re-implementing helpers
  already exported by `(npl util)` and `(npl test util)`.
- **Cross-file library invariants** (arbitrary duplicate private definitions
  across all 94 libraries, export-origin tracking, symbol coverage) are enforced
  by the NPL suite in `tools/libraries/duplicates.scm` and `tools/libraries/` in
  the `Linux gate` CI job. ast-grep is single-file, so anything needing the
  import graph belongs there, not here.

## Layout

- `sgconfig.yml` — Root config registering `customLanguages.scheme` (`.npl`, `.sld`, `.scm`), rule directory, and test directory.
- `tools/ast-grep/rules/c/` — Generalized C runtime & native-package rules.
- `tools/ast-grep/rules/scheme/` — Generalized Scheme / NPL compiler & library rules.
- `tools/ast-grep/rules/bash/` — Shell rules for `tools/**`.
- `tools/ast-grep/rules/yaml/` — GitHub Actions workflow rules.
- `tools/ast-grep/rule-tests/` — Positive (`invalid`) and negative (`valid`) tests for every rule (`ast-grep test`).

## Authoring Gotchas (verified on ast-grep 0.51.3)

These cost real time while writing this suite. Check them before debugging a
rule that "should" match.

1. **Single-argument C call patterns never match.** `foo($X)`, `foo($$$X)` and
   `foo()` are mis-parsed by tree-sitter-c as a `macro_type_specifier`
   (a declaration), producing an `ERROR` node. Two- and three-argument patterns
   parse correctly as `call_expression`. Use
   `kind: call_expression` + `has: { field: function, kind: identifier, regex: ... }`
   instead of `pattern: foo($X)`.
2. **`has:` matches direct children only** unless you add `stopBy: end`. A rule
   silently matching nothing is almost always a missing `stopBy: end` — note that
   `field_identifier` sits under a `field_expression`, so
   `has: { kind: field_identifier }` on a `binary_expression` needs it too.
3. **`NplVal x = CTX->f;` is an `init_declarator`, not an `assignment_expression`.**
   Rules about "value read into a local" must cover both, with `field: declarator`
   / `field: value` for the declarator form.
4. **Quote any pattern containing `#`.** An unquoted `pattern: (guard $C $E #t)`
   is truncated at the YAML comment marker and then over-matches.
5. **`constraints:` is a top-level key of the rule config**, not a key inside
   `rule:` (putting it inside `rule:` is a YAML parse error).
6. **Never put an unbound metavariable inside `inside:` / `not:`.** It silently
   matches everything. Use metavariable-free `kind:` + `regex:` in relational
   clauses. A metavariable only unifies with a `pattern` in the *same* rule chain.
7. **`follows:` / `precedes:` returned zero matches** even for adjacent calls, so
   ordering ("allocation after the read") is not expressible. Approximate with a
   function-level "both present" form and `severity: warning`.
8. **A top-level `any:` of bare `pattern:` entries fails** with "Rule must specify
   a set of AST kinds". Wrap it: `all: [ { kind: list }, { any: [...] } ]`.
9. **`field:` is only legal on relational rules** (`has` / `inside`), not as a key
   of an `any:` item.
10. **`nthChild` is 1-based and cannot be negative.** For `test-assert` the
    asserted expression is `nthChild: 2` in the 1-arg form and `nthChild: 3` in
    the `(_ name expr)` form.
11. **Some C types parse as `primitive_type`, not `type_identifier`** —
    `size_t` and `uint64_t` are `primitive_type`, while `NplVal` is a
    `type_identifier`. Cover both kinds when matching scalar declarations.
12. **`do { } while (cond);` wraps `cond` in a `parenthesized_expression`**,
    whereas `for (; cond; )` puts the call directly in the `condition` field.
13. **`files:` globs resolve against the config root**, so scanning a scratch file
    outside the repo will not apply them. Rule *tests* ignore `files:`, which is
    why a snippet can pass a test yet not be reported in a real scan.

## Rules considered and rejected

Recorded so they are not re-added naively. Each was written, measured against
the tree, and dropped because its hits were false positives that ast-grep
cannot exclude.

- **`c-no-datum-walk-without-pair-validation`** — flags a `while` loop that
  walks with `npl_car`/`npl_cdr` under only a nil check. Its one hit,
  `runtime/read.c npl_reverse_onto`, is safe: every caller passes a
  reader-built or `array_collect`-built proper acyclic list, and the untrusted
  array path is already protected because `array_collect` calls the
  Floyd-guarded `array_proper_list_p` before traversing. The rule cannot tell an
  untrusted walk from a walk over a list the same subsystem just built.
- **`c-no-loop-poll-without-cancel-cleanup`** — flags a function that owns
  `malloc`'d scratch and polls inside a `for` loop without
  `npl_cleanup_push`/`tail_buffers`. Its one hit, `npl_apply_tail`, polls at
  line 109 and allocates at line 115, so the poll cannot unwind past a `free`
  for a buffer that does not exist yet. Needs ordering.
- **`c-no-longjmp-landing-without-gc-root-restore`** — flags a `setjmp` landing
  in a function that registers GC roots but never restores the root count. Its
  one hit, `runtime/thread-entry.c:128`, registers its only root at line 173,
  *after* the landing, so a `longjmp` cannot skip its `npl_gc_unroot`. Needs
  ordering.

The last two need "X happens before Y", which `follows:`/`precedes:` cannot
express in ast-grep 0.51.3 (they returned zero matches even for adjacent
calls). Both hazards are already stated as principles in `AGENTS.md` ("Explicit
resource and error lifetimes") and in `docs/procedure-representations.md`, so
they belong on a review checklist rather than in a rule that fires on correct
code.

## Turning a New Mistake into a Rule

Whenever a review or bug catches a repeatable pattern:

1. Generalize from the specific incident to the full defect class (e.g. `_rmdir` -> all narrow Win32/CRT path APIs; one duplicate helper -> all shared `(npl util)` helpers).
2. Measure the live hit count first (`ast-grep scan --filter <id> runtime src lib tools .github`).
   Classify every hit as a true or false positive *by reading the code*, then
   narrow with `files:` / `ignores:` / extra clauses. Do not ship a rule whose
   hits you have not looked at.
3. Add or extend a rule YAML under `tools/ast-grep/rules/{c,scheme,bash,yaml}/`
   with a clear `message`, a `note` that cites the originating PR and explains
   known limitations, and a `fix:` rewrite where feasible.
4. Add matching `valid` and `invalid` cases in `tools/ast-grep/rule-tests/`.
   A regression guard with zero live hits is only useful if the `invalid` case
   proves the rule still fires on the buggy shape.
5. Verify with `.\tools\ast-grep\lint.ps1` (or `./tools/ast-grep/lint.sh`).
