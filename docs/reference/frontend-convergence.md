# Unified Reader & Frontend Convergence Plan

This document records the convergence of reader, expander, and frontend semantics across `nplc`, `npli` (evaluator/REPL), and the LSP:

## 1. Current Converged Architecture

### A. Unified Scheme/NPL Reader (`(scheme internal reader)` & `(npl reader)`)
- **Legacy C runtime reader removed**: `runtime/read.c`, `runtime/read-array.c`, `runtime/read-buffer.c`, `runtime/read-directive.c`, `runtime/read-ext.c`, and `runtime/read-neoteric.c` have been removed from `runtime/`.
- **Single port-streaming Scheme reader**: `(scheme internal reader)` (`lib/scheme/internal/reader.sld`, Layer 1) implements R7RS + NPL datum reading (comments, `#n=`/`#n#` datum labels, vectors, `#u8(...)`, SRFI 47 `#nA(...)` arrays, curly-infix/neoteric, keywords, barred identifiers, uppercase/lowercase hex escapes, per-port directive state, and readtable hooks).
- **Extensible `#!...` reader directives**: `(npl reader)` exports `define-reader-directive`, `register-reader-directive!`, `unregister-reader-directive!`, `reader-directive-ref`, `reader-directives`, `reader-skip`, and per-port `reader-state-*` accessors. Built-in directives (`#!fold-case`, `#!no-fold-case`, `#!colon-keyword`, `#!srfi-88`, `#!curly-infix`, `#!no-curly-infix`) are registered through the same directive registry.
- **Numeric parsing substrate**: `runtime/number_read.c` (`npl_number_from_string`) remains the single shared numeric parser used by `string->number`, `(scheme internal reader)`, and `(scheme internal frontend)`.

### B. Shared Frontend & Evaluator (`(scheme internal frontend)`)
| Layer | Implementation | Status |
|---|---|---|
| **AST Tag Constants (100–230)** | `tools/schema/tags_and_flags.json` → `lib/scheme/internal/ast-tags.scm`, `formal/NplFormal/Core/TagDefs.lean`, `runtime/npl-flags.h` | **Complete** (verified by `tools/gen_tags.py --check`) |
| **Macro Expansion (`syntax-rules`)** | `(scheme internal frontend)` | **Complete** (shared by `nplc`, `npli`, LSP; verified by Lean formal oracle) |
| **Core Normalization (`let*`, `letrec`/`letrec*`, internal `define`, `begin`)** | `(scheme internal frontend)` (`forms.scm`) | **Complete** (`evaluator-compile.scm` and AOT frontend share `core-expand-letstar` / `core-body-expression`) |
| **Library Resolution (`define-library`, `import`, `cond-expand`, `.nplm`)** | `(scheme internal frontend)` (`library.scm`, `library-paths.scm`, `nplm-load.scm`) | **Complete** (unified across `nplc`, `npli`, and LSP) |
| **Primitive Error Propagation** | `(scheme base)` (`lib/scheme/primitives.scm`, `integer.scm`, `vector.scm`, `string.scm`) | **Expanded** (19 core R7RS data primitives validate & raise via Scheme/CPS `raise` in both `nplc` and `npli`) |

## 2. Step 1 Completed (This Commit)
- Created `tools/schema/tags_and_flags.json` and `tools/gen_tags.py` (`--check` mode for CI).
- Generated and synchronized:
  - `runtime/npl-flags.h` (included by `runtime/npl-value.h` / `runtime/npl.h`)
  - `formal/NplFormal/Core/TagDefs.lean` (imported by `formal/NplFormal/Core/Syntax.lean`)
  - `lib/scheme/internal/ast-tags.scm` (canonical Scheme AST tag definitions)
- Verified three-way semantic equivalence across Lean oracle, `npli`, and `nplc` via `tools/diff_formal.py` (1,000 random programs).
