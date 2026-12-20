# R7RS-small Conformance

This document states what NPL claims about R7RS-small and the evidence for
each claim.

## Claim

**NPL is an R7RS-small implementation: every standard library is present and
behaviorally checked.** It does not claim R7RS *large* (R6RS-style
libraries or the numeric tower beyond R7RS-small). Procedural `syntax-case`
is an implemented NPL extension, not part of the R7RS-small claim.

## Evidence

### Export coverage: 556/556

`python3 tools/r7rs_inventory.py` checks every name R7RS-small Appendix A
gives each standard library against the `export` list of `lib/scheme/*.sld`:

| Library | Names | Library | Names |
|---|---:|---|---:|
| `(scheme base)` | 238/238 | `(scheme load)` | 1/1 |
| `(scheme r5rs)` | 221/221 | `(scheme process-context)` | 5/5 |
| `(scheme cxr)` | 24/24 | `(scheme read)` | 1/1 |
| `(scheme char)` | 22/22 | `(scheme repl)` | 1/1 |
| `(scheme inexact)` | 12/12 | `(scheme time)` | 3/3 |
| `(scheme file)` | 10/10 | `(scheme write)` | 4/4 |
| `(scheme complex)` | 6/6 | `(scheme case-lambda)` | 1/1 |
| `(scheme lazy)` | 5/5 | `(scheme eval)` | 2/2 |

Presence is not behavior; the two checks below establish behavior.

### Feature identifiers

`(features)` advertises the standard identifiers the implementation
satisfies: `r7rs`, `npl`, `full-unicode`, `ratios`, `exact-closed`,
`exact-complex`, `ieee-float`, `posix`, and `unix`. `cond-expand` accepts
the same identifiers, and `(library ...)` is true for an installed
`(scheme ...)`, `(srfi ...)`, or user library whose file exists, even before
it is loaded.

### External conformance suite: 1208 passed, 4 failed, 10 aborted

`build/bin/npli tools/run-chibi.scm --native` runs chibi-scheme's independent
`tests/r7rs-tests.scm` on native `nplc` output (and `build/bin/npli tools/run-chibi.scm`
on npli); both give the same result. The four failures, each classified and
accepted:

| Test | Expected | NPL | Classification |
|---|---|---|---|
| `(sqrt -1.0-0.0i)` | `0.0+1.0i` | `0.0-1.0i` | open decision, see below |
| `|+NaN.0abc|` round trip | `"|+NaN.0abc|"` | `"+NaN.0abc"` | implementation-allowed |
| `1.7976931348623157e308` member | `"1.7976931348623157e+308"` | `"...e308"` | implementation-allowed |
| `-1.7976931348623157e308` member | `"-1.7976931348623157e+308"` | `"...e308"` | implementation-allowed |

- The two `e308` entries are the same issue: chibi's list of accepted
  spellings contains only the `+`-exponent form, and R7RS number *output* is
  implementation-dependent in the exponent sign; NPL and Guile both print
  `e308`, and the value reads back correctly.
- `|+NaN.0abc|`: R7RS 7.1.1 makes a `|...|` symbol print unbarred only when it
  cannot be read as anything else; `+NaN.0abc` is not a number, so NPL prints
  it unbarred, as Guile and Racket do. chibi's expectation is its own choice.
- The 10 aborted forms are the R5RS exponent markers `s f d l`, which are not
  R7RS syntax.

### Three-way fixtures: 41 in the gate

Every behavior the project commits to has a fixture under
`tests/fixtures/` run by `build/bin/npli tools/expect-runner.scm` through native,
npli, and Guile 3 with byte-identical stdout, stderr, and status. Fixtures
with `oracle=none` (Guile lacks the behavior: datum labels in `read`,
`record-update`, cyclic printing, `match-define`) are checked against
outputs derived from R7RS and hand-verified, recorded in each fixture's
`behavior.scm`. See [testing](testing.md) for the contract and the list.

