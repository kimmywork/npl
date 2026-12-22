# Extending NPL

This is the maintainer path for changing NPL itself. To publish an application library or external C binding, follow [Packages](../guide/native-packages.md) or [C FFI](../guide/ffi.md) instead. Most packages should not require a toolchain change.

## Take a feature from contract to PR

1. **Define the boundary.** State the public library or syntax, example input and output, malformed inputs, and portability or compatibility limits. Check existing libraries and tests before adding a new facility.
2. **Choose the lowest sufficient layer.** Start in NPL. Move only OS operations or runtime mechanisms that cannot be expressed there into C. Shared language semantics belong in the shared frontend, not in two backend-specific implementations.
3. **Write a discriminating test.** Assert a result or failure that the old implementation does not satisfy. For changes visible to both `nplc` and `npli`, add a shared fixture or differential check. Use a scoped property test for invariants.
4. **Wire exports and dependencies.** Keep library imports acyclic and within the existing layering. Update the [SRFI inventory](srfis.md) or [compatibility report](r7rs-conformance.md) if the public contract changes.
5. **Verify and review.** Run the [relevant suites](testing.md) and `./tools/ast-grep/lint.sh` for Scheme/C edits. Run the [seed relay](bootstrap.md) when appropriate. Include the commands, outcomes, and known limits in the PR.

## In-tree library or SRFI alias

Put the implementation in `lib/npl/` and declare a focused `.sld` export list. Standard Scheme libraries live in `lib/scheme/`; keep low-level runtime primitives and shared frontend support below user-facing packages. An `(srfi N)` compatibility library should re-export from the owning library rather than duplicate definitions. Import narrower dependencies on lower layers; avoid making a bootstrap or base library depend on a higher-level package. Run the library metadata checks to confirm export origins and dependency direction.

- **Resolution**: The CLI supplies `NPL_PROJECT_MAP` from the manifest and lock. Outside that map, the standard-library names resolve relative to the SDK's library root. The path key must match the in-tree `define-library` name; keep helpers in sibling files included by the library.
- **Dependency direction**: Runtime primitives import nothing. Standard libraries may use core helpers, not application extensions. Extensions may use lower-level extensions without cycles. SRFI wrappers are leaves; no owning library should depend on its alias. Check the exceptions and actual dependency graph with the library metadata suite rather than classifying a library by its directory alone.
- **Binding identity**: Where two libraries intentionally expose the same binding, re-export the original. Defining a new procedure with the same name and behavior does not make it the same import.

## Runtime primitive or native package

A library-local `define-c-primitive` binds one C symbol taking and returning `NplVal`. The annotations describe the ABI; the C code must validate inputs itself and signal catchable Scheme errors. Add a shared primitive-table entry only for a core binding that genuinely needs it. In-tree native packages integrate through `lib/CMakeLists.txt` and a library `native-package` declaration; follow the existing linked or shared package pattern. Keep C99 for runtime C and avoid embedding a second runtime in a native extension.

- **Ownership**: Account for acquiring, publishing, and releasing every non-GC resource, including error paths. A pointer box does not own its target.
- **GC**: Register managed values held outside scanned roots, use the write barrier for stores that can create older-to-younger edges, and restore root/cleanup counts on a nonlocal recovery path. Normal-return unrooting is not sufficient if a raise jumps over it.
- **Errors**: Reject bad arguments with a catchable error; do not exit, silently stub unsupported behavior, or ignore flags. For runtime primitives, implement the non-`longjmp` `int npl_<op>_status(..., NplVal *out)` contract (unrooting GC roots, freeing temporary buffers, and releasing locks before returning `1`) and keep the legacy `NplVal` entry point as a thin wrapper; see [Native ABI and ownership](native-abi.md#error-propagation-and-status-code-primitives). Assert negative cases as well as valid inputs.
- **Control flow**: A plain synchronous FFI call is not a general C-to-Scheme callback mechanism. Use the existing runtime call paths with their [dispatch contracts](procedure-representations.md) for internal integrations.

## Derived syntax or changes to the runtime model

Prefer a library macro if importing it is sufficient. For an import-free form, trace `lib/scheme/internal/frontend/` and the evaluator/compiler consumers. Preserve binding identities and source diagnostics, cover invalid syntax, and document any R7RS differences. If a data layout changes, check the GC scanner and generated tag constants, and evaluate whether the existing pinned SSA can still link against the runtime before changing it.

See [Architecture](architecture.md) for entry points, [Native ABI and ownership](native-abi.md) for the boundary contract, and [Debugging](diagnostics.md) if only one execution path reproduces your failure.

## Worked changes by layer

### An in-tree library

A library is one file, `lib/<prefix>/<name>.sld`, containing exactly one
`define-library` whose name matches the path:

```scheme
; lib/srfi/42.sld
(define-library (srfi 42)
  (export every fold)
  (import (scheme base))
  (include "42.scm"))       ; helpers, relative to this file
```

Rules:

- **Resolution order.** Both `nplc` and `npli` check `NPL_PROJECT_MAP` first
  (populated automatically by the `npl` CLI from `package.meta` /
  `package.lock`). Otherwise, `(scheme …)`, `(npl …)`, and `(srfi …)` resolve
  against the standard library root (`--stdlib-root`, `NPL_STDLIB_ROOT`, or
  the install layout); every other name resolves relative to the importing
  program's directory (`library-installed-key?`, `library-path-for-key` in
  `lib/scheme/internal/frontend/library-paths.scm` and `library.scm`).
