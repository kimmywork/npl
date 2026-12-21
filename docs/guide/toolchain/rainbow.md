# Find a missing closing delimiter

`npl rainbow` points to unmatched brackets and parentheses. When the parser reports a problem near the end of a file, Rainbow can identify the opener and show a likely insertion point.

## Preview, then apply

Save a scratch file called `defs.scm` containing:

```scheme
(define (add-one x)
  (+ x 1)
```

```sh
npl rainbow --fix-preview defs.scm
npl rainbow --fix defs.scm
npl rainbow --color never defs.scm
```

The preview proposes closing the definition without changing the file. The second command applies the fix; Rainbow verifies balance before writing. Review the diff, since lexically balanced code can still have the wrong meaning. The final command should exit `0`. Exit `1` means imbalance remains, and `2` indicates a usage or I/O error. Use `--output json` for machine-readable diagnostics.

## Read the annotation output

```text
error[rainbow/missing-close]: missing ')' for (define ...) opened at 1:1 (before (define ...) at 4:1)
  --> defs.scm:2:10
   |
 1 | (define (foo x)
   | ^ unclosed opener here
 2 |   (+ x 1) ; trailing comment
   |          ^ insert ')' here
   |
```

In terminals with ANSI support, brackets in displayed source lines are colorized by nesting depth (and unmatched brackets in bold red), while `--fix` always writes clean, uncolored source code and preserves existing `\r\n` / `\n` line endings.

## Windows & Color Compatibility

- Respects `NO_COLOR` (disables ANSI when set) and `FORCE_COLOR` / `CLICOLOR_FORCE`.
- In `--color auto` on Windows, ANSI coloring is automatically enabled in VT100-capable terminals (Windows Terminal via `WT_SESSION`, VS Code / mintty via `TERM_PROGRAM`, ConEmu via `ConEmuANSI=ON`, `ANSICON`, or `TERM` containing `xterm`/`ansi`/`color`/`cygwin`/`msys`) and safely falls back to plain text on legacy `cmd.exe`.

## Exit Codes

- `0`: all files balanced (or all issues fixed with `--fix`, or `--help`).
- `1`: unbalanced parens remain.
- `2`: usage or I/O error.

### Safety and Lexical Coverage

`npl rainbow --fix` writes patched files atomically via a temporary file and rename, and reports filesystem I/O failures cleanly with exit status `2`. The lexer handles R7RS `#;` datum comments without treating them as `;` line comments, nested `#| ... |#` block comments, `|...|` barred identifiers, and full ASCII whitespace (`\f`, `\v`, `\r`, `\t`, space, newline).
