; Hygienic expansion and lexical alpha-renaming before core lowering.

(define EXPAND-NEXT-VALUE (cell 0))
(define EXPAND-REQUIRE-BOUND (cell 0))

(define (fresh-value-name identifier)
  (cell-set! EXPAND-NEXT-VALUE (+ 1 (cell-get EXPAND-NEXT-VALUE)))
  (record-display-name
    (string-append "_npl_h_"
      (string-append (number->string (cell-get EXPAND-NEXT-VALUE))
        (string-append "_" (sanitize (datum-symbol-name identifier) 0 ""))))
    (datum-symbol-name identifier)))

(define (resolve-identifier identifier environment)
  (let ((binding (lookup-value-binding identifier environment)))
    (if (= (string-length binding) 0)
        (if (= (cell-get EXPAND-REQUIRE-BOUND) 2)
            (fatal
              (string-append
                "unbound identifier: " (datum-symbol-name identifier)))
            identifier)
        (datum-symbol binding))))

(define (head-value-bound? identifier environment)
  (> (string-length (lookup-value-binding identifier environment)) 0))

(define (expand-expression expression value-env macro-env)
  (cond
    ((not (cell-get PROFILE-MODE)) (expand-expression-inner expression value-env macro-env))
    ((profile-expanded? expression) expression)
    (else
     (let ((wrapper (profile-wrapper expression)))
       (if wrapper
           (profile-expanded (wrapper (expand-expression (car (cdr expression)) value-env macro-env)))
           (profile-line expression (expand-expression-inner expression value-env macro-env)))))))

(define (expand-expression-inner expression value-env macro-env)
  (cond
    ((datum-symbol? expression)
     (let ((binding (lookup-value-binding expression value-env)))
       (if (fluid-value-binding? binding)
           (cons
             (datum-symbol (fluid-value-binding-parameter binding))
             ())
           (resolve-identifier expression value-env))))
    ((datum-keyword? expression) expression)
    ((datum-string? expression) expression)
    ((datum-char? expression) expression)
    ((datum-bytevector? expression) expression)
    ((datum-true? expression) expression)
    ((datum-false? expression) expression)
    ((datum-vector? expression) expression)
    ((pair? expression)
     (expand-pair-expression expression value-env macro-env))
    (else expression)))

