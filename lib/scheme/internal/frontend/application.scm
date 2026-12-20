; Application/head expansion and fluid binding helpers.
;
; Split from expand.scm: operator-position expansion (including a fluid
; identifier whose cell holds the procedure) and the definition-sequence
; registration of a fluid identifier.  Included after expand.scm; the
; expander's global definitions are predeclared, so the call sites in
; expand.scm resolve here.

(define (expand-head-expression expression head value-env macro-env)
  (let ((transformer
          (if (head-value-bound? head value-env)
              ()
              (lookup-macro-binding head macro-env))))
    (if (if (not (null? transformer))
            (core-syntax-value? transformer)
            #f)
        (expand-keyword-or-application
          (let ((form (cons (datum-symbol (core-syntax-value-name transformer))
                            (cdr expression))))
            (if (cell-get PROFILE-MODE) (profile-copy-span! expression form) form))
          (core-syntax-value-name transformer)
          value-env macro-env)
        (if (not (null? transformer))
            (begin
              (if (if (string=? (datum-symbol-name head) "case")
                      (not (internal-case-use? expression))
                      #f)
                  (validate-case-use expression))
              (if (eq? transformer UNINITIALIZED-SYNTAX)
                  (fatal "syntax keyword used before its definition")
                  (if (procedural-transformer? transformer)
                      (expand-procedural-transcription
                        transformer expression value-env macro-env)
                      (expand-transcription
                        transformer
                        (transcribe-macro transformer
                          (if (cell-get PROFILE-MODE)
                              (profile-macro-use transformer expression value-env)
                              expression)
                          value-env)
                        value-env macro-env))))
            (if (head-value-bound? head value-env)
                (expand-application expression value-env macro-env)
                (expand-keyword-or-application
                  expression (datum-symbol-name head)
                  value-env macro-env))))))

(define (expand-pair-expression expression value-env macro-env)
  (let ((head (car expression)))
    (if (datum-symbol? head)
        (let ((head-binding (lookup-value-binding head value-env)))
          (if (fluid-value-binding? head-binding)
              ; Operator position: read the fluid cell and call its value.
              ; The head is already an emitted identifier, so expand only the
              ; operands; re-expanding the constructed call would look the
              ; emitted name up as a source identifier.
              (cons (cons (datum-symbol
                            (fluid-value-binding-parameter head-binding))
                          ())
                    (expand-expression-list (cdr expression)
                                            value-env macro-env))
              (expand-head-expression expression head value-env macro-env)))
        (expand-application expression value-env macro-env))))

; Recognize the declaration by its hygienic transformer, including renamed
; imports. Only expand definition templates here; initializers and procedure
; bodies still expand in their ordinary environments.
(define (fluid-definition-rules-all? rules)
  (if (null? rules) #t
      (let ((template (car (cdr (car rules)))))
        (and (raw-form? template "begin")
             (pair? (cdr template)) (pair? (cdr (cdr template)))
             (raw-form? (car (cdr template)) "define")
             (raw-form? (car (cdr (cdr template))) "%fluid-bind")
             (null? (cdr (cdr (cdr template))))
             (fluid-definition-rules-all? (cdr rules))))))

(define (fluid-definition-rules? rules)
  (and (pair? rules) (fluid-definition-rules-all? rules)))

(define (prepare-fluid-definitions forms value-env macro-env)
  (if (null? forms) ()
      (let* ((form (car forms))
             (rest (prepare-fluid-definitions (cdr forms) value-env macro-env))
             (transformer (if (and (pair? form) (datum-symbol? (car form)))
                              (lookup-macro-binding (car form) macro-env) ())))
        (cond
          ((and (syntax-transformer? transformer)
                (fluid-definition-rules? (transformer-rules transformer))
                (not (head-value-bound? (car form) value-env)))
           (append-forms (cdr (expand-expression form value-env macro-env)) rest))
          ((and (raw-form? form "begin")
                (head-is-core? form "begin" value-env macro-env))
           (let ((body (prepare-fluid-definitions (cdr form) value-env macro-env)))
             (if (eq? body (cdr form))
                 (if (eq? rest (cdr forms)) forms (cons form rest))
                 (append-forms body rest))))
          ((eq? rest (cdr forms)) forms)
          (else (cons form rest))))))

(define (expand-fluid-parameter form value-env)
  (require-raw-arity form 1 "%fluid-parameter")
  (let ((identifier (car (cdr form))))
    (if (not (datum-symbol? identifier))
        (fatal "fluid-parameter needs a fluid identifier"))
    (let ((binding (lookup-value-binding identifier value-env)))
      (if (not (fluid-value-binding? binding))
          (fatal "fluid-parameter: not a fluid")
          (datum-symbol (fluid-value-binding-parameter binding))))))

; A fluid definition's macro expansion emits (%fluid-bind fluid parameter)
; after defining the hidden parameter object.  The form produces no runtime
; code; it installs the hygienic fluid binding for the rest of the sequence.
(define (fluid-bind-environment form value-env)
  (require-raw-arity form 2 "%fluid-bind")
  (let ((fluid (car (cdr form)))
        (parameter (car (cdr (cdr form)))))
    (if (not (datum-symbol? fluid))
        (fatal "%fluid-bind needs a fluid identifier"))
    (if (not (datum-symbol? parameter))
        (fatal "%fluid-bind needs a parameter identifier"))
    (let ((binding (lookup-value-binding parameter value-env)))
      (if (= (string-length binding) 0)
          (fatal "%fluid-bind: parameter is unbound")
          (add-fluid-binding
            fluid
            (if (fluid-value-binding? binding)
                (fluid-value-binding-parameter binding)
                binding)
            value-env)))))
