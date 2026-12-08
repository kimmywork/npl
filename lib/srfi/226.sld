;; Composite (srfi 226) library re-exporting all SRFI 226 control components.
(define-library (srfi 226)
  (export
    ;; (srfi 226 prompt)
    make-continuation-prompt-tag default-continuation-prompt-tag
    continuation-prompt-tag?
    call-with-continuation-prompt abort-current-continuation
    ;; (srfi 226 continuation)
    &continuation make-continuation-violation continuation-violation?
    continuation-violation-prompt-tag
    call-with-non-composable-continuation
    call-with-current-continuation call/cc
    call-with-composable-continuation
    call-in-continuation call-in return-to
    call-in-initial-continuation
    call-with-continuation-barrier
    continuation-prompt-available?
    dynamic-wind unwind-protect
    ;; (srfi 226 inspection)
    continuation? non-composable-continuation?
    ;; (srfi 226 shift-reset)
    reset reset-at shift shift-at
    ;; (srfi 226 continuation-mark)
    with-continuation-mark with-continuation-marks
    call-with-immediate-continuation-mark
    current-continuation-marks continuation-marks
    continuation-mark-set? continuation-mark-set->list
    continuation-mark-set->list* continuation-mark-set->iterator
    continuation-mark-set-first
    make-continuation-mark-key continuation-mark-key?
    ;; (srfi 226 parameter)
    make-parameter make-thread-parameter parameterize parameter?
    current-parameterization parameterization?
    call-with-parameterization temporarily
    ;; (srfi 226 fluid)
    define-fluid define-thread-fluid define-fluidified
    fluid-let fluid-let* fluid-parameter
    ;; (srfi 226 thread-local)
    make-thread-local thread-local? tlref tlset!
    ;; (srfi 226 promise)
    delay delay-force force make-promise promise?
    ;; (srfi 226 condition)
    &condition condition? simple-conditions
    &message make-message-condition message-condition? condition-message
    &irritants make-irritants-condition irritants-condition? condition-irritants
    &who make-who-condition who-condition? condition-who
    &serious make-serious-condition serious-condition?
    &violation make-violation violation?
    &assertion make-assertion-violation assertion-violation?
    &implementation-restriction make-implementation-restriction-violation
    implementation-restriction-violation?
    &non-continuable make-non-continuable-violation non-continuable-violation?
    condition
    ;; (srfi 226 exception)
    with-exception-handler exception-handler-stack
    raise raise-continuable guard
    ;; (srfi 226 time)
    current-time time? seconds+
    ;; (srfi 226 thread)
    &thread make-thread-condition thread-condition?
    &uncaught-exception make-uncaught-exception-condition
    uncaught-exception-condition? uncaught-exception-condition-reason
    &thread-already-terminated make-thread-already-terminated-condition
    thread-already-terminated-condition?
    &thread-timeout make-thread-timeout-condition thread-timeout-condition?
    &thread-abandoned-mutex make-thread-abandoned-mutex-condition
    thread-abandoned-mutex-condition?
    current-thread thread? make-thread
    thread-start! thread-yield! thread-terminate!
    thread-schedule-terminate! thread-join!
    current-interrupt-level disable-interrupts! enable-interrupts!
    thread-interrupt!)
  (import (npl control prompts)
          (npl control continuations)
          (npl control inspection)
          (npl control shift-reset)
          (npl control marks)
          (npl control parameters)
          (npl control fluids)
          (npl control thread-locals)
          (npl control promises)
          (npl control conditions)
          (npl control exceptions)
          (npl control time)
          (npl control threads)))