(define (definition-form? form)
  (if (if (raw-form? form "define") #t (raw-form? form "define*"))
      #t
      (if (raw-form? form "define-values")
          #t
          (if (raw-form? form "define-syntax")
              #t
              (raw-form? form "%fluid-bind")))))

(define (definition-begin? form)
  (if (not (raw-form? form "begin"))
      #f
      (begin-contains-definition? (cdr form))))

(define (begin-contains-definition? forms)
  (if (null? forms)
      #f
      (if (definition-form? (car forms))
          #t
          (if (definition-begin? (car forms))
              #t
              (begin-contains-definition? (cdr forms))))))

; A (begin (define ...)) is a body prefix, not an expression.  Splice it
; before the initial prebind/install passes so syntax definitions inside it
; are visible to earlier procedure definitions (R7RS 5.3.2); the late
; expansion-time splice in expand-body-sequence cannot help those.
(define (flatten-body-begins body)
  (if (null? body)
      ()
      (let ((form (car body)))
        (if (definition-begin? form)
            (flatten-body-begins (append-forms (cdr form) (cdr body)))
            (cons form (flatten-body-begins (cdr body)))))))

; Definition-producing output (define-syntax, define-values, or begin
; containing definitions) is returned unexpanded so the enclosing body or top
; level can splice it; define-values is wrapped in a begin for that. Its
; template identifiers carry this transcription's mark; rewrite the free
; ones (not defined by the output itself) to the binding they denote at the
; macro definition site, so they resolve correctly wherever the forms land.
(define (expand-transcribed-output output mark definition-env
                                  definition-macro-env value-env macro-env)
  (if (if (raw-form? output "define-syntax")
          #t
          (if (raw-form? output "define-values")
              #t
              (if (raw-form? output "define")
                  #t
                  (definition-begin? output))))
      (let ((resolved
              (resolve-marked-free
                output mark definition-env definition-macro-env
                (begin-defined-identifiers output ()))))
        (if (if (raw-form? output "define-values")
                #t
                (raw-form? output "define"))
            (cons (datum-symbol "begin") (cons resolved ()))
            resolved))
      (expand-expression
        output
        (alias-value-environment definition-env mark value-env)
        (alias-macro-environment definition-macro-env mark macro-env))))

(define (expand-transcription transformer transcription value-env macro-env)
  (expand-transcribed-output
    (car transcription) (cdr transcription)
    (transformer-definition-env transformer)
    (transformer-definition-macro-env transformer)
    value-env macro-env))

(define (expand-procedural-transcription transformer use value-env macro-env)
  (let ((transcription
          (eval-procedural-transformer transformer use value-env)))
    (expand-transcribed-output
      (car transcription) (cdr transcription)
      (procedural-transformer-definition-env transformer)
      (procedural-transformer-definition-macro-env transformer)
      value-env macro-env)))

(define (case-datum-seen? datum seen)
  (if (null? seen)
      #f
      (if (syntax-equal? datum (car seen))
          #t
          (case-datum-seen? datum (cdr seen)))))

(define (validate-case-datums datums seen)
  (if (null? datums)
      seen
      (if (not (pair? datums))
          (fatal "case datum list must be proper")
          (let ((datum (car datums)))
            (if (case-datum-seen? datum seen)
                (fatal "duplicate case datum"))
            (validate-case-datums (cdr datums) (cons datum seen))))))

(define (validate-case-clauses clauses seen)
  (if (null? clauses)
      seen
      (if (not (pair? clauses))
          (fatal "case clauses must be proper")
          (let ((clause (car clauses)))
            (if (not (pair? clause))
                (fatal "malformed case clause"))
            (let ((head (car clause)))
              (if (if (datum-symbol? head)
                      (string=? (datum-symbol-name head) "else")
                      #f)
                  (validate-case-clauses (cdr clauses) seen)
                  (validate-case-clauses
                    (cdr clauses)
                    (validate-case-datums head seen))))))))

(define (internal-case-use? expression)
  (if (null? (cdr expression))
      #f
      (let ((head (car expression)))
        (let ((argument (car (cdr expression))))
          (if (datum-symbol? argument)
              (if (string=? (datum-symbol-name argument) "_case")
                  (= (identifier-mark argument) (identifier-mark head))
                  #f)
              #f)))))

(define (validate-case-use expression)
  (if (not (internal-case-use? expression))
      (if (not (null? (cdr expression)))
          (validate-case-clauses (cdr (cdr expression)) ()))))

(define (expand-keyword-or-application form name value-env macro-env)
  (cond
    ((string=? name "quote") form)
    ((string=? name "quasiquote")
     (expand-quasiquote-form form value-env macro-env))
    ((string=? name "lambda") (expand-lambda form value-env macro-env))
    ((string=? name "lambda*") (expand-lambda-star form value-env macro-env))
    ((string=? name "define") (expand-define form value-env macro-env))
    ((string=? name "define*") (expand-define-star form value-env macro-env))
    ((string=? name "if") (expand-if form value-env macro-env))
    ((string=? name "begin")
     (cons (car form)
           (expand-expression-list (cdr form) value-env macro-env)))
    ((string=? name "let")
     (expand-binding-form form 1 value-env macro-env))
    ((string=? name "let*")
     (expand-binding-form form 2 value-env macro-env))
    ((string=? name "letrec")
     (expand-binding-form form 3 value-env macro-env))
    ((string=? name "letrec*")
     (expand-binding-form form 4 value-env macro-env))
    ((string=? name "let-syntax")
     (expand-local-syntax form #f value-env macro-env))
    ((string=? name "letrec-syntax")
     (expand-local-syntax form #t value-env macro-env))
    ((string=? name "let-values")
     (expand-let-values form value-env macro-env))
    ((string=? name "define-values")
     (expand-define-values form value-env macro-env))
    ((string=? name "%record-index") (expand-record-index form))
    ((string=? name "%record-make")
     (expand-record-make form value-env macro-env))
    ((string=? name "%match-length") (expand-match-length form))
    ((string=? name "%match-literal")
     (expand-match-literal form value-env macro-env))
    ((if (string=? name "%match-identifier?")
         #t
         (if (string=? name "%match-member?")
             #t
             (string=? name "%match-ellipsis?")))
     (expand-match-choice form value-env macro-env))
    ((string=? name "cond-expand")
     (expand-expression
       (library-expand-cond-expression form) value-env macro-env))
    ((string=? name "set!") (expand-set form value-env macro-env))
    ((string=? name "with-continuation-mark")
     (expand-with-continuation-mark form value-env macro-env))
    ((string=? name "with-continuation-marks")
     (expand-with-continuation-marks form value-env macro-env))
    ((string=? name "%set!") (expand-set form value-env macro-env))
    ((string=? name "%fluid-parameter")
     (expand-fluid-parameter form value-env))
    ((string=? name "%fluid-bind")
     (fatal "%fluid-bind is a definition form"))
    ((string=? name "syntax-error") (expand-syntax-error form))
    ((string=? name "%c-call") (expand-c-call form value-env macro-env))
    ((string=? name "%c-procedure") (expand-c-procedure form))
    ((string=? name "%library-definitions") (expand-library-definitions form))
    ((string=? name "define-c-primitive")
     (fatal "define-c-primitive is valid at top level only"))
    ((string=? name "define-c-function")
     (fatal "define-c-function is valid at top level only"))
    ((string=? name "define-syntax")
     (fatal "define-syntax is not valid in expression position"))
    ((string=? name "syntax-rules")
     (fatal "syntax-rules is not valid in expression position"))
    (else
     (if (> (cell-get EXPAND-REQUIRE-BOUND) 0)
         (fatal (string-append "unbound identifier: " name))
         (expand-application form value-env macro-env)))))

(define (expand-expression-list expressions value-env macro-env)
  (if (null? expressions)
      ()
      (if (pair? expressions)
          (cons (expand-expression (car expressions) value-env macro-env)
                (expand-expression-list (cdr expressions)
                                        value-env macro-env))
          (begin
            (display "nplc: improper expression tail: " (current-error-port))
            (display expressions (current-error-port))
            (newline (current-error-port))
            (fatal "expression list must be proper")))))

(define (expand-application form value-env macro-env)
  (expand-expression-list form value-env macro-env))

(define (bind-identifiers identifiers environment)
  (if (null? identifiers)
      (cons () environment)
      (if (not (pair? identifiers))
          (fatal "identifier list must be proper")
          (let ((identifier (car identifiers)))
            (if (not (datum-symbol? identifier))
                (fatal "binding name must be an identifier"))
            (let ((emitted (fresh-value-name identifier)))
              (let ((rest
                      (bind-identifiers
                        (cdr identifiers)
                        (add-value-binding identifier emitted environment))))
                (cons (cons (datum-symbol emitted) (car rest))
                      (cdr rest))))))))

(define (prepend-identifiers-reversed identifiers acc)
  (if (null? identifiers)
      acc
      (if (not (pair? identifiers))
          (fatal "definition names must be a proper list")
          (prepend-identifiers-reversed
            (cdr identifiers) (cons (car identifiers) acc)))))

(define (bind-formals formals environment)
  (if (null? formals)
      (cons () environment)
      (if (datum-symbol? formals)
          (let ((emitted (fresh-value-name formals)))
            (cons (datum-symbol emitted)
                  (add-value-binding formals emitted environment)))
          (if (not (pair? formals))
              (fatal "malformed procedure formals")
              (let ((identifier (car formals)))
                (if (not (datum-symbol? identifier))
                    (fatal "formal name must be an identifier"))
                (let ((emitted (fresh-value-name identifier)))
                  (let ((rest
                          (bind-formals
                            (cdr formals)
                            (add-value-binding
                              identifier emitted environment))))
                    (cons (cons (datum-symbol emitted) (car rest))
                          (cdr rest)))))))))

(define (body-defined-identifiers body acc)
  (if (null? body)
      (rev acc)
      (let ((form (car body)))
        (if (or (raw-form? form "define-syntax") (raw-form? form "%fluid-bind"))
            (body-defined-identifiers (cdr body) acc)
            (if (definition-begin? form)
                (body-defined-identifiers
                  (append-forms (cdr form) (cdr body)) acc)
                (let ((identifiers (direct-defined-identifiers form)))
                  (if (null? identifiers)
                      (rev acc)
                      (body-defined-identifiers
                        (cdr body)
                        (prepend-identifiers-reversed identifiers acc)))))))))

(define (bind-body-definitions body environment)
  (bind-identifiers (body-defined-identifiers body ()) environment))

; A definition-producing macro (a fluid definition, for example) can appear
; before later internal definitions.  The first prebinding pass stops at the
; macro use because it is not yet a raw definition form; after splicing the
; macro output, bind the still-unbound names from the remaining definitions
; without replacing names the enclosing body already bound.

(define (bind-unbound-identifiers identifiers environment prebound)
  (if (null? identifiers)
      environment
      (let ((identifier (car identifiers)))
        (if (identifier-member? identifier prebound)
            (bind-unbound-identifiers (cdr identifiers) environment prebound)
            (let ((emitted (fresh-value-name identifier)))
              (bind-unbound-identifiers
                (cdr identifiers)
                (add-value-binding identifier emitted environment)
                (cons identifier prebound)))))))

(define (bind-body-definitions-unbound body environment prebound)
  (bind-unbound-identifiers (body-defined-identifiers body ())
                            environment prebound))

(define (syntax-definition-keyword form)
  (if (raw-form? form "define-syntax")
      (begin
        (require-raw-arity form 2 "define-syntax")
        (let ((keyword (car (cdr form))))
          (if (datum-symbol? keyword)
              keyword
              (fatal "define-syntax needs an identifier"))))
      ()))

(define (identifier-name-seen? identifier identifiers)
  (if (null? identifiers)
      #f
      (if (string=? (datum-symbol-name identifier)
                    (datum-symbol-name (car identifiers)))
          #t
          (identifier-name-seen? identifier (cdr identifiers)))))

(define (prebind-body-syntax body macro-env seen)
  (if (null? body)
      macro-env
      (let ((form (car body)))
        (if (raw-form? form "define-syntax")
            (let ((keyword (syntax-definition-keyword form)))
              (if (identifier-name-seen? keyword seen)
                  (fatal "duplicate internal syntax keyword"))
              (prebind-body-syntax
                (cdr body)
                (add-macro-binding keyword UNINITIALIZED-SYNTAX macro-env)
                (cons keyword seen)))
            (if (raw-form? form "%fluid-bind")
                (prebind-body-syntax (cdr body) macro-env seen)
                (if (if (raw-form? form "define")
                        #t
                        (raw-form? form "define-values"))
                    (prebind-body-syntax (cdr body) macro-env seen)
                    macro-env))))))

(define (procedure-definition? form)
  (let ((target (car (cdr form))))
    (if (datum-symbol? target)
        #f
        (pair? target))))

(define (fluid-bind-body body environment)
  (if (null? body)
      environment
      (let ((form (car body)))
        (fluid-bind-body
          (cdr body)
          (if (raw-form? form "%fluid-bind")
              (fluid-bind-environment form environment)
              environment)))))

(define (expand-body-sequence body value-env macro-env all-macros prebound)
  (if (null? body)
      ()
      (let ((form (car body)))
        (if (raw-form? form "%fluid-bind")
            (expand-body-sequence
              (cdr body)
              (fluid-bind-environment form value-env)
              macro-env all-macros prebound)
        (if (raw-form? form "define-syntax")
            (let ((keyword (syntax-definition-keyword form)))
              (let ((binding-cell (lookup-macro-cell keyword macro-env)))
                (if (null? binding-cell)
                    (let ((transformer
                            (parse-syntax-rules
                              (car (cdr (cdr form)))
                              value-env macro-env)))
                      (expand-body-sequence
                        (cdr body) value-env
                        (add-macro-binding keyword transformer macro-env)
                        all-macros prebound))
                    (begin
                      (cell-set! binding-cell
                        (parse-syntax-rules
                          (car (cdr (cdr form))) value-env macro-env))
                      (expand-body-sequence
                        (cdr body) value-env macro-env all-macros prebound)))))
            (if (raw-form? form "define")
                (cons
                  (if (procedure-definition? form)
                      (expand-define form value-env all-macros)
                      (expand-define form value-env macro-env))
                  (expand-body-sequence
                    (cdr body) value-env macro-env all-macros prebound))
                (if (definition-begin? form)
                    (let ((spliced (append-forms (cdr form) (cdr body))))
                      (expand-body-sequence
                        spliced value-env
                        (prebind-body-syntax spliced macro-env ())
                        (install-body-syntax spliced value-env all-macros)
                        prebound))
                (let ((expanded
                        (expand-expression form value-env macro-env)))
                  (if (raw-form? expanded "define-syntax")
                      (expand-body-sequence
                        (cons expanded (cdr body)) value-env macro-env
                        (install-body-syntax
                          (cons expanded (cdr body)) value-env all-macros)
                        prebound)
                  (if (definition-begin? expanded)
                      (let ((spliced
                              (append-forms (cdr expanded) (cdr body))))
                        (let ((base-env
                                (cdr (bind-identifiers
                                       (begin-defined-value-list
                                         (cdr expanded) ())
                                       value-env))))
                          (let ((fluid-value-env
                                  (fluid-bind-body spliced base-env)))
                            (let* ((spliced-values
                                     (bind-body-definitions-unbound
                                       (cdr body) fluid-value-env prebound))
                                   (spliced-macros
                                     (prebind-body-syntax
                                       spliced macro-env ()))
                                   (spliced-all
                                     (install-body-syntax
                                       spliced spliced-values all-macros)))
                              (expand-body-sequence
                                spliced spliced-values spliced-macros
                                spliced-all
                                (append-forms
                                  prebound
                                  (body-defined-identifiers (cdr body) ())))))))
                      (if (raw-form? expanded "define")
                          (cons expanded
                                (expand-body-sequence
                                  (cdr body) value-env macro-env
                                  all-macros prebound))
                          (cons expanded
                                (expand-expression-list
                                  (cdr body) value-env macro-env)))))))))))))

; Syntax definitions are visible to the whole body (R7RS 5.3.2), but a
; transformer used in an earlier lambda body must already be parsed, not just
; prebound to UNINITIALIZED-SYNTAX. Parse all direct syntax definitions before
; expanding any expression.
(define (install-body-syntax body value-env macro-env)
  (if (null? body)
      macro-env
      (let ((form (car body)))
        (if (raw-form? form "define-syntax")
            (let ((keyword (syntax-definition-keyword form)))
              (let ((transformer
                      (parse-syntax-rules (car (cdr (cdr form)))
                                          value-env macro-env)))
                (install-body-syntax
                  (cdr body) value-env
                  (add-macro-binding keyword transformer macro-env))))
            (install-body-syntax (cdr body) value-env macro-env)))))

(define (expand-body body value-env macro-env)
  (let* ((flat (flatten-body-begins body))
         (bound (bind-body-definitions flat value-env))
         (body-macros (prebind-body-syntax flat macro-env ()))
         (prepared (prepare-fluid-definitions flat (cdr bound) body-macros))
         ; prepare-fluid-definitions can emit fresh (begin (define ...)) forms
         ; from fluid definitions; flatten those too before installing syntax.
         (forms (flatten-body-begins prepared))
         (values (if (eq? prepared flat) (cdr bound)
                     (fluid-bind-body forms
                       (cdr (bind-body-definitions forms value-env)))))
         (macros (if (eq? prepared flat) body-macros
                     (prebind-body-syntax forms macro-env ())))
         (installed (install-body-syntax forms values macros)))
    (expand-body-sequence forms values macros installed
                          (body-defined-identifiers forms ()))))

(define (expand-lambda form value-env macro-env)
  (if (null? (cdr form)) (fatal "lambda needs parameters"))
  (let ((bound (bind-formals (car (cdr form)) value-env)))
    (cons (car form)
      (cons (car bound)
        (expand-body (cdr (cdr form)) (cdr bound) macro-env)))))

(define (defined-target-identifier target)
  (if (datum-symbol? target)
      target
      (if (pair? target)
          (if (datum-symbol? (car target)) (car target) ())
          ())))

(define (rename-defined-target target environment)
  (if (datum-symbol? target)
      (resolve-identifier target environment)
      (if (pair? target)
          (cons (resolve-identifier (car target) environment)
                (cdr target))
          target)))

(define (expand-define form value-env macro-env)
  (if (null? (cdr form)) (fatal "define needs a target"))
  (let ((target (car (cdr form))))
    (let ((rest (cdr (cdr form))))
      (if (datum-symbol? target)
          (cons (car form)
            (cons (resolve-identifier target value-env)
                  (expand-expression-list rest value-env macro-env)))
          (if (pair? target)
              (let ((bound (bind-formals (cdr target) value-env)))
                (cons (car form)
                  (cons
                    (cons (resolve-identifier (car target) value-env)
                          (car bound))
                    (expand-body rest (cdr bound) macro-env))))
              (fatal "bad define target"))))))

(define (expand-if form value-env macro-env)
  (if (and (cell-get PROFILE-MODE) (profile-span form) (pair? (cdr form)))
      (profile-mark-predicate! (car (cdr form))))
  (let ((expanded (cons (car form)
                       (expand-expression-list (cdr form) value-env macro-env))))
    (if (cell-get PROFILE-MODE) (profile-decision form expanded) expanded)))

(define (expand-set form value-env macro-env)
  (require-raw-arity form 2 "set!")
  (let ((identifier (car (cdr form))))
    (if (not (datum-symbol? identifier))
        (fatal "set! needs an identifier"))
    (let ((binding (lookup-value-binding identifier value-env)))
      (if (fluid-value-binding? binding)
          ; Set a fluid by invoking its parameter object with the value.
          ; Build the application directly: the parameter name is emitted,
          ; not a source identifier to resolve again.
          (cons (datum-symbol (fluid-value-binding-parameter binding))
                (cons (expand-expression (car (cdr (cdr form)))
                                         value-env macro-env)
                      ()))
          (cons (datum-symbol "set!")
            (cons (resolve-identifier identifier value-env)
              (cons (expand-expression (car (cdr (cdr form)))
                                       value-env macro-env)
                    ())))))))

; (%fluid-parameter fluid) resolves a fluid identifier to its hidden
; parameter object.  It is the shared expansion boundary used by fluid-let;
; there is no evaluator-side lookup by name.
(define (binding-identifiers bindings)
  (if (null? bindings)
      ()
      (if (not (pair? bindings))
          (fatal "bindings must be a proper list")
          (let ((binding (car bindings)))
            (if (if (not (pair? binding))
                    #t
                    (not (datum-symbol? (car binding))))
                (fatal "malformed binding"))
            (cons (car binding)
                  (binding-identifiers (cdr bindings)))))))

(define (expand-bound-bindings bindings names init-env body-env macro-env)
  (if (null? bindings)
      ()
      (let ((binding (car bindings)))
        (cons
          (cons (car names)
            (cons (expand-expression (car (cdr binding))
                                     init-env macro-env)
                  ()))
          (expand-bound-bindings (cdr bindings) (cdr names)
                                 init-env body-env macro-env)))))

(define (expand-let-star-bindings bindings environment macro-env)
  (if (null? bindings)
      (cons () environment)
      (let ((binding (car bindings)))
        (if (if (not (pair? binding))
                #t
                (not (datum-symbol? (car binding))))
            (fatal "malformed binding"))
        (let ((identifier (car binding)))
          (let ((emitted (fresh-value-name identifier)))
            (let ((expanded-init
                    (expand-expression (car (cdr binding))
                                       environment macro-env)))
              (let ((next-env
                      (add-value-binding identifier emitted environment)))
                (let ((rest
                        (expand-let-star-bindings
                          (cdr bindings) next-env macro-env)))
                  (cons
                    (cons
                      (cons (datum-symbol emitted)
                            (cons expanded-init ()))
                      (car rest))
                    (cdr rest))))))))))

; kind: 1 let, 2 let*, 3 letrec, 4 letrec*
(define (expand-binding-form form kind value-env macro-env)
  (if (null? (cdr form)) (fatal "binding form needs bindings"))
  (if (if (= kind 1) (datum-symbol? (car (cdr form))) #f)
      (expand-named-let form value-env macro-env)
      (expand-ordinary-binding-form form kind value-env macro-env)))

; R7RS 4.2.4: (let name ((var init) ...) body ...) is
; ((letrec ((name (lambda (var ...) body ...))) name) init ...).
; The result is already expanded; the inits see the outer environment only.
(define (expand-named-let form value-env macro-env)
  (let ((name (car (cdr form))))
    (if (null? (cdr (cdr form))) (fatal "named let needs bindings"))
    (let ((bindings (checked-raw-bindings (car (cdr (cdr form))))))
      (let ((body (cdr (cdr (cdr form)))))
        (if (null? body) (fatal "binding form needs a body"))
        (let ((bound (bind-identifiers (cons name ()) value-env)))
          (let ((emitted (car (car bound))))
            (let ((procedure
                    (expand-lambda
                      (cons (datum-symbol "lambda")
                            (cons (binding-identifiers bindings) body))
                      (cdr bound) macro-env)))
              (cons
                (cons (datum-symbol "letrec")
                  (cons (cons (cons emitted (cons procedure ())) ())
                        (cons emitted ())))
                (expand-expression-list
                  (named-let-inits bindings) value-env macro-env)))))))))

(define (named-let-inits bindings)
  (if (null? bindings)
      ()
      (cons (car (cdr (car bindings)))
            (named-let-inits (cdr bindings)))))

(define (expand-ordinary-binding-form form kind value-env macro-env)
  (let ((bindings (checked-raw-bindings (car (cdr form)))))
    (let ((body (cdr (cdr form))))
      (if (= kind 2)
          (let ((expanded
                  (expand-let-star-bindings bindings value-env macro-env)))
            (cons (car form)
              (cons (car expanded)
                    (expand-body body (cdr expanded) macro-env))))
          (let ((bound
                  (bind-identifiers
                    (binding-identifiers bindings) value-env)))
            (let ((body-env (cdr bound)))
              (let ((init-env (if (= kind 1) value-env body-env)))
                (cons (car form)
                  (cons
                    (expand-bound-bindings bindings (car bound)
                                            init-env body-env macro-env)
                    (expand-body body body-env macro-env))))))))))

(define (local-syntax-binding-keyword binding)
  (if (not (pair? binding)) (fatal "malformed syntax binding"))
  (if (not (= (raw-list-count binding 0) 2))
      (fatal "malformed syntax binding"))
  (let ((keyword (car binding)))
    (if (datum-symbol? keyword)
        keyword
        (fatal "syntax binding needs an identifier"))))

(define (prebind-local-syntax bindings macro-env seen)
  (if (null? bindings)
      macro-env
      (if (not (pair? bindings))
          (fatal "syntax bindings must be a proper list")
          (let ((keyword
                  (local-syntax-binding-keyword (car bindings))))
            (if (identifier-name-seen? keyword seen)
                (fatal "duplicate local syntax keyword"))
            (prebind-local-syntax
              (cdr bindings)
              (add-macro-binding keyword UNINITIALIZED-SYNTAX macro-env)
              (cons keyword seen))))))

(define (fill-local-syntax bindings value-env definition-macro-env body-macro-env)
  (if (null? bindings)
      body-macro-env
      (let ((binding (car bindings)))
        (let ((keyword (local-syntax-binding-keyword binding)))
          (let ((transformer
                  (parse-syntax-rules
                    (car (cdr binding)) value-env definition-macro-env)))
            (let ((binding-cell
                    (lookup-macro-cell keyword body-macro-env)))
              (if (null? binding-cell)
                  (fatal "local syntax binding is missing"))
              (cell-set! binding-cell transformer)
              (fill-local-syntax (cdr bindings) value-env
                                 definition-macro-env body-macro-env)))))))

(define (expand-let-syntax-nonrecursive bindings value-env macro-env acc seen)
  (if (null? bindings)
      acc
      (if (not (pair? bindings))
          (fatal "syntax bindings must be a proper list")
          (let ((binding (car bindings)))
            (let ((keyword (local-syntax-binding-keyword binding)))
              (if (identifier-name-seen? keyword seen)
                  (fatal "duplicate local syntax keyword"))
              (let ((transformer
                      (parse-syntax-rules
                        (car (cdr binding)) value-env macro-env)))
                (expand-let-syntax-nonrecursive
                  (cdr bindings) value-env macro-env
                  (add-macro-binding keyword transformer acc)
                  (cons keyword seen))))))))

(define (expanded-body-expression body)
  (if (null? body)
      (fatal "syntax binding form needs a body")
      (if (null? (cdr body))
          (car body)
          (cons (datum-symbol "begin") body))))

(define (expand-local-syntax form recursive value-env macro-env)
  (if (null? (cdr form)) (fatal "syntax binding form needs bindings"))
  (let ((bindings (car (cdr form))))
    (let ((body (cdr (cdr form))))
      (if recursive
          (let ((body-macros
                  (prebind-local-syntax bindings macro-env ())))
            (fill-local-syntax bindings value-env body-macros body-macros)
            (expanded-body-expression
              (expand-body body value-env body-macros)))
          (let ((body-macros
                  (expand-let-syntax-nonrecursive
                    bindings value-env macro-env macro-env ())))
            (expanded-body-expression
              (expand-body body value-env body-macros)))))))

(define (expand-quasiquote-form form value-env macro-env)
  (require-raw-arity form 1 "quasiquote")
  (cons (car form)
    (cons (expand-quasiquote (car (cdr form)) 1 value-env macro-env) ())))

(define (expand-quasiquote value depth value-env macro-env)
  (cond
    ((raw-form? value "quasiquote")
     (cons (car value)
       (cons (expand-quasiquote (raw-single-argument value "quasiquote")
                                (+ depth 1) value-env macro-env)
             ())))
    ((raw-form? value "unquote")
     (cons (car value)
       (cons
         (if (= depth 1)
             (expand-expression (raw-single-argument value "unquote")
                                value-env macro-env)
             (expand-quasiquote (raw-single-argument value "unquote")
                                (- depth 1) value-env macro-env))
         ())))
    ((raw-form? value "unquote-splicing")
     (cons (car value)
       (cons
         (if (= depth 1)
             (expand-expression
               (raw-single-argument value "unquote-splicing")
               value-env macro-env)
             (expand-quasiquote
               (raw-single-argument value "unquote-splicing")
               (- depth 1) value-env macro-env))
         ())))
    ((datum-vector? value)
     (datum-vector
       (expand-quasiquote-vector-items (datum-vector-items value) depth
                                       value-env macro-env)))
    ((datum-symbol? value) value)
    ((datum-keyword? value) value)
    ((datum-string? value) value)
    ((datum-char? value) value)
    ((datum-bytevector? value) value)
    ((datum-true? value) value)
    ((datum-false? value) value)
    ((pair? value)
     (expand-quasiquote-list value depth value-env macro-env))
    (else value)))

; Vectors have no dotted tail: every element is a separate element.
(define (expand-quasiquote-vector-items values depth value-env macro-env)
  (if (null? values)
      ()
      (if (pair? values)
          (cons (expand-quasiquote (car values) depth value-env macro-env)
                (expand-quasiquote-vector-items
                  (cdr values) depth value-env macro-env))
          (fatal "vector quasiquote elements must be a proper list"))))

(define (expand-quasiquote-list values depth value-env macro-env)
  (if (null? values)
      ()
      (if (pair? values)
          ; `(a . ,b) reads as the proper list (a unquote b).  The cdr that
          ; starts with unquote is the dotted-tail case, not two elements.
          (if (raw-form? values "unquote")
              (expand-quasiquote values depth value-env macro-env)
              (if (raw-form? values "unquote-splicing")
                  (fatal "unquote-splicing in dotted tail")
                  (cons (expand-quasiquote (car values) depth
                                           value-env macro-env)
                        (expand-quasiquote-list (cdr values) depth
                                                value-env macro-env))))
          (expand-quasiquote values depth value-env macro-env))))

(define (expand-syntax-error form)
  (if (null? (cdr form))
      (fatal "syntax-error needs a message"))
  (let ((message (car (cdr form))))
    (if (datum-string? message)
        (fatal (datum-string-text message))
        (fatal "syntax-error message must be a string"))))
