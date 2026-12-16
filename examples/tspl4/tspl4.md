# TSPL4 and NPL: capability gaps and R7RS porting

[The Scheme Programming Language, Fourth Edition (TSPL4)](https://www.scheme.com/tspl4/)
targets R6RS Scheme and Chez Scheme idioms. NPL is an R7RS-small
implementation with extensions. This document inventories what TSPL4 uses,
what NPL already provides (directly or under an R7RS/NPL name), what is
missing, and how the TSPL4 Chapter 12 example programs were ported to NPL
R7RS (`examples/tspl4/`).

## Summary

- **Most of TSPL4's core language and programming examples are portable.**
  Definitions, lambdas, `let` forms, `case-lambda`, conditionals, `do`,
  multiple values, proper tail calls, `call/cc`, `dynamic-wind`, `guard`,
  promises, `define-library`, top-level programs, the full R7RS numeric tower
  (including bignums, rationals, and complex numbers), basic Unicode strings
  and characters, basic records, hash tables, sorting, and most of
  `(rnrs syntax-case)` are available.
- **TSPL4 cannot be used verbatim as NPL R7RS.** The main gaps are R6RS-only
  libraries and APIs: the extensible condition system, the R6RS record system
  (protocols, inheritance, nongenerative/sealed/opaque, procedural and
  inspection interfaces), enumerations, R6RS port/transcoder/custom-port
  facilities, bytevector accessors beyond `u8`, bitwise/fixnum/flonum
  libraries, Unicode titlecase/category/normalization, and a few reader and
  macro features (`#'`/`#,` reader abbreviations, `identifier-syntax`,
  `make-variable-transformer`, R6RS quasiquote extensions).
- **All 11 TSPL4 Chapter 12 examples were ported to NPL R7RS** under
  `examples/tspl4/`, with 45 tests passing on both `npli` and native `nplc`.
  The ports are R7RS rewrites, not a drop-in R6RS compatibility layer: the
  R6RS-only spellings are mapped to R7RS/NPL libraries and a few constructs
  (notably R6RS `define-record-type` clauses and `assertion-violation`) are
  rewritten.

## Capability matrix

Status: **yes** = available under the same or an R7RS/NPL name; **mapped** =
available under a different name or with a small wrapper; **gap** = missing
capability/API.

| TSPL4 area | Status | NPL side / missing pieces |
|---|---|---|
| Ch. 1-5 core syntax, bindings, `case-lambda`, control, multiple values, `call/cc`, `dynamic-wind`, promises, `eval` | yes | `(scheme base)`, `(scheme case-lambda)`, `(scheme lazy)`, `(scheme eval)`. `environment` accepts R7RS import sets such as `'(scheme base)`. |
| Syntax-rules and hygienic macros | yes | Full R7RS `syntax-rules` (ellipsis depth, custom ellipsis, literals). |
| R6RS `syntax-case` | mostly | NPL extension in expansion-time evaluator: `syntax-case`, `syntax`, `quasisyntax`/`unsyntax`/`unsyntax-splicing`, `with-syntax`, `identifier?`, `free-identifier=?`, `bound-identifier=?`, `syntax->datum`, `datum->syntax`, `generate-temporaries`, `syntax-e`, `syntax->list`, `syntax-violation`. **Gap:** `make-variable-transformer`, `identifier-syntax`; `#'`/`#,`/`#,@` reader abbreviations (use `(syntax ...)`, `(quasisyntax ...)`); full syntax-object mark-history model remains deferred. Not an importable `(rnrs syntax-case)` library. |
| Quotation and quasiquotation | mostly | R7RS `quote`/`quasiquote` covered. **Gap:** R6RS quasiquote extensions (`(unquote)` with zero subforms in splicing context, multi-subform `(unquote e1 e2)`, nested `,@,@`) are rejected (`malformed unquote`/`unquote outside quasiquote`). |
| Pairs, lists, association lists | mostly | `(scheme base)` plus `(npl list)`/`(srfi 1)`. **`(rnrs lists)` names absent:** `exists`→`any`, `for-all`→`every`, `fold-left`→`fold`, `fold-right`→`fold-right`, `memp`→`find-tail`, `remp`→`filter` with negation, `assp`→`find`/`find-tail` over the alist. NPL `(npl list)` `remove` takes a predicate; R6RS `remq`/`remv`/`remove` (object equality) map to `delete` with `eq?`/`eqv?`/`equal?`. `partition`, `filter`, `find`, `cons*` are available. |
| Sorting | yes | `(npl sort)`/`(srfi 132)` provides `list-sort`, `vector-sort` (and more). |
| Numbers: full tower, exactness, rationals, complex, transcendental functions | mostly yes | `(scheme base)`, `(scheme inexact)`, `(scheme complex)`. **Gap:** R6RS `div`, `mod`, `div-and-mod`, `div0`, `mod0`, `div0-and-mod0`; `real-valued?`, `rational-valued?`, `integer-valued?`. R7RS equivalents cover floor/truncate division (`floor/`, `floor-quotient`, `floor-remainder`, `truncate/`, `quotient`, `remainder`, `modulo`), but the R6RS balanced-remainder `div0`/`mod0` pair is not exposed. |
| Fixnums | gap | No public R6RS `(rnrs arithmetic fixnums)` library (26 names: `fixnum?`, `greatest-fixnum`, `fixnum-width`, `fx+`, `fx-`, `fx*`, `fxdiv`, `fxdiv0`, `fx*/carry`, `fx=?`, `fx>=?`, `fxnegative?`, `fxodd?`, `fxmax`, `fxnot`, `fxif`, `fxxor`, `fxbit-count`, `fxlength`, `fxfirst-bit-set`, `fxbit-set?`, `fxcopy-bit`, `fxbit-field`, `fxcopy-bit-field`, `fxarithmetic-shift`, `fxrotate-bit-field`, `fxreverse-bit-field`, etc.). The compiler uses fixnum representations internally, but they are not an R6RS surface. |
| Flonums | gap | No public R6RS `(rnrs arithmetic flonums)` library (~24 names: `flonum?`, `fl+`, `fl-`, `fl*`, `fl/`, `fl=`, `fl>=?`, `flnegative?`, `flnan?`, `flinteger?`, `flodd?`, `flmax`, `flabs`, `flsqrt`, `flexp`, `fllog`, `flsin`, `fltan`, `flatan`, `flceiling`, `fldiv`, `fldiv0`, `flnumerator`, `fldenominator`, `real->flonum`, `flexpt`, `&no-infinities`, `&no-nans`). Generic inexact math works via `(scheme inexact)`. |
| Bitwise integer operations | gap | No `(rnrs arithmetic bitwise)` / bitwise procedures (`bitwise-not`, `bitwise-and`, `bitwise-ior`, `bitwise-xor`, `bitwise-if`, `bitwise-bit-count`, `bitwise-length`, `bitwise-first-bit-set`, `bitwise-bit-set?`, `bitwise-copy-bit`, `bitwise-bit-field`, `bitwise-copy-bit-field`, `bitwise-arithmetic-shift`, `bitwise-arithmetic-shift-left`, `bitwise-rotate-bit-field`, `bitwise-reverse-bit-field`). Not R7RS-small; no public replacement is installed. (`(npl data bitvector)` is a bitvector data structure, not integer bitwise operations.) |
| Characters and strings | mostly | `(scheme base)` + `(scheme char)` (case-insensitive comparisons, simple/full case mappings, Final_Sigma, `digit-value`, Unicode properties used by R7RS). **Gap:** `char-titlecase`, `char-title-case?`, `char-general-category`, `string-normalize-nfc`, `string-normalize-nfd`, `string-normalize-nfkc`, `string-normalize-nfkd`. `char-foldcase`/`string-foldcase`/`string-upcase`/`string-downcase` are present. |
| Vectors, arrays | yes | `(scheme base)`, `(npl vector)`/`(srfi 133)`, `(npl data array)`/`(srfi 47)`. |
| Bytevectors | partial | Basic R7RS: `bytevector`, `make-bytevector`, `bytevector-length`, `bytevector-u8-ref/set!`, `bytevector-copy/copy!/append`, `bytevector?`, `string->utf8`, `utf8->string`; UTF-16 conversion is in `(npl string immutable)`/`(srfi 140)`. **Gap:** `bytevector=?`, `bytevector-fill!`, signed `s8`, `u16`/`s16`/`u32`/`s32`/`u64`/`s64`, `uint`/`sint` generic access, native-endian variants, `bytevector->u8-list`/`u8-list->bytevector`, `bytevector->sint-list`/`sint-list->bytevector`, `bytevector-ieee-single-*`/`double-*`, `endianness`, `native-endianness`, `string->utf32`/`utf32->string`. (`npl_little_endian_p` exists internally.) |
| Symbols, booleans, equivalence | yes | R7RS base, including cyclic `equal?`. |
| Hashtables | mapped | Full capability in `(npl hashtable)`/`(srfi 125)`, with `hash-table-*` names. **`(rnrs hashtables)` names absent.** Mapping: `make-eq-hashtable`→`(make-hash-table eq?)`, `make-eqv-hashtable`→`(make-hash-table eqv?)`, `make-hashtable`→`make-hash-table`, `hashtable?`→`hash-table?`, `hashtable-ref`→`hash-table-ref/default`, `hashtable-update!`→`hash-table-update!/default`, etc. Note `hash-table-keys` and `hash-table-entries` return lists, whereas R6RS returns vectors. `equal-hash` maps to `(npl hash)` `hash`. |
| Enumerations | gap | No `(rnrs enums)` and no equivalent public facility: `define-enumeration`, `make-enumeration`, `enum-set` operations (`constructor`, `universe`, `->list`, `subset?`, `=?`, `member?`, `union`, `difference`, `complement`, `projection`, `indexer`). |
| Records (Ch. 9) | partial/gap | R7RS `define-record-type` is implemented (generative, transparent, explicit constructor fields, predicate, accessors, mutators); `(npl record)` adds `record-update`. **Gap:** R6RS clause syntax and features: `(fields ...)`, `(parent ...)`, `(protocol ...)`, `(nongenerative [uid])`, `(sealed ...)`, `(opaque ...)`, `(parent-rtd ...)`; inheritance; procedural interface (`make-record-type-descriptor`, `record-type-descriptor?`, `make-record-constructor-descriptor`, `record-constructor`, `record-predicate`, `record-accessor`, `record-mutator`, `record-type-descriptor`, `record-constructor-descriptor`); inspection (`record?`, `record-rtd`, `record-type-name`, `record-type-parent`, `record-type-uid`, `record-type-generative?`, `record-type-sealed?`, `record-type-opaque?`, `record-type-field-names`, `record-field-mutable?`). R6RS `(define-record-type point (fields x y))` is rejected; rewrite to `(define-record-type <point> (make-point x y) point? (x point-x) (y point-y))`. |
| Exceptions and conditions (Ch. 11) | partial/gap | R7RS `guard`, `with-exception-handler`, `raise`, `raise-continuable`, `error`, `error-object?`, `error-object-message`, `error-object-irritants`, `file-error?`, `read-error?` are present. `(npl control conditions)` / `(srfi 226 condition)` adds a partial SRFI 226 condition layer: `condition`, `condition?`, `simple-conditions`, and `&message`/`&irritants`/`&who`/`&serious`/`&violation`/`&assertion`/`&implementation-restriction`/`&non-continuable` with their constructors/predicates. **Gap:** `define-condition-type`, `condition-predicate`, `condition-accessor`; R6RS `&error`/`error?`, `&warning`/`warning?`, `&syntax`/`&lexical`/`&undefined`, the `&i/o` condition hierarchy (`&i/o`, `&i/o-read`, `&i/o-write`, `&i/o-invalid-position`, `&i/o-filename`, `&i/o-file-protection`, `&i/o-file-is-read-only`, `&i/o-file-already-exists`, `&i/o-file-does-not-exist`, `&i/o-port`, `&i/o-decoding`, `&i/o-encoding`, and their predicates/accessors), `&no-infinities`/`&no-nans`; `assertion-violation`; `assert`; `syntax-violation` as a runtime library procedure. NPL `error` raises an `npl-error-object` record; use `error` in place of `assertion-violation`. |
| Input and output (Ch. 7) | partial | R7RS ports: textual/binary file and string/bytevector ports, `read-char`/`peek-char`/`read-line`/`read-string`/`read-u8`/`peek-u8`/`read-bytevector`/`read-bytevector!`, `write-char`/`write-string`/`write-u8`/`write-bytevector`, `display`/`write`/`write-simple`/`write-shared`/`read`, `close-port`, `call-with-port`, `with-input-from-file`/`with-output-to-file`, `open-binary-input-file`/`open-binary-output-file`. **Gap (R6RS `(rnrs io ports)`):** transcoders (`make-transcoder`, `transcoder-codec`, `transcoder-eol-style`, `transcoder-error-handling-mode`, `native-transcoder`, `latin-1-codec`, `utf-16-codec`, `eol-style`, `native-eol-style`, `error-handling-mode`, `transcoded-port`, `port-transcoder`, `bytevector->string`, `string->bytevector`); `file-options`, `buffer-mode`, `buffer-mode?`, `output-port-buffer-mode`; `open-file-input-port`/`open-file-output-port`/`open-file-input/output-port` (no bidirectional port); `standard-input-port`/`standard-error-port` (current ports exist); `call-with-bytevector-output-port`/`call-with-string-output-port`; custom ports (`make-custom-binary-input-port`, `make-custom-textual-input-port`, and input/output variants); port positions (`port-position`, `set-port-position!`, `port-has-port-position?`, `port-has-set-port-position!?`); `port-eof?`; `get-bytevector-some`/`get-bytevector-all`; `get-string-n!`/`get-string-all`; R6RS names `get-u8`/`lookahead-u8`/`get-bytevector-n`/`get-bytevector-n!`/`get-char`/`lookahead-char`/`get-string-n`/`get-line`/`get-datum`/`put-u8`/`put-bytevector`/`put-char`/`put-string`/`put-datum` map to the R7RS names above (note R7RS string/char output takes the port last, while R6RS `put-string`/`put-char`/`put-datum` take it first). `(npl format)` implements SRFI 48 `format`. |
| Files and programs (Ch. 10) | mostly | `(scheme file)` has `file-exists?`, `delete-file`, open/call/with file procedures. `(scheme process-context)` has `command-line`, `exit`, `emergency-exit`, environment variables. `(rnrs files)` and `(rnrs programs)` names are not provided under those library names. R6RS `(library ...)` syntax with versions/phases/export levels is not supported; use R7RS `define-library` (`export`, `import`, `begin`, `include`, `include-library-declarations`, `cond-expand`) and top-level programs. There is no `(rnrs)` umbrella library; import the R7RS/NPL libraries explicitly. |
| R5RS compatibility | mapped | `(scheme r5rs)` provides the R5RS names, including `null-environment` and `scheme-report-environment` (version 5). R6RS `(rnrs r5rs)` names map there. |
| `pretty-print` | gap | Not provided (R6RS/SRFI extension); `(npl format)` provides `format`. |
| Formatting output in Ch. 12 | yes | Custom `printf`/`fprintf` example ported in `examples/tspl4/tspl/formatted-output.sld`; `(npl format)` also available. |

## Library mapping (R6RS → R7RS/NPL)

| TSPL4 uses | NPL import |
|---|---|
| `(rnrs)` umbrella | explicit `(scheme base)`, `(scheme write)`, `(scheme read)`, `(scheme file)`, `(scheme char)`, `(scheme cxr)`, `(scheme case-lambda)`, `(scheme complex)`, `(scheme inexact)`, `(scheme eval)`, `(scheme load)`, `(scheme process-context)`, `(scheme lazy)`, `(scheme r5rs)`, plus `(npl list)`, `(npl hash)`, `(npl hashtable)`, `(npl sort)`, `(npl format)` as needed |
| `(rnrs base)` | `(scheme base)` and the R7RS library that owns the procedure (`(scheme char)`, `(scheme complex)`, `(scheme inexact)`, `(scheme cxr)`, `(scheme case-lambda)`, `(scheme lazy)`, `(scheme eval)`) |
| `(rnrs control)` | `(scheme base)` (`when`, `unless`, `do`, `case-lambda` is in `(scheme case-lambda)`) |
| `(rnrs lists)` | `(npl list)` / `(srfi 1)` (see list mapping above) |
| `(rnrs sorting)` | `(npl sort)` / `(srfi 132)` |
| `(rnrs hashtables)` | `(npl hashtable)` / `(srfi 125)` and `(npl hash)` |
| `(rnrs enums)` | no equivalent |
| `(rnrs records syntactic/procedural/inspection)` | R7RS `define-record-type` from `(scheme base)`; `record-update` from `(npl record)`; no equivalent for R6RS clauses/procedural/inspection |
| `(rnrs exceptions)` | `(scheme base)` (`guard`, `raise`, `with-exception-handler`) + `(npl control conditions)` / `(srfi 226)` subset |
| `(rnrs conditions)` | partial `(npl control conditions)` / `(srfi 226 condition)`; no `define-condition-type` |
| `(rnrs syntax-case)` | built-in NPL extension in transformer expressions; no import needed, but no `identifier-syntax`/`make-variable-transformer` |
| `(rnrs io ports)` / `(rnrs io simple)` / `(rnrs files)` | `(scheme base)`, `(scheme read)`, `(scheme write)`, `(scheme file)`; no transcoders/custom ports/positions/buffer modes/file options |
| `(rnrs bytevectors)` | `(scheme base)` for u8/UTF-8; `(npl string immutable)` / `(srfi 140)` for UTF-16; no other numeric/IEEE/UTF-32 bytevector operations |
| `(rnrs unicode)` | `(scheme char)` for case/comparisons; no titlecase/category/normalization |
| `(rnrs arithmetic fixnums/flonums/bitwise)` | no equivalent; generic arithmetic in `(scheme base)`/`(scheme inexact)`/`(scheme complex)` |
| `(rnrs mutable-pairs)` / `(rnrs mutable-strings)` | included in `(scheme base)` (`set-car!`, `set-cdr!`, `string-set!`, `string-fill!`) |
| `(rnrs eval)` / `(rnrs programs)` / `(rnrs r5rs)` | `(scheme eval)`, `(scheme process-context)`, `(scheme r5rs)` |
| `(rnrs files)` | `(scheme file)` |

## Rewriting rules used in the Chapter 12 port

1. **Libraries.** Replace `(library (name) (export ...) (import ...) body)`
   with `(define-library (name) (export ...) (import ...) (begin body))`.
   Replace `(import (rnrs))` with the exact R7RS libraries the body uses.
   `#vu8(...)` literals are written `#u8(...)` for R7RS.
2. **Errors.** Replace R6RS `assertion-violation` (and its `who` argument)
   with R7RS `error`; messages are adjusted accordingly. The port keeps
   error behavior observable through `guard` rather than relying on R6RS
   condition types.
3. **Records.** Rewrite R6RS
   `(define-record-type tnode (fields ...) (protocol ...))` into an R7RS
   `define-record-type` with explicit constructor fields. Where the book's
   constructor has a restricted interface, keep that interface with a plain
   wrapper procedure (as in `word-frequency.scm`: `make-tnode` takes only the
   word and calls the full constructor with initial values). R7RS has no
   protocol clause, so rewrite `(protocol (lambda (new) ...))` by calling the
   full field constructor from the wrapper.
4. **I/O.** Map R6RS `open-file-input-port`/`open-file-output-port` with
   transcoder/buffer-mode arguments to R7RS `open-input-file`/
   `open-output-file`; `get-char`/`lookahead-char`/`get-datum` to
   `read-char`/`peek-char`/`read`; `put-char`/`put-string`/`put-datum` to
   `write-char`/`write-string`/`write` (port last).
5. **Character names.** R7RS names `#\escape`/`#\nul` replace `#\esc`/`#\nul`;
   `#\page` and `#\vtab` have no R7RS names and are written `#\xc`/`#\xb`
   (the printer port still emits the book's `page`/`vtab` spellings).
6. **Division.** R6RS `div` is floor division; use `floor-quotient`
   (`floor/` when both quotient and remainder are needed).
7. **Macros.** `syntax-case` examples can use `(syntax ...)`/
   `(quasisyntax ...)` instead of `#'`/`#,`. Keep macro helper definitions
   before the public macro that expands into them (see the NPL note below).
   The `sets.sld` port keeps the book's procedural auxiliary-keyword
   transformers `(lambda (x) (syntax-violation ...))`, which NPL accepts.
8. **Hash tables.** Use `hash-table-*` from `(npl hashtable)` /
   `(srfi 125)` instead of `hashtable-*`; use `(make-hash-table eq?)`,
   `(make-hash-table eqv?)`, `hash-table-ref/default`, etc.
9. **Programs.** A top-level program is `(import ...) body ...`; no
   `(program ...)` wrapper. Remove `#!` shebangs when the file should compile
   with `nplc` as well as run under `npli` (NPL's `npli` accepts a shebang
   line, `nplc` does not).

## NPL compatibility observations from the port

These are implementation behaviors met while rewriting TSPL4 code; they are
not TSPL4 requirements:

- **No forward reference between two hygienic macros.** The book defines
  `set-of` before the helper `set-of-help`; in NPL that produced
  `unbound identifier: x` when `set-of` was used, even though the helper was
  defined before use. Defining `set-of-help` first fixes it. The port keeps
  the helper first and documents why in `tspl/sets.sld`.
- **Pure-imaginary literals need a sign.** NPL rejects `2.0i` and `1.0i`
  (`invalid exact number`) but accepts `+2.0i`, `-2.0i`, `+1.0i`, `-1.0i`,
  and forms such as `1+2i`. Polar `@` literals (e.g. `1@2`) are also
  rejected.
- **Some R6RS character names are not in the reader.** `#\esc`, `#\page`,
  and `#\vtab` are rejected; `#\escape`, `#\nul`, `#\alarm`,
  `#\backspace`, `#\delete`, `#\newline`, `#\return`, `#\space`, `#\tab`,
  and hex literals such as `#\x1b` work. `write` prints character 27 as
  `#\escape`.
- **`#'` reader syntax is not recognized** (`unknown # syntax`); use
  `(syntax ...)`. `(quasisyntax ... (unsyntax ...))` works in transformer
  expressions.
- **R6RS quasiquote extensions are rejected** as noted in the matrix.
- **`npli` vs `nplc` shebang behavior** differs: `npli` skips a leading
  `#!` line; `nplc` reports a bad character byte. Omit shebangs for files
  compiled by `nplc`.
- **`(scheme base)` deliberately does not export `write`/`display`/`read`**;
  import `(scheme write)` / `(scheme read)` (and `(scheme cxr)` for
  `caddr`/`cadddr`, `(scheme complex)` for `magnitude`, `(scheme inexact)`
  for `exp`/`acos`, `(scheme case-lambda)` for `case-lambda`). This split is
  R7RS, but it differs from TSPL4's single `(rnrs)` import and catches
  copy-pasted code.

## Chapter 12 port (`examples/tspl4/`)

All eleven extended examples have R7RS NPL ports:

| TSPL4 section | Port |
|---|---|
| 12.1 Matrix and vector multiplication | `tspl/matrix.sld` |
| 12.2 Sorting | `tspl/sort.sld` |
| 12.3 Set constructor | `tspl/sets.sld` |
| 12.4 Word frequency counting | `word-frequency.scm` |
| 12.5 Scheme printer | `tspl/printer.sld` |
| 12.6 Formatted output | `tspl/formatted-output.sld` |
| 12.7 Meta-circular interpreter | `tspl/interpreter.sld` |
| 12.8 Defining abstract objects | `tspl/oop.sld` |
| 12.9 Fast Fourier transform | `tspl/fft.sld` |
| 12.10 Unification | `tspl/unification.sld` |
| 12.11 Multitasking with engines | `tspl/timer.sld`, `tspl/engines.sld` |

Run the suite from `examples/tspl4/` (non-standard libraries resolve
relative to the working directory):

```sh
cd examples/tspl4
../../build/bin/npli tests.scm
../../build/bin/nplc tests.scm -o /tmp/tspl4-tests && /tmp/tspl4-tests
../../build/bin/npli word-frequency.scm input.txt output.txt
```

The 45 tests cover the book's printed examples for all sections, plus engine
preemption/round-robin and printer/format edge cases. `word-frequency.scm`
was checked under both `npli` and native `nplc` on a sample input and produced
byte-identical output.
