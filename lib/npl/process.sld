(define-library (npl process)
  (export delete-directory executable-path make-temporary-directory
          run-process run-process* set-command-line!
          child-process-deadline!
          set-environment-variable! delete-environment-variable!)
  (cond-expand
    ((or linux darwin)
     (export run-process/measured)
     (begin
       ;; Returns (exit-status . child-cpu-microseconds). The parent enforces
       ;; timeout-ms on the child process group. A timeout returns status 124.
       (define-c-primitive (run-process/measured (argv any) (input any) (output any)
                                                 (stderr any) (timeout-ms any)) any
         "npl_process_run_measured"))))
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
    ;; Set the cooperative deadline for spawned NPL programs; a child that overruns exits
    ;; with status 124 and a message instead of stalling the caller.
    (define-c-primitive (child-process-deadline! (seconds any)) any
      "npl_process_set_deadline_prim")
    (define-c-primitive (set-environment-variable! (name any) (value any)) any
      "npl_set_environment_variable")
    (define-c-primitive (delete-environment-variable! (name any)) any
      "npl_delete_environment_variable")))
