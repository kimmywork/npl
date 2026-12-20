# `npl lint`

Built-in linter for NPL packages and Scheme source files (`.scm`, `.sld`).

## Usage

```sh
npl lint [options] [PATH]
```

Options:

- `--config FILE`: read configuration from `FILE` (pure Scheme data, never `eval`'d).
- `--no-config`: ignore `<root>/.npl-lint.scm` and run with built-in defaults.
- `--output FORMAT`: `text` (default) or `json`.
- `--exclude DIR`: directory name to skip during recursive discovery (repeatable).
- `-h`, `--help`: print usage and exit with status `0`.

If `PATH` is omitted, `npl lint` searches upward for `package.meta` and falls back to the current working directory.

## Exit Codes

- `0`: no diagnostics (or `--help`).
- `1`: one or more diagnostics reported (including `linter/internal-error` and `linter/suppression`).
- `2`: usage error, configuration error, or unreadable target/config path.

## Configuration (`.npl-lint.scm`)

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
