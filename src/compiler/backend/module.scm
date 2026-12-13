; Separate module compilation backend (P1.3):
; - Selective QBE symbol export for module exports & macro hidden-exports
; - External .nplm symbol registration (FUNCS / FUNC-ARITIES / GLOBS / DIRECT-TABLE)
; - Module-level idempotent initializer $npl__init__<Mod>()
; - .sld and --module .scm unit expansion and SSA + .nplm emission

(define BACKEND-EXPORT-SET (cell #f))
(define MODULE-RUNNER-NAME "_npl_mod_runner")
(define MODULE-BODY-NAME "_npl_mod_body")

(define (backend-symbol-exported? nm)
  (let ((tbl (cell-get BACKEND-EXPORT-SET)))
    (if tbl (npl_hash_table_ref tbl nm #f) #f)))

(define (backend-mark-exported! nm)
  (let ((tbl (cell-get BACKEND-EXPORT-SET)))
    (if tbl (npl_hash_table_set tbl nm #t) 0)))

(define (backend-export-prefix nm)
  (if (backend-symbol-exported? nm) "export " ""))

(define (backend-global-data-prefix nm)
  (if (backend-symbol-exported? nm) "export data " "data "))

; Register external .nplm symbols into FUNCS / FUNC-ARITIES / GLOBS.
(define (register-external-nplm-list entries)
  (if (null? entries)
      0
      (let* ((e (car entries))
             (canon (car e))
             (kind (car (cdr e)))
             (arity (car (cdr (cdr e))))
             (rest (car (cdr (cdr (cdr e))))))
        (if (if (= (string-length (lookup-func canon)) 0)
                (= (string-length (lookup-glob canon)) 0)
                #f)
            (if (string=? kind "fn")
                (register-func canon
                  (if rest (- 0 (+ arity 2)) (+ arity 1)))
                (register-glob canon (global-slot canon)))
            0)
        (register-external-nplm-list (cdr entries)))))

(define (register-external-nplm-symbols!)
  (register-external-nplm-list (cell-get NPLM-EXTERNAL-EXPORTS)))

; Build direct-call table entries for external .nplm functions.
(define (nplm-direct-entries entries)
  (if (null? entries)
      ()
      (let* ((e (car entries))
             (canon (car e))
             (kind (car (cdr e)))
             (arity (car (cdr (cdr e))))
             (rest (car (cdr (cdr (cdr e)))))
             (dsafe (car (cdr (cdr (cdr (cdr e)))))))
        (if (string=? kind "fn")
            (let ((de (direct-entry canon arity rest)))
              (if (not dsafe) (direct-unsafe! de "external") 0)
              (cons (cons canon de) (nplm-direct-entries (cdr entries))))
            (nplm-direct-entries (cdr entries))))))

; Emit calls to $npl__init__<Dep>() for every imported .nplm module.
(define (print-nplm-dep-inits-list deps)
  (if (null? deps)
      0
      (begin
        (display "call $")
        (display (mangle-library-init-name (car deps)))
        (display "()")
        (newline)
        (print-nplm-dep-inits-list (cdr deps)))))

(define (print-nplm-dep-inits)
  (print-nplm-dep-inits-list (rev (cell-get NPLM-LOADED-DEPS))))

; ---------------- module expansion ----------------

(define (module-find-define-library forms)
  (if (null? forms)
      #f
      (if (library-definition? (car forms))
          (car forms)
          (module-find-define-library (cdr forms)))))

(define (module-collect-plain-exports forms acc)
  (if (null? forms)
      (rev acc)
      (let ((f (car forms)))
        (cond
          ((if (if (pair-shape? f) (number? (car f)) #f) (= (car f) 211) #f)
           (let ((nm (cdr (car (car (cdr f))))))
             (module-collect-plain-exports (cdr forms)
               (cons (library-binding nm 1 nm) acc))))
          ((if (if (pair-shape? f) (number? (car f)) #f) (= (car f) 200) #f)
           (let ((nm (cdr (car (cdr f)))))
             (module-collect-plain-exports (cdr forms)
               (cons (library-binding nm 1 nm) acc))))
          (else (module-collect-plain-exports (cdr forms) acc))))))

; Returns (key prefix exports expanded-forms).
(define (expand-module-unit path)
  (let* ((root (path-dir path))
         (raw-forms (expand-includes (parse-source-file path)
                                     root (cons path ())))
         (lib-form (module-find-define-library raw-forms)))
    (if lib-form
        (begin
          (cell-set! TRANSCRIPTION-ALIASES ())
          (cell-set! TRANSCRIPTION-MACRO-ALIASES ())
          (cell-set! EXPAND-REQUIRE-BOUND 1)
          (cell-set! SYNTAX-MARKS (new-mark-table))
          (cell-set! SYNTAX-NEXT-MARK 0)
          (cell-set! EXPAND-NEXT-VALUE 0)
          (cell-set! LIBRARY-ROOT root)
          (cell-set! LIBRARY-REGISTRY ())
          (cell-set! LIBRARY-STANDARD-INDEX ())
          (cell-set! LIBRARY-OUTPUT ())
          (native-package-reset!)
          (nplm-reset!)
          (library-register-inline raw-forms root)
          (cell-set! LIBRARY-PRIMITIVE-MACROS
            (expand-derived-syntax
              (library-primitive-value-environment
                (library-primitive-value-names) ())))
          (let* ((lib-name (car (cdr lib-form)))
                 (key (library-name-key lib-name))
                 (prefix (library-prefix key))
                 (exports (library-load lib-name)))
            (cons key
              (cons prefix
                (cons exports (cons (cell-get LIBRARY-OUTPUT) ()))))))
        (begin
          (nplm-reset!)
          (let* ((stem (driver-stem path))
                 (key (string-append "F"
                        (number->string (library-hash-text stem 0 17))
                        "_" stem))
                 (prefix (string-append "npl__M" key "__"))
                 (saved-prefix (cell-get TOP-DEFINITION-PREFIX)))
            (cell-set! TOP-DEFINITION-PREFIX prefix)
            (let ((expanded (expand-source-program raw-forms root)))
              (cell-set! TOP-DEFINITION-PREFIX saved-prefix)
              (cons key
                (cons prefix
                  (cons (module-collect-plain-exports expanded ())
                        (cons expanded ()))))))))))

; ---------------- module control conversion & SSA emission ----------------

(define (control-module-runner)
  (let ((value-name (control-fresh-name "_npl_mod_val_")))
    (let ((halt-body
            (cons
              (cons (control-symbol "npl_default_prompt_finish")
                (cons (control-symbol value-name) ()))
              ())))
      (let ((halt
              (cons 212
                (cons (cons (control-symbol value-name) ())
                  (cons halt-body ())))))
        (cons 211
          (cons
            (cons (control-symbol MODULE-RUNNER-NAME) ())
            (cons
              (cons
                (control-application "npl_program_run"
                  (cons (control-symbol MODULE-BODY-NAME)
                    (cons halt ())))
                ())
              ())))))))

(define (control-module-body steps)
  (control-transform-function
    (cons 211
      (cons (cons (control-symbol MODULE-BODY-NAME) ())
            (cons steps ())))
    MODULE-BODY-NAME ()))

; Returns (has-steps? . converted-forms).
(define (control-module forms)
  (cell-set! CONTROL-NEXT-NAME 0)
  (let ((definitions (control-program-definitions forms))
        (steps (control-program-steps forms)))
    (if (null? steps)
        (cons #f definitions)
        (cons #t
          (append-list definitions
            (cons (control-module-body steps)
                  (cons (control-module-runner) ())))))))

(define (emit-module-runner body)
  (func-line (string-append "function l $" (function-symbol MODULE-RUNNER-NAME) "() {"))
  (func-line "@start")
  (let ((result (emit-body body ())))
    (func-line (string-append "ret " result)))
  (func-line "}"))

(define (mark-module-exports! exports)
  (if (null? exports)
      0
      (let ((b (car exports)))
        (if (= (library-binding-kind b) 1)
            (backend-mark-exported! (library-binding-payload b))
            0)
        (mark-module-exports! (cdr exports)))))

(define (mark-module-hidden-exports! names)
  (if (null? names)
      0
      (begin
        (backend-mark-exported! (car names))
        (mark-module-hidden-exports! (cdr names)))))

(define (print-module-roots-table mod-id roots)
  (if (null? roots)
      0
      (begin
        (display "data $npl_global_roots_table_")
        (display mod-id)
        (display " = { ")
        (print-global-roots-items roots #t)
        (display " }")
        (newline))))

(define (print-module-roots-reg mod-id roots)
  (if (null? roots)
      0
      (begin
        (display "call $npl_gc_register_roots_slice(l $npl_global_roots_table_")
        (display mod-id)
        (display ", l ")
        (display (count-up roots 0))
        (display ")")
        (newline))))

(define (dump-and-print-module key has-steps)
  (emit-primitive-wrappers (rev (cell-get PRIMITIVE-VALUES)))
  (flush-code-buffers)
  (let ((mod-id (mangle-library-key-id key))
        (init-fn (mangle-library-init-name key))
        (inited-var (mangle-library-inited-name key))
        (roots (rev (cell-get GLOBAL-ROOTS)))
        (descs (rev (cell-get DEBUG-DESCS))))
    (display "data $") (display inited-var) (display " = { l 0 }") (newline)
    (print-module-roots-table mod-id roots)
    (print-debug-desc-table mod-id descs)
    (display "export function l $") (display init-fn) (display "() {") (newline)
    (display "@start") (newline)
    (display "%done =l loadl $") (display inited-var) (newline)
    (display "jnz %done, @already, @run") (newline)
    (display "@already") (newline)
    (display "ret 2") (newline)
    (display "@run") (newline)
    (display "storel 1, $") (display inited-var) (newline)
    (print-nplm-dep-inits)
    (print-static-symbols (rev (cell-get SYMS)))
    (print-static-keywords (rev (cell-get KEYWORDS)))
    (print-static-sym-patches (rev (cell-get STATIC-SYM-PATCHES)))
    (print-module-roots-reg mod-id roots)
    (print-debug-desc-reg mod-id descs)
    (if (= (cell-get HAS-INIT) 7)
        (print-lines (rev (cell-get INIT-BUF)))
        0)
    (if has-steps
        (begin
          (display "call $")
          (display (function-symbol MODULE-RUNNER-NAME))
          (display "()")
          (newline))
        0)
    (display "ret 2") (newline)
    (display "}") (newline)))

(define (emit-module-ssa path nplm-out)
  (let* ((unit (expand-module-unit path))
         (key (car unit))
         (prefix (car (cdr unit)))
         (exports (car (cdr (cdr unit))))
         (expanded (car (cdr (cdr (cdr unit)))))
         (core (arity-specialize-program (lower-program expanded)))
         (mir (mir-verify-module! (mir-optimize-module (mir-lower-program key core))))
         (lowered (mir-module-to-core mir)))
    (direct-calls-analyze! lowered)
    (if nplm-out
        (let ((port (open-output-file nplm-out)))
          (nplm-write-interface key prefix
            (rev (cell-get NPLM-LOADED-DEPS))
            (rev (cell-get NATIVE-PACKAGES))
            exports lowered port)
          (close-port port))
        0)
    (cell-set! BACKEND-EXPORT-SET (npl_make_hash_table 3 #f #f 0))
    (mark-module-exports! exports)
    (mark-module-hidden-exports! (cell-get NPLM-HIDDEN-EXPORTS))
    (let* ((converted (control-module (reachable-forms lowered)))
           (has-steps (car converted))
           (forms (cdr converted)))
      (debug-reset!)
      (pass-register-globals forms)
      (pass-register-functions forms)
      (register-external-nplm-symbols!)
      (emit-all-forms forms)
      (dump-and-print-module key has-steps))))

(define (emit-nplm-only path port)
  (let* ((unit (expand-module-unit path))
         (key (car unit))
         (prefix (car (cdr unit)))
         (exports (car (cdr (cdr unit))))
         (expanded (car (cdr (cdr (cdr unit)))))
         (core (arity-specialize-program (lower-program expanded)))
         (mir (mir-verify-module! (mir-optimize-module (mir-lower-program key core))))
         (lowered (mir-module-to-core mir)))
    (direct-calls-analyze! lowered)
    (nplm-write-interface key prefix
      (rev (cell-get NPLM-LOADED-DEPS))
      (rev (cell-get NATIVE-PACKAGES))
      exports lowered port)))
