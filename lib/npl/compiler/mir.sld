; Compiler mid-end NPL-MIR pipeline: Core-AST lowering, verification,
; CP0 constant/copy propagation, type analysis, contification, escape
; analysis, pretty-printing, and lowering back to Core-AST.
(define-library (npl compiler mir)
  (export
    MIR-SHADOWED-PRIMS
    mir-lower-program
    mir-verify-module!
    mir-optimize-module
    mir-print-module
    mir-module-to-core)
  (import
    (npl internal primitive)
    (only (scheme base) assoc length)
    (scheme internal frontend)
    (npl compiler mir-effects)
    (npl compiler control))
  (include "../../../src/compiler/mir/lower.scm")
  (include "../../../src/compiler/mir/verify.scm")
  (include "../../../src/compiler/mir/cp0.scm")
  (include "../../../src/compiler/mir/types.scm")
  (include "../../../src/compiler/mir/contify.scm")
  (include "../../../src/compiler/mir/escape.scm")
  (include "../../../src/compiler/mir/print.scm")
  (include "../../../src/compiler/mir/to-core.scm"))