Not all fixture directories are in the gate: `core-bindings` runs inside
`(tools toolchain)` (core-consistency check), and `smoke`, `integer-io`,
`port-wrappers` are manual. That is recorded in
[testing](testing.md#expect-fixtures).

## Known deviations

Open, all non-blocking:

1. **Operand evaluation order differs between native and npli.** In
   `(list (vector-ref v 0) (f))` where `f` mutates `v`, native sees the new
   value and npli (like Guile) the old one. R7RS leaves the order
   unspecified; the project's own rule is that the two paths agree, so this
   is a consistency gap, not a conformance gap.
2. **`(sqrt -1.0-0.0i)`.** NPL follows the IEEE signed-zero branch
   (`0.0-1.0i`), as Guile and Racket do; chibi's test expects the other
   branch. Changing it would break agreement with Guile, so this stays open
   until a decision is made. It is not a defect against R7RS, which does not
   specify the branch.
3. **Guile 3.0 oracle gaps.** Guile 3.0 does not make a failed
   `open-input-file` a `file-error?` object, and reports absent irritants as
   `#f`. The native suite `error-objects.scm` covers these instead; fixtures
   do not depend on Guile for them.
4. **Cross-form continuation reentry.** npli evaluates each interaction and
   `load` form separately, so a continuation captured in one form and invoked
   from a later form re-enters the earlier form. nplc compiles the whole
   program and has no such boundary. Escape-only frames behave identically;
   `src/repl/tests/interop.in` guards the supported behavior
   (evaluator decision D3).

Two compiler limits that are *not* R7RS deviations but are worth knowing:

- A call whose head is a literal number, such as `(2 3)` or `(list (2 3))`,
  is rejected with `control conversion: unsupported core form` rather than
  raising at run time. R7RS lets an implementation reject it, but the message
  is a compiler internal.
- The npli `read`/`write` paths and the compiler reader share one datum
  reader; `(tools toolchain)`'s core-consistency check and the `core-bindings`
  fixture guard the shared behavior.

## Deliberately outside the language stage

The following are **not** R7RS-small. Procedural `syntax-case` is an
implemented NPL extension; the full syntax-object mark-history model remains
deferred. The table lists notable non-R7RS-small areas and their current
status:

| Area | Status | Route, if wanted |
|---|---|---|
| Object system, classes, generic methods | absent | no mainstream SRFI; SRFI 20 is dormant; NPL route is records + dispatch (see [extending](extending.md)) |
| Keyword arguments | **implemented** as NPL extensions: SRFI 88 keyword objects, SRFI 89 `define*`/`lambda*`, and Guile-style `#:optional`/`#:key`/`#:allow-other-keys` aliases. `#:foo` is always available; the trailing-colon `foo:` spelling is enabled by `#!colon-keyword` (`#!srfi-88` is an alias). | SRFI 88 / SRFI 89 |
| Default-valued optional parameters | **implemented** by SRFI 89 `define*`/`lambda*`; `case-lambda` remains available | — |
| Curly-infix expressions | **implemented** core `{...}`, dotted curly lists, and the neoteric `f(x)`, `f[x]`, `f{x}`, and `f(. rest)` forms in both readers under `#!curly-infix`. Mixed expressions map to the application-defined `$nfx$` hook, as SRFI 105 specifies. | SRFI 105 |
| Procedure display names | **implemented** for top-level, library, primitive, parameter, and direct local lambda bindings; aliases keep the original name | NPL extension |
| Records: inheritance, `#:guard`, opaque, prefab | absent (all records transparent, generative) | SRFI 99 / SRFI 256 |
| `filter`, `fold`, `partition`, `sort` | **implemented** in `(npl list)` / `(srfi 1)` and `(npl sort)` / `(srfi 132)` / `(srfi 95)` | — |
| `string-split`, `string-join`, `string-trim` | **implemented** in `(npl string)` / `(srfi 13)`, `(npl string cursor)` / `(srfi 130)`, and `(npl string immutable)` / `(srfi 140)` | SRFI 152 (`string-split` is also in SRFI 130) |
| Sets, bags, comparators, maps, bitvectors | **implemented** in `(npl comparator)` / SRFI 128, `(npl data set)` & `(npl data bag)` / SRFI 113, `(npl data map)` / SRFI 146, `(npl data bitvector)` / SRFI 178 | — |
| Arrays | **implemented** in `(npl data array)` / `(srfi 47)`, including `#nA` literals | SRFI 47 |
| Boxes, ranges, streams, generators, Maybe/Either | **implemented** | `(npl data box)` / SRFI 111, `(npl data multiple-value-box)` / SRFI 195, `(npl data unifiable-box)` / SRFI 161, `(npl data range)` / SRFI 196, `(npl data stream)` / SRFI 41, `(npl data generator)` / SRFI 158, `(npl vector)` / SRFI 133, `(npl data maybe)` / `(npl data either)` subsets, `(npl data option)` / `(srfi 189)` complete |
| Hash tables | **implemented** | `(npl hashtable)`, `(srfi 125)` |
| `match`, `match-define` | **implemented** as `(npl match)` and import-free | SRFI 200 pattern language |
| `pretty-print` | absent | R6RS / implementation extension |

Adding any of these follows [extending](extending.md); most need no compiler
change and no seed relay.

### Reader directives

Both readers accept R7RS `#!fold-case` / `#!no-fold-case` (identifiers and
character names fold), plus NPL's `#!curly-infix`, `#!colon-keyword`, and
the `#!srfi-88` alias. Parenthesized `#!(name args...)` forms are
accepted, including `#!(curly-infix neoteric)`. Directives adjust reader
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
`|foo:|`. The former `#!no-srfi-88` spelling is gone; use a fresh
source/port for the default. This keeps existing R7RS identifiers such as
import prefixes (`b:`) working by default while supporting SRFI 88 source
when requested. `write` emits `#:name` for ordinary names and `#:|...|`
for names containing delimiters or whitespace, and for the empty name; both
readers accept the barred spelling. Under `#!fold-case`, plain `#:Name` and
`Name:` fold, while `#:|Name|` preserves case like a barred symbol.

## What "frozen" means

The language stage is closed at this claim: export coverage, the external
suite result, and the three-way fixtures above. New library work (the SRFI
rows) is ordinary library work and does not reopen it. Changing any behavior
listed under *Known deviations* requires updating this document and the
fixture that guards it.

## Reader Strictness Notes

- Unbarred `\` inside unescaped identifiers raises a `read-error?`.
- Malformed numeric tokens (such as `123abc`, `+12abc`, or `.1.2`) raise a `read-error?`, while R7RS peculiar identifiers (`+`, `-`, `...`, `->string`, `+foo`) remain valid symbols.
- SRFI 47 array literal ranks (`#nA(...)`) are validated to `1..32` before reading the body.
- `read-result` catches only `read-error?` conditions and allows non-read runtime/I/O errors to propagate.
- Per-port reader state initialization is atomic under the port's stripe lock.
