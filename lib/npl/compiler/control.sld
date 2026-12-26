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
    control-call-cc-name?
    control-escape-cc-candidate
    control-escape-bindings-shadow?
    control-escape-no-ref-bindings
    control-escape-check-no-ref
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
    direct-bounded-dag-name?
    direct-entry
    direct-entry-for
    direct-rest-count
    direct-target
    direct-unsafe!
    nplm-direct-entries
    ;; .nplm interface writer
    NPLM-PENDING-IPO
    nplm-write-interface)
  (import
    (npl internal primitive)
    (only (scheme base) assoc length memv)
    (scheme internal frontend)
    (rename (only (npl compiler support) compiler-tagged-node?)
            (compiler-tagged-node? control-tagged?)))
  (include "control/core-names.scm")
  (include "control/control.scm")
  (include "control/control-handlers.scm")
  (include "control/control-capture.scm")
  (include "control/control-program.scm")
  (include "control/arity-specialize.scm")
  (include "control/direct-calls.scm")
  (include "control/nplm-write.scm"))
