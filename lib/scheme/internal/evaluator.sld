(define-library (scheme internal evaluator)
  (export make-eval-environment make-eval-environment-from-imports
          eval-in-environment eval-load-file eval-load-profiled-file
          set-eval-standard-root!
          eval-unspecified? eval-environment? eval-condition-text
          eval-environment-names)
  (import (scheme base)
          (scheme cxr)
          (scheme read)
          (scheme file)
          (scheme write)
          (only (scheme process-context) get-environment-variable)
          (only (npl internal primitive)
                npl_freeze_literal npl_closure_set_name string->keyword read-file
                npl_platform_feature
                npl_keyword_parse npl_keyword_missing
                npl_mark_scope_begin npl_mark_scope_begin_frame
                npl_mark_scope_end npl_mark_scope_save npl_mark_scope_push
                npl_mark_scope_procedure)
          (only (scheme internal frontend)
                make-frontend-session
                frontend-source-bindings
                package-meta-shared-files
                frontend-expand-datum
                frontend-expand-raw
                parse-source-file-input
                expand-includes
                path-dir
                with-frontend-errors
                cell-get PROFILE-MODE
                frontend-register-runtime-library!
                frontend-reset-interaction-bindings!
                frontend-session-value-environment
                frontend-session-macro-environment
                frontend-require-bound!
                frontend-head-value-bound?
                frontend-error?
                frontend-error-message
                frontend-set-standard-root!
                frontend-datum->runtime
                core-expand-letstar
                core-body-expression
                frontend-bytevector-items->runtime
                frontend-set-native-hook!
                frontend-set-strict-r7rs!
                frontend-set-c-primitive-hook!
                frontend-numeric-alias-suffixes
                primitive-row
                display-name-of
                string-assoc-value
                nplm-init-search-paths!
                nplm-loaded-hashes)
          (only (npl compiler mir) mir-optimize-expr)
          (npl internal script-path))
  (begin
    (define-c-primitive (%count-start (interpreted any)) any "npl_profile_start")
    (define-c-primitive (%count-register (path any) (hash any) (kind any) (line any) (column any) (arms any)) any
      "npl_profile_register")
    (define-c-primitive (%count-hit (handle any)) any "npl_profile_hit")
    (define-c-primitive (%count-test (handle any) (value any)) any "npl_profile_test")
    (define-c-primitive (%count-arm (handle any) (arm any)) any "npl_profile_arm")
    (define-c-primitive (%count-choice (handle any) (yes any) (no any) (value any)) any
      "npl_profile_choice")
    (define-c-primitive (%eval-callback (procedure any)) any "npl_eval_callback")
    (define-c-primitive (%orgasm-closure (chunk any) (env any) (unbound any)) any
      "npl_orgasm_make_closure")
    (define-c-primitive (%orgasm-run (chunk any) (env any) (unbound any)) any
      "npl_orgasm_run_chunk")
    (define-c-primitive (%orgasm-closure? (val any)) any
      "npl_orgasm_closure_p")
    (define-c-primitive (%orgasm-bump-prim-epoch!) any
      "npl_orgasm_bump_prim_epoch")
    (define-c-primitive (%orgasm-ensure-dir (path any)) any
      "npl_ensure_directory")
    (define-c-primitive (%orgasm-atomic-rename (src any) (dst any)) any
      "npl_atomic_rename_file")
    (define-c-primitive (%orgasm-open-temp-file (prefix any)) any
      "npl_open_exclusive_temp_file")
    (define-c-primitive (%orgasm-make-ht (kind any) (eq any) (hash any) (cap any)) any
      "npl_make_hash_table")
    (define-c-primitive (%orgasm-ht-ref (ht any) (key any) (missing any)) any
      "npl_hash_table_ref")
    (define-c-primitive (%orgasm-ht-set! (ht any) (key any) (val any)) any
      "npl_hash_table_set")
    (define-c-primitive (%orgasm-ht-delete! (ht any) (key any)) any
      "npl_hash_table_delete")
    (define-c-primitive (%orgasm-ht-contains? (ht any) (key any)) any
      "npl_hash_table_contains_p"))
  (include "../ordered-chain.scm" "evaluator-compile.scm" "orgasm-cache.scm" "orgasm.scm" "evaluator-session.scm"))
