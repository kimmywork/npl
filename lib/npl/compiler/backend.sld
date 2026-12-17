; Compiler QBE codegen backend: SSA emission for programs and separate
; modules, C FFI stub generation, reachability pruning, and MIR emission.
(define-library (npl compiler backend)
  (export
    OMIT-DESCRIPTORS
    PRUNE-FUNCTIONS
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
  (include "../../../src/compiler/backend/primitives.scm")
  (include "../../../src/compiler/backend/state.scm")
  (include "../../../src/compiler/backend/data.scm")
  (include "../../../src/compiler/backend/debug.scm")
  (include "../../../src/compiler/backend/numeric.scm")
  (include "../../../src/compiler/backend/inline-alloc.scm")
  (include "../../../src/compiler/backend/environment.scm")
  (include "../../../src/compiler/backend/expression.scm")
  (include "../../../src/compiler/backend/inline.scm")
  (include "../../../src/compiler/backend/inline-extra.scm")
  (include "../../../src/compiler/backend/primitive-values.scm")
  (include "../../../src/compiler/backend/tail.scm")
  (include "../../../src/compiler/backend/bindings.scm")
  (include "../../../src/compiler/backend/c-stubs.scm")
  (include "../../../src/compiler/backend/reachable.scm")
  (include "../../../src/compiler/backend/program.scm")
  (include "../../../src/compiler/backend/module.scm"))
