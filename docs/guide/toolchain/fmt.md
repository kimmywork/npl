# Format source with npl fmt

Run `npl fmt` to format NPL source files deterministically and idempotently (`fmt(fmt(x)) == fmt(x)`). Formatting operates on a lossless concrete syntax tree (CST), preserving all comments and NPL reader syntax without evaluating project code.

```sh
npl fmt src
npl fmt --check .
npl fmt --diff src/main.scm
npl fmt --stdin < src/main.scm
npl fmt --width 100 src
```

The first command formats `.scm`, `.sld`, and `.npl` files under `src` in place. `--check` verifies formatting for CI without modifying files. `--diff` prints a unified diff. `--stdin` reads from standard input and writes formatted source to standard output for editor integrations.

Exit codes:

- `0`: all files formatted or already clean under `--check`
- `1`: formatting differences found under `--check`
- `2`: parse, configuration, or I/O error (all original files remain byte-for-byte untouched)

## Canonical Style

- **Whitespace & line endings**: UTF-8, `LF` (`\n`), spaces only (no tabs), no trailing whitespace on code or comment lines, and a single trailing newline at EOF. Multiline string literals and barred identifiers preserve their interior characters verbatim.
- **Brackets**: no whitespace immediately inside `(...)` or `[...]`; closing delimiters attach to the preceding expression rather than standing on their own line (unless preceded by a line comment).
- **Blank lines**: top-level forms are separated by 1 blank line; 2+ blank lines inside bodies collapse to 1.
- **Line width**: soft target of `80` columns (override via `--width <N>` or `.nplfmt.scm`); multiline string literals and block comments are preserved verbatim.
- **Comments**: `;`, `;;`, `;;;`, `;;;;`, `#| ... |#`, and `#;` datum comments are preserved; inline trailing comments keep at least 2 spaces after preceding code.
- **Special forms**: built-in R5RS/R7RS indentation rules cover `define`, `define-syntax`, `define-values`, `define-record-type`, `define-library`, `lambda`, `let`/`let*`/`letrec`/`letrec*` (including named `let`), `if`, `when`, `unless`, `cond`, `case`, `do`, `guard`, and `syntax-rules`. By default `if` uses modern `2/2` indentation and can be switched to Scheme standard `4/4`.

## Configure with `.nplfmt.scm`

Place `.nplfmt.scm` at the project root (or pass `--config FILE`; pass `--no-config` to ignore it). When invoked from a subdirectory, `npl fmt` walks up parent directories until it finds `.nplfmt.scm` or reaches the project root (`npl.toml` / `.git`). Like `.npl-lint.scm`, it is read as pure data and never evaluated. Unknown keys or invalid types fail fast with exit code `2`.

```scheme
(line-width 80)
(if-style modern)            ; 'modern ("2/2", default) or 'standard ("4/4")
(define-indent-spec with-tx 1)
(define-indent-spec define-handler defun)
(define-indent-spec match (body 1))
```

## Editor and LSP Integration

[`npl lsp`](./lsp.md) exposes `npl fmt` directly through `textDocument/formatting`, keeping full-document editor formatting byte-for-byte identical to `npl fmt --stdin`. For `textDocument/onTypeFormatting`, it reuses the shared indentation engine to adjust the current line's leading indentation (without altering lines inside multiline strings or barred identifiers).
