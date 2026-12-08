; Continuation-mark syntax expansion (T4-C).
;
; Split from expand.scm to keep the general expression walk under the source
; soft limit.  The mark forms keep their core form (225) through lowering so
; the CPS conversion can attach the mark to the expression's continuation
; frame.  Included after expand.scm; its definitions are predeclared.

; T4-C: continuation-mark syntax keeps its core form through lowering, where
; the CPS conversion can attach the mark to the expression's continuation
; frame.  Key and value are ordinary expressions; the body keeps its internal
; definition scope.
(define (expand-with-continuation-mark form value-env macro-env)
  (require-raw-arity form 3 "with-continuation-mark")
  (cons (car form)
    (cons (expand-expression (car (cdr form)) value-env macro-env)
      (cons (expand-expression (car (cdr (cdr form))) value-env macro-env)
        (cons (expand-expression (car (cdr (cdr (cdr form))))
                                 value-env macro-env)
              ())))))

(define (expand-with-continuation-marks form value-env macro-env)
  (if (not (pair-shape? (cdr form)))
      (fatal "with-continuation-marks needs mark bindings and a body"))
  (let ((bindings (car (cdr form)))
        (body (cdr (cdr form))))
    (if (null? body) (fatal "with-continuation-marks needs a body"))
    (cons (car form)
      (cons (expand-mark-bindings bindings value-env macro-env)
            (expand-body body value-env macro-env)))))

(define (expand-mark-bindings bindings value-env macro-env)
  (if (null? bindings)
      ()
      (begin
        (if (not (pair-shape? bindings))
            (fatal "with-continuation-marks bindings must be proper"))
        (let ((binding (car bindings)))
          (if (not (pair-shape? binding))
              (fatal "malformed continuation mark binding"))
          (if (not (= (raw-list-count binding 0) 2))
              (fatal "malformed continuation mark binding"))
          (cons
            (cons (expand-expression (car binding) value-env macro-env)
                  (cons (expand-expression (car (cdr binding))
                                           value-env macro-env)
                        ()))
            (expand-mark-bindings (cdr bindings) value-env macro-env))))))

