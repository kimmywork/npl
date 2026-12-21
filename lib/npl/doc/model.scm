(define (doc-form? datum head)
  (and (pair? datum) (eq? (car datum) head)))

(define (doc-call name formals)
  (doc-as-written (cons name formals)))

(define (doc-procedure formals)
  (lambda (name) (map (lambda (args) (doc-call name args)) formals)))

(define (doc-no-signature name) '())

;; Binding rows retain origin and the signature renderer separately, so a
;; public rename or imported prefix can be applied without rewriting types.
(define (doc-binding name kind signatures record item library)
  (and (symbol? name) (vector name kind signatures record item library)))

(define (doc-patterns transformer)
  (cond
    ((doc-form? transformer 'syntax-rules)
     (let ((tail (cdr transformer)))
       (if (pair? tail)
           (filter-map (lambda (clause) (and (pair? clause) (car clause)))
                       (if (symbol? (car tail)) (cddr tail) (cdr tail)))
           '())))
    ((or (doc-form? transformer 'lambda) (doc-form? transformer 'lambda*))
     (let ((body (cddr transformer)))
       (if (and (pair? body) (null? (cdr body)) (doc-form? (car body) 'syntax-case))
           (filter-map (lambda (clause) (and (pair? clause) (car clause)))
                       (cdddr (car body)))
           '())))
    (else '())))

(define (doc-literal-type value)
  (cond ((boolean? value) "boolean")
        ((string? value) "string")
        ((char? value) "character")
        ((bytevector? value) "bytevector")
        ((exact-integer? value) "exact integer")
        ((integer? value) "integer")
        ((number? value) "number")
        ((doc-form? value 'quote)
         (let ((datum (cadr value)))
           (cond ((symbol? datum) "symbol") ((list? datum) "list")
                 ((pair? datum) "pair") ((vector? datum) "vector")
                 (else (doc-literal-type datum)))))
        (else #f)))

(define (doc-definitions item library)
  (let* ((form (vector-ref item 0)) (kind (car form)))
    (define (binding name label signatures record)
      (doc-binding name label signatures record item library))
    (define (one name label signatures)
      (filter-map (lambda (entry) entry) (list (binding name label signatures #f))))
    (define (record-bindings)
      (let ((record (cadr form)) (constructor (caddr form))
            (predicate (cadddr form)) (fields (cddddr form)))
        (filter-map
          (lambda (entry) entry)
          (append
            (list
              (binding record "Record type" doc-no-signature record)
              (if (pair? constructor)
                  (binding (car constructor) "Record constructor"
                           (doc-procedure (list (cdr constructor))) record)
                  (binding constructor "Record constructor" doc-no-signature record))
              (binding predicate "Record predicate" (doc-procedure '((object))) record))
            (append-map
              (lambda (field)
                (if (and (pair? field) (pair? (cdr field)))
                    (cons (binding (cadr field) "Record accessor" (doc-procedure '((record))) record)
                          (if (pair? (cddr field))
                              (list (binding (caddr field) "Record mutator"
                                             (doc-procedure '((record value))) record))
                              '()))
                    '()))
              fields)))))
    (if (not (pair? (cdr form))) '()
        (let ((target (cadr form))
              (value (and (pair? (cddr form)) (caddr form))))
          (case kind
            ((define define* define-stream)
             (cond
               ((pair? target)
                (one (car target) (if (eq? kind 'define-stream) "Stream procedure" "Procedure")
                     (doc-procedure (list (cdr target)))))
               ((or (doc-form? value 'lambda) (doc-form? value 'lambda*))
                (one target "Procedure" (doc-procedure (list (cadr value)))))
               ((doc-form? value 'case-lambda)
                (one target "Procedure" (doc-procedure (map car (filter pair? (cdr value))))))
               ((and (pair? (cddr form)) (symbol? value))
                (one target 'alias value))
               (else
                (let ((type (and (pair? (cddr form)) (doc-literal-type value))))
                  (one target "Value" (if type (lambda (name)
                                                (list (string-append (doc-as-written name) " : " type)))
                                         doc-no-signature))))))
            ((define-values)
             (map (lambda (name) (binding name "Value" doc-no-signature #f)) (doc-names target)))
            ((define-syntax)
             (one target "Syntax"
                  (lambda (name)
                    (map (lambda (pattern)
                           (doc-as-written (if (pair? pattern) (cons name (cdr pattern)) pattern)))
                         (doc-patterns value)))))
            ((define-record-type)
             (if (>= (length form) 4) (record-bindings) '()))
            ((define-c-primitive)
             (if (pair? target)
                 (one (car target) "C primitive"
                      (lambda (name)
                        (list (string-append (doc-call name (cdr target)) " → "
                                             (doc-as-written value)))))
                 '()))
            ((define-c-function)
             (one target "C function"
                  (lambda (name)
                    (if (= (length form) 6)
                        (list (string-append (doc-call name (list-ref form 3)) " → "
                                             (doc-as-written (list-ref form 5))))
                        '()))))
            ((define-c-struct)
             (one target "C struct descriptor"
                  (lambda (name) (list (doc-call name (cdddr form))))))
            ((define-fluid define-thread-fluid define-fluidified)
             (one target "Fluid binding" doc-no-signature))
            ((match-define)
             (map (lambda (name) (binding name "Pattern binding" doc-no-signature #f))
                  (doc-names target)))
            (else '()))))))

(define (doc-primitive name)
  (let* ((text (symbol->string name))
         (row (primitive-row text)))
    (cond
      ((and row (member text doc-primitive-values))
       (doc-binding name "Runtime primitive"
         (lambda (public)
           (let* ((required (primitive-row-required row))
                  (optional (primitive-row-optional row))
                  (args (let loop ((i required) (out '()))
                          (if (= i 0) out
                              (loop (- i 1)
                                    (cons (string->symbol (string-append "arg" (number->string i)))
                                          out))))))
             (cond ((< optional 0) (list (doc-call public (append args 'rest))))
                   ((= optional 0) (list (doc-call public args)))
                   (else (let loop ((left optional) (sig args) (out (list (doc-call public args))))
                           (if (= left 0) (reverse out)
                               (let ((next (append sig
                                                    (list (string->symbol
                                                            (string-append "arg"
                                                              (number->string (+ 1 (length sig)))))))))
                                 (loop (- left 1) next (cons (doc-call public next) out)))))))))
         #f #f "(npl internal primitive)"))
      ((member text doc-primitive-values)
       (doc-binding name "Runtime primitive" doc-no-signature #f #f "(npl internal primitive)"))
      ((member text doc-primitive-syntax)
       (doc-binding name "Syntax" doc-no-signature #f #f "(npl internal primitive)"))
      (else #f))))

(define doc-primitive-values (map datum-symbol-name (library-primitive-value-names)))
(define doc-primitive-syntax (map datum-symbol-name (library-primitive-names PRIMITIVE-MACRO-SOURCE)))

(define doc-core-syntax
  '(quote quasiquote unquote unquote-splicing lambda define set! if begin
    let let* letrec letrec* let-syntax letrec-syntax let-values define-values
    syntax-rules syntax-case case-lambda))

;; Reverse an import set for just the requested name, then consult only
;; the target module's external exports. No macro expansion or evaluation.
(define (doc-import-target spec name)
  (and (pair? spec)
       (case (car spec)
         ((only)
          (and (memq name (cddr spec)) (doc-import-target (cadr spec) name)))
         ((except)
          (and (not (memq name (cddr spec))) (doc-import-target (cadr spec) name)))
         ((rename)
          (let ((entry (find (lambda (entry) (eq? (cadr entry) name)) (cddr spec))))
            (cond (entry (doc-import-target (cadr spec) (car entry)))
                  ((assq name (cddr spec)) #f)
                  (else (doc-import-target (cadr spec) name)))))
         ((prefix)
          (let* ((prefix (symbol->string (caddr spec))) (text (symbol->string name)))
            (and (string-prefix? prefix text)
                 (doc-import-target (cadr spec)
                   (string->symbol (substring text (string-length prefix) (string-length text)))))))
         (else (let ((key (doc-key spec))) (and key (cons key name)))))))

(define (doc-simple-rule form)
  (and (doc-form? form 'define-syntax)
       (= (length form) 3)
       (let ((transformer (caddr form)))
         (and (doc-form? transformer 'syntax-rules)
              (= (length transformer) 3)
              (null? (cadr transformer))
              (let ((clause (caddr transformer)))
                (and (list? clause) (= (length clause) 2)
                     (let ((pattern (car clause)))
                       (and (list? pattern) (pair? pattern)
                            (every (lambda (name)
                                     (and (symbol? name) (not (memq name '(_ ...)))))
                                   (cdr pattern))
                            (= (length (cdr pattern)) (length (doc-unique (cdr pattern) eq?)))
                            clause))))))))

;; Read definition headers from a single fixed-arity syntax-rules template.
;; Do not invoke the expander, traverse bodies, or assume anything about
;; hygienic bindings introduced by the template rather than its arguments.
(define (doc-template-definitions rule call item library)
  (let ((variables (cdar rule)) (arguments (cdr call)))
    (if (or (not (list? arguments)) (not (= (length variables) (length arguments)))) '()
        (let ((bindings (map cons variables arguments)))
          (define (subst header)
            (cond ((pair? header) (cons (subst (car header)) (subst (cdr header))))
                  ((symbol? header) (let ((entry (assq header bindings)))
                                      (if entry (cdr entry) header)))
                  (else header)))
          (define (value-outline expr)
            (cond
              ((or (doc-form? expr 'lambda) (doc-form? expr 'lambda*))
               (list (car expr) (subst (cadr expr))))
              ((doc-form? expr 'case-lambda)
               (cons 'case-lambda (map (lambda (clause) (list (subst (car clause)))) (cdr expr))))
              (else #f)))
          (define (walk form)
            (if (not (and (list? form) (pair? form))) '()
                (case (car form)
                  ((begin) (append-map walk (cdr form)))
                  ((define define* define-stream)
                   (cond ((not (pair? (cdr form))) '())
                         ((pair? (cadr form)) (list (list (car form) (subst (cadr form)))))
                         (else
                          (let ((header (list (car form) (subst (cadr form))))
                                (value (and (pair? (cddr form)) (value-outline (caddr form)))))
                            (list (if value (append header (list value)) header))))))
                  ((define-values)
                   (if (pair? (cdr form)) (list (list 'define-values (subst (cadr form)))) '()))
                  ((define-record-type define-c-primitive define-c-function define-c-struct)
                   (list (cons (car form) (subst (cdr form)))))
                  (else '()))))
          (filter
            (lambda (binding) (memq (vector-ref binding 0) arguments))
            (append-map (lambda (form)
                          (doc-definitions
                            (vector form (vector-ref item 1) (vector-ref item 2)
                                    (vector-ref item 3) (vector-ref item 4) (vector-ref item 5))
                            library))
                        (walk (cadr rule))))))))

(define (doc-local-index library)
  (let ((table (make-hash-table eq?)) (rules (make-hash-table eq?))
        (key (vector-ref library 0)))
    (for-each
      (lambda (item)
        (let* ((form (vector-ref item 0))
               (rule (hash-table-ref/default rules (car form) #f)))
          (when (doc-form? form 'define-syntax)
            (hash-table-set! rules (cadr form)
              (and (null? (vector-ref item 4)) (doc-simple-rule form))))
          (for-each (lambda (binding)
                      (let ((name (vector-ref binding 0)))
                        (hash-table-set! table name
                          (cons binding (hash-table-ref/default table name '())))))
                    (if rule (doc-template-definitions rule form item key)
                        (doc-definitions item key)))))
      (vector-ref library 4))
    table))

(define (doc-unique items same?)
  (let loop ((rest items) (seen '()))
    (cond ((null? rest) (reverse seen))
          ((find (lambda (item) (same? item (car rest))) seen) (loop (cdr rest) seen))
          (else (loop (cdr rest) (cons (car rest) seen))))))

;; A resolved row is a binding followed by its alias definitions (if any).
(define (doc-resolve context lib name seen)
  (let* ((key (vector-ref lib 0)) (mark (cons key name)))
    (if (member mark seen) '()
        (let* ((next (cons mark seen))
               (local (hash-table-ref/default ((vector-ref context 1) lib) name '()))
               (imports
                 (lambda ()
                   (append-map
                     (lambda (item)
                       (let ((form (vector-ref item 0)))
                         (if (doc-form? form 'import)
                             (append-map
                               (lambda (spec)
                                 (let ((target (doc-import-target spec name)))
                                   (cond
                                     ((not target) '())
                                     ((string=? (car target) "npl/internal/primitive")
                                      (let ((binding (doc-primitive (cdr target))))
                                        (if binding (list (list binding item)) '())))
                                     (else
                                      (let ((other ((vector-ref context 0) (car target) lib)))
                                        (if other
                                            (append-map
                                              (lambda (entry)
                                                (if (eq? (car entry) (cdr target))
                                                    (map (lambda (row)
                                                           (append row (list (caddr entry) item)))
                                                         (doc-resolve context other (cadr entry) next))
                                                    '()))
                                              (vector-ref other 5))
                                            '()))))))
                               (cdr form))
                             '())))
                     (vector-ref lib 4)))))
          (cond
            ((pair? local)
             (append-map
               (lambda (binding)
                 (if (eq? (vector-ref binding 1) 'alias)
                     (let ((targets (doc-resolve context lib (vector-ref binding 2) next)))
                       (if (null? targets)
                           (list (list (vector (vector-ref binding 0) "Value alias"
                                              doc-no-signature #f (vector-ref binding 4) key)))
                           (map (lambda (row) (cons (car row) (cons (vector-ref binding 4) (cdr row))))
                                targets)))
                     (list (list binding))))
               (reverse local)))
            (else
             (let ((found (imports)))
               (if (and (null? found) (string=? key "scheme/base") (memq name doc-core-syntax))
                   (list (list (doc-binding name "Core syntax" doc-no-signature #f #f key)))
                   found))))))))
