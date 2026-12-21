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
- Curly infix does not infer operator precedence. Mixed operators delegate to `$nfx$`, and neoteric adjacency forms are enabled with `#!curly-infix`.

See [Implemented SRFIs](srfis.md) for additional libraries and their scope. If a change affects a recorded compatibility boundary, update this report and the associated regression when landing the change.
