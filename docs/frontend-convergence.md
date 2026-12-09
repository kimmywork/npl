# Dual Reader & Dual Evaluator Frontend Convergence Plan

This document records the inventory of duplicated semantics between:
1. **Reader**: C runtime reader (`runtime/read*.c`, `runtime/lexer.c`) vs Scheme compiler reader (`src/compiler/reader/*.scm`)
2. **Evaluator / Frontend**: Evaluator compiler (`lib/scheme/internal/evaluator-compile.scm`) vs AOT compiler frontend (`src/compiler/frontend/*.scm`)

## 1. Inventory of Divergences & Shared Boundaries

### A. Reader (`runtime/read*.c` vs `src/compiler/reader/*.scm`)
| Feature | `runtime/read*.c` (C) | `src/compiler/reader/*.scm` (Scheme) | Convergence Action |
|---|---|---|---|
| Datum labels (`#n=`, `#n#`) | `read.c` + `read-buffer.c` | `src/compiler/reader/datum.scm` | Keep C reader as canonical runtime `read` (needed for REPL/ports); share test fixtures. |
| Reader directives (`#!fold-case`, `#!colon-keyword`, `#!curly-infix`) | `runtime/read-directive.c`, `runtime/read-neoteric.c` | `src/compiler/reader/lexer.scm` | Align directive state transitions; add differential reader tests across `npli` and `nplc`. |
| Number syntax (exact/inexact, bignum, rational, complex) | `runtime/number_read.c` | Calls `npl_lex_number` / `npl_number_from_string` | Already converged onto C runtime substrate (`runtime/number_read.c`). |
| String escapes & UTF-8 | `runtime/lexer.c` | `src/compiler/reader/lexer.scm` | Share Unicode escape table & edge-case tests. |

### B. Frontend & Evaluator (`lib/scheme/internal/evaluator-compile.scm` vs `src/compiler/frontend/`)
| Layer | Compiler Frontend (`src/compiler/frontend/`) | Evaluator (`lib/scheme/internal/evaluator-compile.scm`) | Status |
|---|---|---|---|
| **AST Tag Constants (100–230)** | Hand-written integer literals in `forms.scm`, `control.scm`, `direct-calls.scm` | Hand-written integer literals in `evaluator-compile.scm` | **Step 1 Complete**: Single source of truth in `tools/schema/tags_and_flags.json` generating `lib/scheme/internal/ast-tags.scm`, `formal/NplFormal/Core/TagDefs.lean`, and `runtime/npl-flags.h`. |
| **Macro Expansion (`syntax-rules`)** | `src/compiler/frontend/expand.scm` + `syntax.scm` + `transcription.scm` | Reuses shared expander via `(scheme internal ...)` | Verified by `formal/NplFormal/Core/Hygiene.lean` + `tools/diff_formal.py`. |
| **Core Normalization (`let*`, `letrec`/`letrec*`, internal `define`, `begin`)** | `src/compiler/frontend/forms.scm` | `lib/scheme/internal/evaluator-compile.scm` | **Step 2 (Next)**: Extract `core-expand-letstar`, `core-body-expression`, and `core-normalize-form` into a shared `(npl internal core-ast)` library imported by both paths. |
| **Library Resolution (`define-library`, `import`, `cond-expand`)** | `src/compiler/frontend/libraries.scm` | `lib/scheme/internal/libraries.scm` | **Step 3**: Unify library search path and `cond-expand` feature resolution behind one shared Scheme module. |

## 2. Step 1 Completed (This Commit)
- Created `tools/schema/tags_and_flags.json` and `tools/gen_tags.py` (`--check` mode for CI).
- Generated and synchronized:
  - `runtime/npl-flags.h` (included by `runtime/npl-value.h` / `runtime/npl.h`)
  - `formal/NplFormal/Core/TagDefs.lean` (imported by `formal/NplFormal/Core/Syntax.lean`)
  - `lib/scheme/internal/ast-tags.scm` (canonical Scheme AST tag definitions)
- Verified three-way semantic equivalence across Lean oracle, `npli`, and `nplc` via `tools/diff_formal.py` (1,000 random programs).