- **Exactly one `define-library` per file**, and its name must equal the path
  key (parts joined by `/`): the loader rejects zero or two forms and a
  mismatched name.
- **Helpers** go in a sibling `.scm` pulled in by `(include "x.scm")`, or in
  the `begin` of the library. `include-library-declarations` and
  `cond-expand` (with `library`, `and`, `or`, `not`, `else`, features
  `r7rs`, `npl`, `full-unicode`, `ratios`, `exact-closed`, `exact-complex`,
  `ieee-float`, `posix`, and `unix`) work.
- **A new `(scheme …)` name must be listed in `lib/scheme/libraries.scm`.**
  That file is the index used by `cond-expand (library ...)` and
  `library-standard-available?`. `(npl …)` and `(srfi …)` names do not need
  an index entry: `cond-expand (library ...)` also checks whether the
  library file exists. The feature list belongs in
  `lib/scheme/text-io.scm` (`features`) and `library-feature-name?` in
  `lib/scheme/internal/frontend/library.scm`; keep the two in sync.
- **NPL extension names are canonical; SRFI numbers are aliases.** Put the
  implementation in `lib/npl/…` and keep the `(srfi N)` library as a thin
  re-export. For example, `(npl list)` owns SRFI 1 and `(srfi 1)` imports and
  re-exports it; `(npl data range)` owns SRFI 196. Do not duplicate the
  procedure bodies. A canonical library is complete for its standard: names
  shared with `(scheme base)` are re-exported from the same binding, not
  redefined, so importing `(scheme base)` and `(npl list)` together is valid.
  The SRFI 189 split is the exception: `(npl data maybe)` and
  `(npl data either)` are disjoint subsets; use `(npl data option)` or
  `(srfi 189)` for the complete surface.
- **Import libraries individually.** R7RS import sets do not support
  grouping inside a library name, so `(npl data (set range))` is not valid.
  Use `(import (npl data set) (npl data range))`; there are no aggregate
  libraries.

#### Library layers and dependency direction

Use the library graph, not directory labels, to keep dependencies acyclic:

| Layer | Libraries | May import |
|---|---|---|
| L0 runtime | `(npl internal primitive)` | nothing |
| L1 core | `(scheme internal frontend)`, `(npl internal repl-io)` | L0; `(scheme internal frontend)` may also import `(scheme base)` |
| L2 standard | `(scheme *)` and `(scheme internal *)` | L0, L1, lower `(scheme *)` |
| L3 extensions | `(npl list)`, `(npl string)`, `(npl string cursor)`, `(npl string immutable)`, `(npl vector)`, `(npl hashtable)`, `(npl comparator)`, `(npl sort)`, `(npl data ...)`, `(npl time)`, `(npl unix)`, `(npl fs)`, `(npl net)`, `(npl tls)`, `(npl ffi)`, `(npl native)`, `(npl platform)`, `(npl lambda)`, `(npl keyword)`, `(npl format)`, `(npl infix)`, `(npl match)`, `(npl record)`, `(npl process)`, `(npl test)` | L0-L2, lower L3 |
| L4 SRFI aliases | `(srfi *)` | L3 only |

- `(npl internal *)` must not import `(scheme *)`. `(npl internal primitive)`
  and `(npl internal repl-io)` satisfy this.
- The reader and expansion frontend is one library, `(scheme internal frontend)`,
  imported by nplc, `(scheme internal evaluator)` and the LSP analyzer. It is
  no longer an `(npl internal *)` library: it may import `(scheme base)` and
  the standard library, which is what lets `src/compiler/common/base.scm` drop
  its bootstrap-era hand-written helpers. It must stay below
  `(scheme internal evaluator)` in the DAG: that library is its only
  `(scheme *)` importer, and no standard library may import it.
- The evaluator and its eval/load adapter implement `(scheme eval)`,
  `(scheme load)`, and `(scheme repl)`, so they live under
  `(scheme internal evaluator)` and `(scheme internal eval-runtime)`. They may
  import `(scheme base)`; that is why they are not `(npl internal *)`.
- `(scheme *)` must not import `(npl list)`, `(npl hashtable)`, or another
  extension library. If a standard library needs a utility, put it in L0/L1
  or implement it in the standard library.
- Extension libraries may import a lower L3 library, but must not form a
  mutual or circular dependency. For example, `(npl data range)` may import
  `(npl list)`; `(npl list)` must not import `(npl data range)`. If two
  libraries need each other, extract their shared code into a lower-level
  library.
- `(srfi *)` is a leaf: it re-exports `(npl *)` and is not imported by other
  libraries.
