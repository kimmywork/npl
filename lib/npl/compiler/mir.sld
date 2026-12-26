; Compiler mid-end NPL-MIR pipeline: Core-AST lowering, verification,
; CP0 constant/copy propagation, type analysis, contification, escape
; analysis, pretty-printing, and lowering back to Core-AST.
(define-library (npl compiler mir)
  (export
    MIR-SHADOWED-PRIMS
    MIR-IPO-INLINE
    mir-lower-program
    mir-verify-module!
    mir-optimize-module
    mir-optimize-expr
    mir-collect-ipo-summary
    mir-print-module
    mir-module-to-core)
  (import
    (npl internal primitive)
    (only (scheme base) assoc length string<?)
    (scheme internal frontend)
    (npl compiler mir-effects)
    (npl compiler control))
  (include "mir/lower.scm")
  (include "mir/verify.scm")
  (include "mir/cp0.scm")
  (include "mir/types.scm")
  (include "mir/gvn.scm")
  (include "mir/loop.scm")
  (include "mir/fusion.scm")
  (include "mir/contify.scm")
  (include "mir/opt-escape.scm")
  (include "mir/escape.scm")
  (include "mir/ipo.scm")
  (include "mir/print.scm")
  (include "mir/to-core.scm"))
