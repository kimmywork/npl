; Compiler QBE codegen backend: SSA emission for programs and separate
; modules, C FFI stub generation, reachability pruning, and MIR emission.
(define-library (npl compiler backend)
  (export
    OMIT-DESCRIPTORS
    PRUNE-FUNCTIONS
    MIR-IPO-INLINE
    emit-mir
    emit-program
    emit-module-ssa
    emit-nplm-only
    expand-module-unit
    expand-for-c-stubs
    write-c-stubs
    write-c-stubs-file)
  (import
    (npl internal primitive)
    (only (scheme base) length memq)
    (only (npl string) string-join)
    (scheme internal frontend)
    (npl compiler support)
    (npl compiler mir-effects)
    (npl compiler control)
    (npl compiler mir))
  (include "backend/primitives.scm")
  (include "backend/state.scm")
  (include "backend/data.scm")
  (include "backend/debug.scm")
  (include "backend/numeric.scm")
  (include "backend/inline-alloc.scm")
  (include "backend/environment.scm")
  (include "backend/expression.scm")
  (include "backend/inline.scm")
  (include "backend/inline-extra.scm")
  (include "backend/inline-fast.scm")
  (include "backend/primitive-values.scm")
  (include "backend/tail.scm")
  (include "backend/bindings.scm")
  (include "backend/c-stubs.scm")
  (include "backend/reachable.scm")
  (include "backend/program.scm")
  (include "backend/module.scm"))
