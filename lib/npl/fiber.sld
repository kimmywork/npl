(define-library (npl fiber)
  (export fiber-run fiber-call/cc fiber-active?)
  (import (scheme base))
  (begin
    (define-c-primitive (fiber-run (thunk any)) any "npl_fiber_run")
    (define-c-primitive (fiber-call/cc (proc any)) any "npl_fiber_call_cc")
    (define-c-primitive (fiber-active?) any "npl_fiber_active_p")))
