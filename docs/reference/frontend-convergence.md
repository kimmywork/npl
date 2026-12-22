# Shared reader and frontend

NPL's compiler, evaluator, and LSP must agree on source meaning. They do not all use the same source adapter: an interactive port reader has different needs from a compiler or editor that tracks source spans.

| Concern | Where to start | Invariant |
| --- | --- | --- |
| Streaming datums | `lib/scheme/internal/reader.sld` and `reader/` in the same directory | Port reads preserve reader options and handle labels, quoting, and literal validation. |
| Frontend source parsing | `lib/scheme/internal/frontend/lexer.scm`, `datum.scm`, `source.scm` | Source spans and directive positions are preserved for diagnostics and probes. |
| Numeric tokens | `runtime/number_read.c` | Port reads, frontend parsing, and `string->number` use the shared numeric substrate. |
| Bindings and macros | `lib/scheme/internal/frontend.sld` and `frontend/{expand,syntax-bindings,toplevel}.scm` | Lexical identity and hygiene survive expansion; compiler, evaluator, and LSP reuse frontend semantics. |
| Imports and modules | `frontend/{library,library-paths,nplm-load}.scm` | Imports resolve the same bindings by name, including aliases and explicit project mappings. |
| Evaluation | `lib/scheme/internal/evaluator-compile.scm` and `orgasm.scm` | Reuse the frontend's derived forms before lowering to evaluator bytecode. |

The [reader reference](reader.md) documents the shared built-in syntax and the `(npl reader)` registry for the streaming reader. Do not assume a runtime registration is available to the compiler or to the evaluator's coverage parser. Built-in diagnostics should preserve the error category and location at both entry points.

When changing a datum or derived form, test port reading and program parsing as appropriate. For binding and macro changes, add a native/evaluator fixture and run the [toolchain and compiler suites](testing.md). If the change falls inside the modeled language subset, use the Lean differential oracle in `tools/diff_formal.py` as an extra check, not as evidence for behavior outside that subset.
