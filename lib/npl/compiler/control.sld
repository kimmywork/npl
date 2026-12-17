; Compiler control-flow lowering, arity specialization, direct-call analysis,
; Core-AST variable analysis, and .nplm interface writer.
(define-library (npl compiler control)
  (export
    ;; Core-AST variable analysis (used by MIR & backend)
    core-names
    core-names-list
    collect-assigned
    ;; Control-flow / CPS & stack-intrinsic state and helpers
    CONTROL-ENTRY-NAME
    CONTROL-NEXT-NAME
    MIR-STACK-OPS-ACTIVE
    control-symbol
    control-tagged?
    control-fresh-name
    control-transfer-name?
    stack-op-name?
    stack-intrinsic-active?
    control-application
    control-function-form?
    control-function-name
    control-transform-function
    control-program-definitions
    control-program-steps
    control-program
    ;; Arity specialization
    arity-specialize-program
    ;; Direct-call analysis & .nplm direct entries
    direct-calls-analyze!
    direct-entry
    direct-entry-for
    direct-rest-count
    direct-target
    direct-unsafe!
    nplm-direct-entries
    ;; .nplm interface writer
    nplm-write-interface)
  (import
    (npl internal primitive)
    (only (scheme base) assoc length memv)
    (scheme internal frontend))
  (include "../../../src/compiler/frontend/core-names.scm")
  (include "../../../src/compiler/frontend/control.scm")
  (include "../../../src/compiler/frontend/control-handlers.scm")
  (include "../../../src/compiler/frontend/control-capture.scm")
  (include "../../../src/compiler/frontend/control-program.scm")
  (include "../../../src/compiler/frontend/arity-specialize.scm")
  (include "../../../src/compiler/frontend/direct-calls.scm")
  (include "../../../src/compiler/frontend/nplm-write.scm"))
