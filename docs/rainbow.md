# `npl rainbow`

Indentation- and structure-aware parenthesis imbalance pinpointer and verified auto-fixer for NPL / R7RS Scheme files, with Rust-style diagnostics and ANSI rainbow depth coloring.

## Usage

```sh
npl rainbow [options] [PATH]
```

Options:

- `--fix`: automatically insert missing closing brackets, fix mismatched bracket types, or remove extra closing brackets in place (plain source text is written; files are only modified if the patched source passes exact lexical and structural balance verification).
- `--fix-preview`: show exact pinpoint locations and proposed fixes without modifying files.
- `--output FORMAT`: `text` (default, Rust-style multi-line snippet with rainbow bracket coloring) or `json`.
- `--color MODE`: `auto` (default), `always`, or `never`.
- `--exclude DIR`: directory name to skip during recursive discovery (repeatable).
- `-h`, `--help`: print usage and exit with status `0`.

## Example Output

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
