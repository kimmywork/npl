# Check source with npl lint

Run `npl lint` from a package root to check the project, or give it a path to narrow the investigation. Lint reports issues without rewriting files.

```sh
npl lint src
npl lint --no-config src/main.scm
npl lint --output json .
```

The first command checks source under `src`. The second isolates a single file with defaults, which helps distinguish a source issue from a project rule. The third produces JSON for tooling. The exit status is `0` for no diagnostics, `1` when diagnostics were emitted, or `2` for usage, configuration, or I/O errors.

## Set a project rule

Save `.npl-lint.scm` at the package root to enable syntax checks and customize functional limits. The file is read as data, not evaluated.

```scheme
((exclude "generated")
 (rules
   (style/line-length (max-length 90))
   (style/import-sort (enabled #t))))
```

If a long line is intentional, limit the exemption to the relevant rule and line with `; npl-lint-disable-next-line style/line-length`. Unknown rules are errors; do not disable a whole category to hide one report. Use [Rainbow](rainbow.md) for a missing closing delimiter and [Tests](testing.md) for behavioral correctness.

## Configure rules for an existing codebase

Configuration is read as a single Scheme datum and recursively merged with defaults. Unknown keys, unknown rule IDs, and invalid value types fail fast with exit code `2`.

```scheme
((exclude "generated" "vendor")
 (rules
   (style/line-length (enabled #t) (severity warning) (max-length 100))
   (style/sexpr-depth (enabled #t) (max-depth 8))
   (style/import-sort (enabled #t))
   (style/export-sort (enabled #t))
   (definition/unused (enabled #t))
   (reachability/unused-import (enabled #t))))
```

## Suppression Directives

Line-comment suppressions require explicit rule IDs:

- `; npl-lint-disable-line <rule-id>...`
- `; npl-lint-disable-next-line <rule-id>...`
- `; npl-lint-disable <rule-id>...`
- `; npl-lint-enable <rule-id>...`

Missing rule IDs, unknown rule IDs, and unpaired `npl-lint-enable` directives produce `linter/suppression` error diagnostics, which cannot be suppressed.

## Built-in Rules

| Rule ID | Layer | Default | Severity | Options |
| --- | --- | --- | --- | --- |
| `style/line-length` | `text` | enabled | `warning` | `max-length` (default `100`) |
| `style/trailing-whitespace` | `text` | enabled | `warning` | — |
| `style/newline-at-eof` | `text` | enabled | `warning` | — |
| `style/definition-length` | `text` | enabled | `warning` | `max-lines` (default `80`) |
| `style/file-length` | `text` | enabled | `warning` | `max-lines` (default `800`) |
| `module/circular-dependency` | `project` | enabled | `error` | — |
| `package/boundary` | `package` | enabled | `warning` | — |
| `style/sexpr-depth` | `syntax` | opt-in | `warning` | `max-depth` (default `8`) |
| `style/import-sort` | `syntax` | opt-in | `warning` | — |
| `style/export-sort` | `syntax` | opt-in | `warning` | — |
| `definition/unused` | `syntax` | opt-in | `warning` | — |
| `reachability/unused-import` | `syntax` | opt-in | `warning` | — |

Syntax-layer rules reuse the shared frontend reader (`(scheme internal frontend)`) and are parsed lazily only when at least one syntax rule is enabled.

## JSON Output Schema

```json
{
  "version": 1,
  "diagnostics": [
    {
      "path": "src/main.scm",
      "line": 1,
      "col": 101,
      "severity": "warning",
      "rule-id": "style/line-length",
      "message": "line length 110 exceeds maximum 100"
    }
  ]
}
```

### Error Handling and Lexical Rules

Filesystem and configuration errors (unreadable targets, invalid `.npl-lint.scm` files) are reported cleanly and exit with status `2`. The `style/definition-length` rule tracks nested `#| ... |#` block comments, strings, and character literals so parentheses or `define` forms inside block comments do not trigger false positives.
