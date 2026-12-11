; Dominator Tag/Type Propagation over NPL-MIR (P2.2).
;
; Tracks immutable local variable types learned from literals, known
; constructors, and dominating `if` type-predicate guards (pair?, null?,
; boolean?, number?, string?, vector?, bytevector?, symbol?, char?,
; procedure?, and negated guards via `not`). Folds dominated predicates
; and eliminates statically dead `if` branches.

(define (mir-type-lookup name env)
  (cond
    ((null? env) #f)
    ((string=? name (car (car env))) (cdr (car env)))
    (else (mir-type-lookup name (cdr env)))))

(define (mir-penv-invalidate name penv)
  (if (null? penv)
      ()
      (let ((entry (car penv))
            (rest (mir-penv-invalidate name (cdr penv))))
        (let ((k (car entry))
              (v (cdr entry)))
          (if (string=? k name)
              rest
              (if (if v (string=? (cdr v) name) #f)
                  (cons (cons k #f) rest)
                  (cons entry rest)))))))

(define (mir-type-shadow-params params env)
  (cond
    ((null? params) env)
    ((sym-atom? params) (cons (cons (cdr params) #f) env))
    ((pair-shape? params)
     (mir-type-shadow-params (cdr params)
       (cons (cons (cdr (car params)) #f) env)))
    (else env)))

(define (mir-penv-shadow-params params penv)
  (cond
    ((null? params) penv)
    ((sym-atom? params)
     (cons (cons (cdr params) #f) (mir-penv-invalidate (cdr params) penv)))
    ((pair-shape? params)
     (let ((nm (cdr (car params))))
       (mir-penv-shadow-params (cdr params)
         (cons (cons nm #f) (mir-penv-invalidate nm penv)))))
    (else penv)))

(define (mir-type-shadow-bindings bs env)
  (if (null? bs)
      env
      (mir-type-shadow-bindings (cdr bs)
        (cons (cons (car (car bs)) #f) env))))

(define (mir-penv-shadow-bindings bs penv)
  (if (null? bs)
      penv
      (let ((nm (car (car bs))))
        (mir-penv-shadow-bindings (cdr bs)
          (cons (cons nm #f) (mir-penv-invalidate nm penv))))))

(define (mir-atom-type atom tenv)
  (cond
    ((number? atom) "number")
    ((null? atom) "null")
    ((mir-tagged? atom 108) "true")
    ((mir-tagged? atom 109) "false")
    ((mir-tagged? atom 101) "string")
    ((mir-tagged? atom 102) "char")
    ((mir-tagged? atom 103) "symbol")
    ((mir-tagged? atom 104) "bytevector")
    ((mir-tagged? atom 205) "vector")
    ((sym-atom? atom) (mir-type-lookup (cdr atom) tenv))
    (else #f)))

(define (mir-pred-target-type op)
  (cond
    ((string=? op "pair?") "pair")
    ((string=? op "null?") "null")
    ((string=? op "boolean?") "boolean")
    ((string=? op "number?") "number")
    ((string=? op "string?") "string")
    ((string=? op "symbol?") "symbol")
    ((string=? op "vector?") "vector")
    ((string=? op "bytevector?") "bytevector")
    ((string=? op "char?") "char")
    ((string=? op "procedure?") "procedure")
    (else #f)))

(define (mir-type-truthy? ty)
  (if (not ty)
      #f
      (if (string=? ty "false")
          #f
          (not (string=? ty "boolean")))))

(define (mir-type-matches-pred? ty target)
  (cond
    ((string=? target "boolean")
     (if (string=? ty "boolean") #t
         (if (string=? ty "true") #t (string=? ty "false"))))
    (else (string=? ty target))))

(define (mir-type-fold-prim op args tenv)
  (if (if (pair? args) (null? (cdr args)) #f)
      (let ((a (car args)))
        (let ((ty (mir-atom-type a tenv)))
          (if ty
              (cond
                ((string=? op "not")
                 (cond
                   ((string=? ty "false") (cons 108 ()))
                   ((mir-type-truthy? ty) (cons 109 ()))
                   (else (mir-prim op args))))
                (else
                 (let ((target (mir-pred-target-type op)))
                   (if target
                       (if (mir-type-matches-pred? ty target)
                           (cons 108 ())
                           (cons 109 ()))
                       (mir-prim op args)))))
              (mir-prim op args))))
      (mir-prim op args)))

(define (mir-prim-result-type op)
  (cond
    ((if (string=? op "cons") #t (string=? op "npl_cons")) "pair")
    ((if (string=? op "vector") #t (string=? op "make-vector")) "vector")
    ((string=? op "make-bytevector") "bytevector")
    ((if (string=? op "make-string") #t
         (if (string=? op "string-append") #t (string=? op "substring")))
     "string")
    ((mir-pred-target-type op) "boolean")
    ((cond ((string=? op "not") #t)
           ((string=? op "eq?") #t)
           ((string=? op "eqv?") #t)
           ((string=? op "=") #t)
           ((string=? op "<") #t)
           ((string=? op "<=") #t)
           ((string=? op ">") #t)
           ((string=? op ">=") #t)
           ((string=? op "string=?") #t)
           (else #f))
     "boolean")
    (else #f)))

(define (mir-simple-result-type s tenv)
  (cond
    ((mir-atom? s) (mir-atom-type s tenv))
    ((mir-tagged? s MIR-LAMBDA-TAG) "procedure")
    ((mir-tagged? s MIR-PRIM-TAG) (mir-prim-result-type (mir-prim-op s)))
    (else #f)))

(define (mir-types-simple s tenv penv)
  (cond
    ((mir-tagged? s MIR-PRIM-TAG)
     (mir-type-fold-prim (mir-prim-op s) (mir-prim-args s) tenv))
    ((mir-tagged? s MIR-LAMBDA-TAG)
     (let ((ps (mir-lambda-params s)))
       (mir-lambda ps
         (mir-types-term (mir-lambda-body s)
           (mir-type-shadow-params ps tenv)
           (mir-penv-shadow-params ps penv)))))
    (else s)))

(define (mir-types-bindings bs tenv penv)
  (if (null? bs)
      ()
      (cons (cons (car (car bs)) (mir-types-term (cdr (car bs)) tenv penv))
            (mir-types-bindings (cdr bs) tenv penv))))

(define (mir-record-pred-fact var rhs tenv penv)
  (if (mir-tagged? rhs MIR-PRIM-TAG)
      (let ((op (mir-prim-op rhs))
            (args (mir-prim-args rhs)))
        (if (if (pair? args) (if (null? (cdr args)) (sym-atom? (car args)) #f) #f)
            (let ((arg-name (cdr (car args))))
              (if (if (if (mir-pred-target-type op) #t (string=? op "not"))
                      (if (pair? (string-assoc arg-name tenv)) (not (mir-assigned? arg-name)) #f)
                      #f)
                  (cons (cons var (cons op arg-name)) penv)
                  (cons (cons var #f) (mir-penv-invalidate var penv))))
            (cons (cons var #f) penv)))
      (cons (cons var #f) penv)))

(define (mir-types-term term tenv penv)
  (cond
    ((mir-tagged? term MIR-LET-TAG)
     (let ((var (mir-let-var term))
           (rhs (mir-types-simple (mir-let-rhs term) tenv penv))
           (body (mir-let-body term)))
       (let ((mutable (mir-var-set-in-term? var body)))
         (let ((rhs-ty (if mutable #f (mir-simple-result-type rhs tenv))))
           (let ((next-tenv (cons (cons var rhs-ty) tenv))
                 (next-penv (if mutable
                                (cons (cons var #f) penv)
                                (mir-record-pred-fact var rhs tenv (mir-penv-invalidate var penv)))))
             (mir-let var rhs (mir-types-term body next-tenv next-penv)))))))
    ((mir-tagged? term MIR-JOIN-TAG)
     (let ((param (mir-join-param term)))
       (mir-let-join (mir-join-id term) param
         (mir-types-term (mir-join-jbody term)
           (cons (cons param #f) tenv)
           (cons (cons param #f) (mir-penv-invalidate param penv)))
         (mir-types-term (mir-join-body term) tenv penv))))
    ((mir-tagged? term MIR-IF-TAG)
     (let ((test (mir-if-test term))
           (then-t (mir-if-then term))
           (else-t (mir-if-else term)))
       (let ((tty (mir-atom-type test tenv)))
         (cond
           ((if tty (string=? tty "false") #f)
            (mir-types-term else-t tenv penv))
           ((mir-type-truthy? tty)
            (mir-types-term then-t tenv penv))
           (else
            (let ((fact (if (sym-atom? test)
                            (mir-type-lookup (cdr test) penv)
                            #f)))
              (let ((then-tenv
                      (if (if fact (mir-pred-target-type (car fact)) #f)
                          (cons (cons (cdr fact) (mir-pred-target-type (car fact)))
                                tenv)
                          tenv))
                    (else-tenv
                      (if (if fact (string=? (car fact) "not") #f)
                          (let ((inner (mir-type-lookup (cdr fact) penv)))
                            (if (if inner (mir-pred-target-type (car inner)) #f)
                                (cons (cons (cdr inner)
                                            (mir-pred-target-type (car inner)))
                                      tenv)
                                tenv))
                          tenv)))
                (mir-if test
                  (mir-types-term then-t then-tenv penv)
                  (mir-types-term else-t else-tenv penv)))))))))
    ((mir-tagged? term MIR-LETREC-TAG)
     (let ((bs (mir-letrec-bindings term)))
       (let ((inner-t (mir-type-shadow-bindings bs tenv))
             (inner-p (mir-penv-shadow-bindings bs penv)))
         (mir-letrec (mir-letrec-kind term)
           (mir-types-bindings bs inner-t inner-p)
           (mir-types-term (mir-letrec-body term) inner-t inner-p)))))
    ((mir-tagged? term MIR-MARK-TAG)
     (mir-with-mark (mir-mark-key term) (mir-mark-val term)
       (mir-types-term (mir-mark-body term) tenv penv)))
    ((mir-tagged? term MIR-SEQ-TAG)
     (mir-seq (mir-types-simple (mir-seq-simple term) tenv penv)
              (mir-types-term (mir-seq-next term) tenv penv)))
    (else term)))

(define (mir-types-fns fns)
  (if (null? fns)
      ()
      (let ((fn (car fns)))
        (let ((body (mir-types-term (mir-fn-body fn)
                      (mir-type-shadow-params (mir-fn-params fn) ()) ())))
          (cons (make-mir-fn (mir-fn-name fn) (mir-fn-params fn)
                             (mir-fn-vis fn) (mir-compute-effects body) body)
                (mir-types-fns (cdr fns)))))))

(define (mir-types-inits inits)
  (if (null? inits)
      ()
      (let ((item (car inits)))
        (cons
          (if (mir-tagged? item MIR-INIT-GLOBAL-TAG)
              (make-mir-init-global (car (cdr item))
                (mir-types-term (car (cdr (cdr item))) () ()))
              (make-mir-init-expr (mir-types-term (car (cdr item)) () ())))
          (mir-types-inits (cdr inits))))))

(define (mir-types-module mod)
  (make-mir-module
    (mir-module-id mod)
    (mir-module-kind mod)
    (mir-module-globals mod)
    (mir-types-fns (mir-module-functions mod))
    (mir-types-inits (mir-module-inits mod))))