- All library nodes must form a DAG. A period or library rename must not
  introduce a back-edge.
- Export with `export` or `(rename internal external)`; `(scheme base)` maps
  `integer-add` to `+` this way.

Cover the behavior with a fixture or a compiler suite ([testing](testing.md)).
A library change needs no relay.

### A C primitive (a new runtime function for an in-tree library)

```scheme
(define-c-primitive (string-trim-left (s string) (chars string)) string)
```

- Names the C function by the runtime rule unless a symbol is given:
  `npl_` is kept or added, `->` becomes `_to_`, a final `?` becomes `_p`,
  `!` is dropped, `-` becomes `_` (`string-trim-left` →
  `npl_string_trim_left`).
- Types: `any pair fixnum index integer number real char string symbol
  vector bytevector procedure port boolean`, plus `values` as a result type
  (`npl_make_values(count, array)`). Types are recorded, not checked; the C
  function validates its arguments and signals a catchable error (in-tree
  runtime primitives use the non-`longjmp` `*_status` contract in
  [Native ABI and ownership](native-abi.md#error-propagation-and-status-code-primitives);
  external `define-c-primitive` extensions may raise with
  `npl_primitive_error(who, message, irritant)`).
- Top level only (program body or library `begin`), must precede uses, must
  not rebind a name.
- `(%c-call "sym" (types ...) args ...)` and `(%c-procedure "sym" (types ...))`
  call or take a procedure value without binding a name.
- Under npli a declared primitive resolves through `C-PRIMITIVE-HOOK`
  (`lib/scheme/internal/evaluator-session.scm`); under nplc it is a direct C call.

The C side and the full type list are in [C Functions From NPL](../guide/ffi.md).

#### When a primitive belongs in the shared table instead

`lib/scheme/internal/frontend/primitive-table.scm` is the frontend registry.
Add a row there only when the primitive is needed **before any import**: by
the compiler itself, by `(scheme base)`'s implementation, by derived syntax,
records, or hash tables. Those rows are exported by `(npl internal primitive)`,
participate in control conversion (every row is synchronous), and changing
them changes the seed, so they need a relay. Everything else — anything a
user program or an ordinary library can declare — belongs in
`define-c-primitive` or a standalone `(npl native)` package.

### A binding to an existing C library

Use level A (`NplVal` ABI, hand-written against `include/npl/npl.h`) for full
control, or level B (`define-c-function`) for plain C types:

```scheme
(define-c-function strlen "strlen" (string) -> size_t)
(nplc prog.scm -L . -l mylib -o prog)
```

Stubs are generated by `nplc` for executables, and by
`nplc --emit=c-stubs prog.scm -o stubs.c` for `npli`; `npli -l ./libmylib.so`
loads a shared library at run time. Pointers are boxed addresses the collector
never follows or frees; `(npl ffi)` provides `with-resource` for release
(exactly once, including on raise, continuation escape, and `exit`).

This needs no compiler change and no relay. Complete reference, including
`pointer-out`, multiple values, and the portability limits:
[C Functions From NPL](../guide/ffi.md).

### Derived syntax (macros available without imports)

Two levels, both in `lib/scheme/internal/frontend/`:

**A `syntax-rules` macro** — add a `define-syntax` to the string
`DERIVED-SYNTAX-SOURCE` in `derived.scm`, or to `MATCH-SYNTAX_SOURCE` in
`derived-match.scm` (both are parsed at expansion startup by
`expand-derived-syntax`). Keywords are pre-bound before any rule is parsed,
so a macro may use one defined later in the string. This is how `cond`,
`guard`, `define-record-type`, `parameterize`, and `match` are defined.

**An expansion-time core form** — when `syntax-rules` cannot do the work
(count items, classify a datum, or produce a definition that must reach the
enclosing body), add a handler in the `expand-keyword-or-application` chain
in `expand.scm`, implement it beside the existing ones
(`expand-record.scm`, `expand-match.scm`), and have the macro call it.
Existing forms: `%record-index`, `%record-make`, `%match-length`,
`%match-literal`, `%match-identifier?`, `%match-member?`,
`%match-ellipsis?`, `%c-call`, `%c-procedure`.

**Export it from `(npl internal primitive)`** — add the keyword to
`PRIMITIVE-MACRO-SOURCE` in `library-primitives.scm`, otherwise
`(import (npl internal primitive))` and any `(npl …)` shim fails with
`missing primitive syntax binding`. Optionally add a shim library
(`lib/npl/match.sld`) and a fixture.

**Ordering constraint.** npli compiles the frontend as the `(scheme internal frontend)`
library, and in a library body a name produced by macro output is not bound
before the macro use. So a record type — or anything a macro defines — must
appear **before its first use** in the frontend sources. This is why
`syntax-transformer` is defined above `parse-syntax-rules`
(`syntax.scm`); nplc's self-compile passes either way, but
`tools/build_toolchain.sh` fails if the order is wrong.

Derived-syntax changes are compiler-source changes: relay, and a test that
fails on the previous seed ([testing](testing.md)).
