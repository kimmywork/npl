(define-library (scheme internal evaluator)
  (export make-eval-environment make-eval-environment-from-imports
          eval-in-environment eval-load-file
          set-eval-standard-root!
          eval-unspecified? eval-environment? eval-condition-text)
  (import (scheme base)
          (scheme read)
          (scheme file)
          (scheme write)
          (only (npl internal primitive)
                npl_freeze_literal npl_closure_set_name string->keyword
                npl_keyword_parse npl_keyword_missing
                npl_mark_scope_begin npl_mark_scope_begin_frame
                npl_mark_scope_end npl_mark_scope_save npl_mark_scope_push
                npl_mark_scope_procedure)
          (npl internal frontend)
          (npl internal script-path))
  (begin (define-c-primitive (%eval-callback (procedure any)) any "npl_eval_callback"))
  (include "../ordered-chain.scm" "evaluator-compile.scm" "evaluator-session.scm"))
