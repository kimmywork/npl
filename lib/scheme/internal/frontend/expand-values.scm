; let-values and define-values expansion (R7RS 4.2.2, 5.3.3), split from
; expand.scm: producers become call-with-values with a consumer lambda.

(define (values-producer-records bindings value-env macro-env)
  (if (null? bindings)
      ()
      (if (not (pair? bindings))
          (fatal "let-values bindings must be a proper list")
          (let ((binding (car bindings)))
            (if (not (pair? binding))
                (fatal "malformed let-values binding"))
            (if (not (= (raw-list-count binding 0) 2))
                (fatal "malformed let-values binding"))
            (let ((identifiers (car binding)))
              (bind-formals identifiers value-env)
              (let ((producer
                      (datum-symbol
                        (fresh-value-name
                          (datum-symbol "values_producer")))))
                (cons
                  (cons producer
                    (cons identifiers
                      (cons
                        (expand-expression
                          (car (cdr binding)) value-env macro-env)
                        ())))
                  (values-producer-records
                    (cdr bindings) value-env macro-env))))))))

(define (values-producer-bindings records)
  (if (null? records)
      ()
      (let ((record (car records)))
        (cons
          (cons (car record)
            (cons
              (cons (datum-symbol "lambda")
                    (cons () (cons (car (cdr (cdr record))) ())))
              ()))
          (values-producer-bindings (cdr records))))))

(define (values-consumer-chain records body value-env macro-env)
  (if (null? records)
      (expanded-body-expression
        (expand-body body value-env macro-env))
      (let ((record (car records)))
        (let ((bound
                (bind-formals (car (cdr record)) value-env)))
          (cons (datum-symbol "call-with-values")
            (cons (car record)
              (cons
                (cons (datum-symbol "lambda")
                  (cons (car bound)
                    (cons
                      (values-consumer-chain
                        (cdr records) body (cdr bound) macro-env)
                      ())))
                ())))))))

(define (expand-let-values form value-env macro-env)
  (if (null? (cdr form)) (fatal "let-values needs bindings"))
  (let ((body (cdr (cdr form))))
    (if (null? body) (fatal "let-values needs a body"))
    (let ((records
            (values-producer-records
              (car (cdr form)) value-env macro-env)))
      (if (null? records)
          (expanded-body-expression
            (expand-body body value-env macro-env))
          (cons (datum-symbol "let")
            (cons (values-producer-bindings records)
              (cons
                (values-consumer-chain
                  records body value-env macro-env)
                ())))))))

(define (values-pack-expression identifiers)
  (if (null? identifiers)
      (cons (datum-symbol "quote") (cons () ()))
      (cons (datum-symbol "cons")
        (cons (car identifiers)
          (cons (values-pack-expression (cdr identifiers)) ())))))

(define (define-values-forms identifiers rest)
  (if (null? identifiers)
      ()
      (cons
        (cons (datum-symbol "define")
          (cons (car identifiers)
            (cons
              (cons (datum-symbol "car") (cons rest ()))
              ())))
        (define-values-forms
          (cdr identifiers)
          (cons (datum-symbol "cdr") (cons rest ()))))))

;; (define-values formals expr) with dotted or single-identifier formals
;; (R7RS 5.3.3) binds the extra values as a list: the formals become proper
;; and the consumer packs its rest argument into the last variable.
(define (define-values-proper-formals formals)
  (if (pair? formals)
      (if (datum-symbol? formals)
          (cons formals ())
          (cons (car formals) (define-values-proper-formals (cdr formals))))
      (if (null? formals) () (cons formals ()))))

; The result is unexpanded source: a body or the top level splices the begin
; and expands its definitions once, binding the formals as definitions (an
; expanded initializer would be expanded again there). The formals are
; checked here.
(define (expand-define-values form value-env macro-env)
  (require-raw-arity form 2 "define-values")
  (let ((formals (car (cdr form))))
    (let ((identifiers (define-values-proper-formals formals)))
      (bind-identifiers identifiers value-env)
      (let ((packed
              (datum-symbol
                (fresh-value-name (datum-symbol "values_packed")))))
        (cons (datum-symbol "begin")
          (cons
            (cons (datum-symbol "define")
              (cons packed
                (cons
                  (cons (datum-symbol "call-with-values")
                    (cons (cons (datum-symbol "lambda")
                            (cons () (cons (car (cdr (cdr form))) ())))
                      (cons (cons (datum-symbol "lambda")
                              (cons formals
                                (cons (values-pack-expression identifiers)
                                      ())))
                            ())))
                  ())))
            (define-values-forms identifiers packed)))))))
