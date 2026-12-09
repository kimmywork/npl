(define-library (npl process)
  (export delete-directory executable-path make-temporary-directory
          run-process run-process* set-command-line!
          child-process-deadline!)
  (import (only (npl internal primitive)
                delete-directory executable-path make-temporary-directory
                run-process set-command-line!))
  (begin
    (define-c-primitive (npl_process_run_full
                          (arguments any) (input any) (output any)
                          (error any)) any
      "npl_process_run_full")
    (define (run-process* arguments input output error)
      (npl_process_run_full arguments input output error))
    ;; Bound every program this process spawns; a child that overruns exits
    ;; with status 124 and a message instead of stalling the caller.
    (define-c-primitive (child-process-deadline! (seconds any)) any
      "npl_process_set_deadline_prim")))
