; Top-level sequences: predeclaring program and library definitions,
; splicing definition-producing macro output, and forward keyword cells.

(define (direct-defined-identifier form)
  (if (if (raw-form? form "define") #t (raw-form? form "define*"))
      (if (null? (cdr form))
          ()
          (let ((target (car (cdr form))))
            (if (datum-symbol? target)
                target
                (if (pair? target)
                    (if (datum-symbol? (car target)) (car target) ())
                    ()))))
      ()))

(define (direct-defined-identifiers form)
  (let ((single (direct-defined-identifier form)))
    (if (null? single)
        (if (raw-form? form "define-values")
            (begin
              (require-raw-arity form 2 "define-values")
              (define-values-proper-formals (car (cdr form))))
            (if (raw-form? form "define-c-struct")
                (if (if (pair? (cdr form))
                        (datum-symbol? (car (cdr form)))
                        #f)
                    (cons (car (cdr form)) ())
                    ())
                ()))
        (cons single ()))))

(define (predeclare-global-identifiers identifiers environment)
  (if (null? identifiers)
      environment
      (if (not (pair? identifiers))
          (fatal "definition names must be a proper list")
          (let ((identifier (car identifiers)))
            (if (not (datum-symbol? identifier))
                (fatal "definition name must be an identifier"))
            (predeclare-global-identifiers
              (cdr identifiers)
              (add-value-binding identifier
                                 (datum-symbol-name identifier)
                                 environment))))))

; All directly defined names of forms as one global layer (syntax.scm
; value-binding-layer): the compiler predeclares about a thousand globals,
; and an unbound name (a primitive) would otherwise scan them all.
(define (predeclare-globals forms environment)
  (value-binding-layer (defined-identifiers-of forms ()) environment))

(define (defined-identifiers-of forms acc)
  (if (null? forms)
      (rev acc)
      (defined-identifiers-of
        (cdr forms)
        (checked-identifiers-into
          (direct-defined-identifiers (car forms)) acc))))

(define (checked-identifiers-into identifiers acc)
  (if (null? identifiers)
      acc
      (if (not (pair? identifiers))
          (fatal "definition names must be a proper list")
          (begin
            (if (not (datum-symbol? (car identifiers)))
                (fatal "definition name must be an identifier"))
            (if (mangle-library-symbol? (datum-symbol-name (car identifiers)))
                (fatal (string-append "reserved identifier prefix npl__M: "
                                      (datum-symbol-name (car identifiers)))))
            (checked-identifiers-into (cdr identifiers)
                                      (cons (car identifiers) acc))))))

(define (expand-program forms)
  (cell-set! TRANSCRIPTION-ALIASES ())
  (cell-set! TRANSCRIPTION-MACRO-ALIASES ())
  (cell-set! EXPAND-REQUIRE-BOUND 0)
  (cell-set! SYNTAX-MARKS (new-mark-table))
  (cell-set! SYNTAX-NEXT-MARK 0)
  (cell-set! EXPAND-NEXT-VALUE 0)
  (native-package-reset!)
  (let ((environment (predeclare-globals forms ())))
    (car (expand-top-sequence
           forms environment
           (top-syntax-cells forms (expand-derived-syntax environment))
           ()))))

;; The macro environment of the derived syntax (derived.scm,
;; derived-match.scm). Its keywords are bound before any rule is parsed, so
;; a macro may use one defined after it.
(define (expand-derived-syntax value-env)
  (let ((derived (derived-syntax-forms)))
    (let ((result (expand-top-sequence
                    derived value-env (top-syntax-cells derived ()) ())))
      (if (not (null? (car result)))
          (fatal "derived syntax source emitted runtime forms"))
      (cdr result))))

(define (top-syntax-prebound keyword macro-env)
  (let ((found (lookup-macro-cell keyword macro-env)))
    (if (null? found)
        ()
        (if (eq? (cell-get found) UNINITIALIZED-SYNTAX) found ()))))

;; Keywords defined anywhere in a top-level sequence are visible to macros
;; expanded earlier in it (R7RS 5.4), as in bodies (prebind-body-syntax).
(define (top-syntax-cells forms macro-env)
  (if (null? forms)
      macro-env
      (top-syntax-cells
        (cdr forms)
        (if (if (raw-form? (car forms) "define-syntax")
                (datum-symbol? (car (cdr (car forms))))
                #f)
            (add-macro-binding (car (cdr (car forms)))
                               UNINITIALIZED-SYNTAX macro-env)
            macro-env))))

; result = (expanded-forms . final-macro-environment)
;; Whether form's head is the core keyword name (not shadowed by a
;; variable or a macro binding).
(define (head-is-core? form name value-env macro-env)
  (let ((head (car form)))
    (if (datum-symbol? head)
        (if (string=? (datum-symbol-name head) name)
            (if (head-value-bound? head value-env)
                #f
                (let ((transformer (lookup-macro-binding head macro-env)))
                  (if (null? transformer)
                      #t
                      (core-syntax-value? transformer))))
            #f)
        #f)))

(define (top-syntax-cells-unbound forms macro-env)
  (if (null? forms)
      macro-env
      (top-syntax-cells-unbound
        (cdr forms)
        (if (if (raw-form? (car forms) "define-syntax")
                (if (datum-symbol? (car (cdr (car forms))))
                    (null? (top-syntax-prebound (car (cdr (car forms)))
                                                macro-env))
                    #f)
                #f)
            (add-macro-binding (car (cdr (car forms)))
                               UNINITIALIZED-SYNTAX macro-env)
            macro-env))))

(define (expand-top-group forms value-env macro-env acc)
  (let ((prepared (prepare-fluid-definitions forms value-env macro-env)))
    (expand-top-sequence prepared
      (if (eq? prepared forms) value-env
          (fluid-bind-body prepared (predeclare-spliced-globals
            (begin-defined-value-list prepared ()) value-env)))
      macro-env acc)))

(define (expand-top-sequence forms value-env macro-env acc)
  (if (null? forms)
      (begin
        (cell-set! TOP-VALUE-ENVIRONMENT value-env)
        (cons (rev acc) macro-env))
      (let ((form (car forms)))
        ; Phase-1 definitions and expressions are evaluated while expanding.
        (if (if (raw-form? form "begin-for-syntax")
                (head-is-core? form "begin-for-syntax" value-env macro-env)
                #f)
            (begin
              (syntax-eval-phase-definitions (cdr form))
              (expand-top-sequence (cdr forms) value-env macro-env acc))
        (if (if (raw-form? form "for-syntax")
                (head-is-core? form "for-syntax" value-env macro-env)
                #f)
            (begin
              (syntax-eval-for-syntax (cdr form))
              (expand-top-sequence (cdr forms) value-env macro-env acc))
        ; A top-level begin splices its forms (R7RS 5.6.1), including
        ; syntax definitions, before any expansion.
        (if (if (raw-form? form "begin")
                (head-is-core? form "begin" value-env macro-env)
                #f)
           ; Keywords in the spliced forms are prebound only when the
           ; enclosing sequence did not prebind them already.
           (expand-top-sequence
             (append-forms (cdr form) (cdr forms))
             (predeclare-spliced-globals
               (begin-defined-value-list (cdr form) ()) value-env)
             (top-syntax-cells-unbound (cdr form) macro-env) acc)
        (if (native-package-declaration? form value-env macro-env)
            (begin
              (declare-native-package form)
              (expand-top-sequence (cdr forms) value-env macro-env acc))
        (if (c-primitive-declaration? form value-env macro-env)
            (expand-top-sequence
              (cdr forms) (declare-c-primitive form value-env) macro-env acc)
        (if (c-struct-declaration? form value-env macro-env)
            (expand-top-sequence
              (cons (c-struct-definition form) (cdr forms))
              value-env macro-env acc)
        (if (c-function-declaration? form value-env macro-env)
            (expand-top-sequence
              (cdr forms) (declare-c-function form value-env) macro-env acc)
        (if (raw-form? form "%fluid-bind")
            (expand-top-sequence
              (cdr forms) (fluid-bind-environment form value-env) macro-env acc)
        (if (raw-form? form "define-syntax")
            (begin
              (require-raw-arity form 2 "define-syntax")
              (let ((keyword (car (cdr form))))
                (if (not (datum-symbol? keyword))
                    (fatal "define-syntax needs an identifier"))
                ; A keyword prebound by top-syntax-cells (so earlier macros
                ; can refer to it) is filled in place; otherwise bind anew.
                (let ((prebound (top-syntax-prebound keyword macro-env)))
                  (let ((transformer-cell
                          (if (null? prebound)
                              (cell UNINITIALIZED-SYNTAX)
                              prebound)))
                    (let ((definition-macros
                            (if (null? prebound)
                                (add-macro-cell-binding
                                  keyword transformer-cell macro-env)
                                macro-env)))
                      (cell-set! transformer-cell
                        (parse-syntax-rules
                          (car (cdr (cdr form)))
                          value-env definition-macros))
                      (expand-top-sequence
                        (cdr forms) value-env definition-macros acc))))))
            (let ((expanded
                    (expand-expression form value-env macro-env)))
              (if (raw-form? expanded "define-syntax")
                  (expand-top-sequence
                    (cons expanded (cdr forms)) value-env macro-env acc)
                  (if (raw-form? expanded "begin")
                      ; Names a macro defines at top level become globals
                      ; like directly written definitions.
                      (expand-top-sequence
                        (append-forms (cdr expanded) (cdr forms))
                        (predeclare-spliced-globals
                          (begin-defined-value-list (cdr expanded) ()) value-env)
                        macro-env acc)
                      (expand-top-sequence
                        (cdr forms)
                        (predeclare-spliced-globals
                          (direct-defined-identifiers expanded) value-env)
                        macro-env
                        (cons expanded acc)))))))))))))))))

; Top-level names defined by spliced macro output: unbound ones become
; globals named like direct definitions (with the library prefix inside a
; library); names already predeclared keep their binding. The final value
; environment is published in TOP-VALUE-ENVIRONMENT (syntax.scm) for export
; resolution.

(define (predeclare-spliced-globals identifiers environment)
  (let ((result (predeclare-spliced-loop identifiers environment)))
    (cell-set! TOP-VALUE-ENVIRONMENT result)
    result))

; A marked identifier was introduced by a macro template. Give it a
; per-expansion emitted name so two expansions that both introduce `tmp` do
; not share or duplicate a top-level global. Identifiers supplied by the
; macro caller keep their mark and remain visible by their own name.
(define (spliced-global-name identifier)
  (let ((name (datum-symbol-name identifier))
        (prefix (cell-get TOP-DEFINITION-PREFIX))
        (mark (identifier-mark identifier)))
    (let ((base
            (if (> mark 0)
                (string-append name "__syntax__" (number->string mark))
                name)))
      (string-append prefix
        (if (= (string-length prefix) 0)
            base
            (sanitize base 0 ""))))))

(define (predeclare-spliced-loop identifiers environment)
  (if (null? identifiers)
      environment
      (let ((identifier (car identifiers)))
        (predeclare-spliced-loop
          (cdr identifiers)
          (if (> (string-length (lookup-value-binding identifier environment))
                 0)
              environment
              (add-value-binding identifier
                (spliced-global-name identifier)
                environment))))))
