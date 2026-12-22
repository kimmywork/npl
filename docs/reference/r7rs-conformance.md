# R7RS-small compatibility report

NPL targets R7RS-small in both `nplc` and `npli`. The statement below separates standard library export coverage, observed execution results, and implementation extensions. It is not a claim of R7RS-large or R6RS conformance.

## Export inventory

From the repository root, `python3 tools/r7rs_inventory.py` checks the exports declared by the 16 standard libraries against Appendix A of the [R7RS-small report](https://standards.scheme.org/r7rs-html5/index.html). The inventory finds **556 of 556** entries, counting names separately for each library in which Appendix A lists them.

| Library | Present | Library | Present |
| --- | ---: | --- | ---: |
| `(scheme base)` | 238/238 | `(scheme load)` | 1/1 |
| `(scheme r5rs)` | 221/221 | `(scheme process-context)` | 5/5 |
| `(scheme cxr)` | 24/24 | `(scheme read)` | 1/1 |
| `(scheme char)` | 22/22 | `(scheme repl)` | 1/1 |
| `(scheme inexact)` | 12/12 | `(scheme time)` | 3/3 |
| `(scheme file)` | 10/10 | `(scheme write)` | 4/4 |
| `(scheme complex)` | 6/6 | `(scheme case-lambda)` | 1/1 |
| `(scheme lazy)` | 5/5 | `(scheme eval)` | 2/2 |

These totals check binding presence, not correctness of every valid input. The [fixture and acceptance suites](testing.md) exercise reader behavior, macro expansion, numeric behavior, control flow, ports, and other runtime contracts.

## Independent suite

A check of the NPL source at `b37900d` against [Chibi's R7RS suite at `5bdf41e`](https://github.com/ashinn/chibi-scheme/blob/5bdf41e26af544b7dbc19f139646996200130bb2/tests/r7rs-tests.scm) produced **1,286 passes, 5 failed assertions, and 10 top-level errors on each backend**. The report counts top-level evaluation errors separately from assertions. Use a pinned Chibi revision; the upstream suite and its totals can change.

```sh
curl -fsSL https://raw.githubusercontent.com/ashinn/chibi-scheme/5bdf41e26af544b7dbc19f139646996200130bb2/tests/r7rs-tests.scm -o /tmp/npl-r7rs-tests.scm
build/bin/npli tools/run-chibi.scm --native /tmp/npl-r7rs-tests.scm
```

| Observation | Interpretation |
| --- | --- |
| `(sqrt -1.0-0.0i)` returns `0.0-1.0i`; Chibi expects `0.0+1.0i`. | Signed-zero branch choice; the report does not prescribe that branch for this case. |
| Writing the symbol `|+NaN.0abc|` omits the bars. | The printed name is not a number and reads back as a symbol. Chibi checks the spelling. |
| The positive and negative maximum-finite examples print `e308` without the explicit `+`. | Chibi accepts only the positive-exponent spelling with `+` (or infinity); NPL's finite values can round-trip without it. |
| `(string->number "#x4000000000000001/3e1")` returns `4611686018427387905/993`; Chibi expects `#f`. | NPL parses `3e1` as hexadecimal digits in the rational denominator (`#x3e1 = 993`), not a decimal exponent. |
| Ten forms use `s`, `f`, `d`, or `l` exponent markers. | NPL rejects these older spellings; R7RS uses `e` (or `E`) for a decimal exponent. |

## Known behavior boundaries

- **Operand evaluation order**: R7RS leaves operand order unspecified. A side-effecting operand can be observed at different times in native and evaluated execution. Code should sequence effects explicitly rather than depending on one order.
- **Interaction boundaries**: The evaluator processes REPL or loaded forms separately. A continuation captured in one interaction can re-enter that form; a compiled program has no equivalent interaction boundary. The project keeps [shared behavior fixtures](testing.md#expect-fixtures) for comparable cases.
- **Guile oracle limits**: Guile 3's missing-file error and absent-irritants behavior are not a substitute for NPL's native error-object tests.
- **Diagnostics**: A statically obvious non-procedure call may be rejected during compilation rather than by a runtime exception. Compiler message text is not part of R7RS.

## Feature detection and extensions

Use `(features)` or `cond-expand` to test advertised features. `(library (srfi 125))` checks library availability, which is not the same test as an identifier such as `srfi-149` for core syntax support.

Procedural `syntax-case`, `match`, optional and keyword arguments, and curly infix are NPL extensions, not evidence for the R7RS-small claim. In particular:

- `#:name` is a keyword by default. `#!colon-keyword` (alias `#!srfi-88`) turns a trailing-colon token into a keyword, so use `|name:|` when you need a symbol under that directive.
- `define*` and `lambda*` skip keyword arguments when assigning positional arguments (Guile-compatible behavior, not strict SRFI 89 ordering).
- Curly infix does not infer operator precedence. Mixed operators delegate to `$nfx$`. Neoteric adjacency works inside braces by default; `#!curly-infix` also enables it outside braces.

See [Implemented SRFIs](srfis.md) for additional libraries and their scope. If a change affects a recorded compatibility boundary, update this report and the associated regression when landing the change.

## Reader extensions and portability

Both readers accept R7RS `#!fold-case` / `#!no-fold-case` (identifiers and
character names fold), plus NPL's `#!curly-infix`, `#!colon-keyword`, and
the `#!srfi-88` alias. Parenthesized `#!(name args...)` forms are
accepted, including `#!(curly-infix neoteric)`. Both readers also accept
`#!no-colon-keyword`, `#!no-curly-infix`, and `#!(curly-infix no-neoteric)`.
See the [reader reference](reader.md) for all built-ins and runtime extension APIs. Directives adjust reader
options; they do not select a language. Unknown directives are errors. Directives may be
consecutive and apply from their position onward; compiler adjacencies are
captured per token, so a mid-file directive does not rewrite earlier data.

### SRFI 89 note

Positional parameters consume only non-keyword arguments, so named
arguments may appear before later positional parameters. This is a
Guile-compatible extension; strict SRFI 89 positionals consume the next
argument unconditionally.

### SRFI 105 note

Both readers implement curly-infix, neoteric, and dotted forms. A mixed
expression such as `{a + b * c}` becomes `($nfx$ a + b * c)`, and a dotted
curly list remains improper: `{a + b . c}` becomes
`($nfx$ a + b . c)`. `f(. rest)` becomes `(f . rest)`.
`(npl infix)` defines `$nfx$` as a clear error and `$bracket-apply$` for
vectors, strings, bytevectors, and lists; applications may supply their own
`$nfx$` handler. Precedence is intentionally not built into the reader.

### SRFI 88 lexical note

`#:foo` keyword syntax is always available. The trailing-colon spelling is
opt-in: after `#!colon-keyword` (with `#!srfi-88` retained as an alias), a
token ending in `:` (except `:`) is a keyword object, not a symbol, and
R7RS code that uses such an identifier as a symbol must spell it with bars,
`|foo:|`. Use `#!no-colon-keyword` to restore the default. This keeps existing R7RS identifiers such as
import prefixes (`b:`) working by default while supporting SRFI 88 source
when requested. `write` emits `#:name` for ordinary names and `#:|...|`
for names containing delimiters or whitespace, and for the empty name; both
readers accept the barred spelling. Under `#!fold-case`, plain `#:Name` and
`Name:` fold, while `#:|Name|` preserves case like a barred symbol.

## Strict reader rules

- Unbarred `\` inside unescaped identifiers raises a `read-error?`.
- Malformed numeric tokens (such as `123abc`, `+12abc`, or `.1.2`) raise a `read-error?`, while R7RS peculiar identifiers (`+`, `-`, `...`, `->string`, `+foo`) remain valid symbols.
- SRFI 47 array literal ranks (`#nA(...)`) are validated to `1..32` before reading the body.
- `read-result` catches only `read-error?` conditions and allows non-read runtime/I/O errors to propagate.
- Per-port reader state initialization is atomic under the port's stripe lock.
