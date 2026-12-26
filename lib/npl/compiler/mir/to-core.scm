; Lower verified, cp0-optimized NPL-MIR back to Core AST for the QBE backend.
;
; Two key reconstructions preserve full QBE & direct-calls.scm performance:
;   1. Structured value joins (mir-let-join j param jbody body where every exit
;      of body is mir-jump j val) reconstruct direct-style expressions without
;      allocating join closures, preserving direct-calls.scm verdicts and
;      control-simple-test? for nested (if (and ...) ...) expressions.
;   2. A LIFO stack of pending compiler temporaries (_mir_t_N / _mir_r_N)
;      re-associates ANF temps back into enclosing calls, primitives, ifs, and
;      multi-binding lets in strict right-to-left pop order, provably
;      preserving exact left-to-right evaluation order with zero extra `let`
;      frames or CPS continuation closures. Unused temps emit `begin` (216).

(define (mir-value-join-body? jid term)
  (cond
    ((mir-tagged? term MIR-JUMP-TAG) (string=? jid (mir-jump-id term)))
    ((mir-tagged? term MIR-LET-TAG)
     (mir-value-join-body? jid (mir-let-body term)))
    ((mir-tagged? term MIR-JOIN-TAG)
     (if (string=? jid (mir-join-id term))
         #f
         (if (mir-value-join-body? jid (mir-join-jbody term))
             (if (mir-value-join-body? jid (mir-join-body term))
                 #t
                 (mir-value-join-body? (mir-join-id term) (mir-join-body term)))
             #f)))
    ((mir-tagged? term MIR-IF-TAG)
     (if (mir-value-join-body? jid (mir-if-then term))
         (mir-value-join-body? jid (mir-if-else term))
         #f))
    ((mir-tagged? term MIR-LETREC-TAG)
     (mir-value-join-body? jid (mir-letrec-body term)))
    ((mir-tagged? term MIR-MARK-TAG)
     (mir-value-join-body? jid (mir-mark-body term)))
    ((mir-tagged? term MIR-SEQ-TAG)
     (mir-value-join-body? jid (mir-seq-next term)))
    (else #f)))

(define (mir-strip-jump jid term)
  (cond
    ((mir-tagged? term MIR-JUMP-TAG) (mir-return (mir-jump-arg term)))
    ((mir-tagged? term MIR-LET-TAG)
     (mir-let (mir-let-var term) (mir-let-rhs term)
       (mir-strip-jump jid (mir-let-body term))))
    ((mir-tagged? term MIR-JOIN-TAG)
     (if (mir-value-join-body? (mir-join-id term) (mir-join-body term))
         (mir-let-join (mir-join-id term) (mir-join-param term)
           (mir-strip-jump jid (mir-join-jbody term))
           (mir-join-body term))
         (mir-let-join (mir-join-id term) (mir-join-param term)
           (mir-strip-jump jid (mir-join-jbody term))
           (mir-strip-jump jid (mir-join-body term)))))
    ((mir-tagged? term MIR-IF-TAG)
     (mir-if (mir-if-test term)
       (mir-strip-jump jid (mir-if-then term))
       (mir-strip-jump jid (mir-if-else term))))
    ((mir-tagged? term MIR-LETREC-TAG)
     (mir-letrec (mir-letrec-kind term) (mir-letrec-bindings term)
       (mir-strip-jump jid (mir-letrec-body term))))
    ((mir-tagged? term MIR-MARK-TAG)
     (mir-with-mark (mir-mark-key term) (mir-mark-val term)
       (mir-strip-jump jid (mir-mark-body term))))
    ((mir-tagged? term MIR-SEQ-TAG)
     (mir-seq (mir-seq-simple term)
       (mir-strip-jump jid (mir-seq-next term))))
    (else term)))

; ---- LIFO pending-temp stack for order-preserving ANF re-association ----

(define (mir-temp-var? name)
  (if (mangle-has-prefix? name "_mir_t_")
      #t
      (mangle-has-prefix? name "_mir_r_")))

(define (mir-flush-env env core-expr)
  (if (null? env)
      core-expr
      (let ((entry (car env)))
        (mir-flush-env (cdr env)
          (cons 214
            (cons (cons (cons (cons 100 (car entry)) (cdr entry)) ())
                  (cons (cons core-expr ()) ())))))))

(define (mir-env-any-used? env term)
  (if (null? env)
      #f
      (if (mir-var-used-in-term? (car (car env)) term)
          #t
          (mir-env-any-used? (cdr env) term))))

(define (mir-pop-atom atom env)
  (if (null? env)
      (cons atom env)
      (if (mir-var-in-atom? (car (car env)) atom)
          (cons (cdr (car env)) (cdr env))
          (cons atom env))))

(define (mir-pop-atoms-rev rev-atoms env acc)
  (if (null? rev-atoms)
      (cons acc env)
      (let ((res (mir-pop-atom (car rev-atoms) env)))
        (mir-pop-atoms-rev (cdr rev-atoms) (cdr res)
                           (cons (car res) acc)))))

(define (mir-pop-atoms atoms env)
  (mir-pop-atoms-rev (rev atoms) env ()))

(define (mir-pop-simple s env)
  (cond
    ((mir-atom? s) (mir-pop-atom s env))
    ((mir-tagged? s MIR-PRIM-TAG)
     (let ((res (mir-pop-atoms (mir-prim-args s) env)))
       (cons (cons (cons 100 (mir-prim-op s)) (car res)) (cdr res))))
    ((mir-tagged? s MIR-LAMBDA-TAG)
     (cons (cons 212
             (cons (mir-lambda-params s)
                   (cons (cons (mir-term-to-core-env (mir-lambda-body s) ()) ())
                         ())))
           env))
    ((mir-tagged? s MIR-SET-TAG)
     (let ((res (mir-pop-atom (mir-set-val s) env)))
       (cons (cons 217 (cons (mir-set-sym s) (cons (car res) ())))
             (cdr res))))
    ((mir-tagged? s MIR-CALL-VAL-TAG)
     (let ((ares (mir-pop-atoms (mir-call-val-args s) env)))
       (let ((fres (mir-pop-atom (mir-call-val-fn s) (cdr ares))))
         (cons (cons (car fres) (car ares)) (cdr fres)))))
    (else (fatal "mir-to-core: invalid mir-simple"))))

(define (mir-bindings-to-core bs)
  (if (null? bs)
      ()
      (cons (cons (cons 100 (car (car bs)))
                  (mir-term-to-core-env (cdr (car bs)) ()))
            (mir-bindings-to-core (cdr bs)))))

; Collect consecutive user mir-let bindings whose RHS is an atom not
; referencing any earlier variable in the same batch so multi-binding `let`
; reconstructs directly into a single Core `let` (214).
(define (mir-collect-user-lets term names pairs)
  (if (mir-tagged? term MIR-LET-TAG)
      (let ((var (mir-let-var term))
            (rhs (mir-let-rhs term)))
        (if (if (not (mir-temp-var? var))
                (if (mir-atom? rhs)
                    (if (not (string-member? var names))
                        (if (sym-atom? rhs)
                            (not (string-member? (cdr rhs) names))
                            #t)
                        #f)
                    #f)
                #f)
            (mir-collect-user-lets (mir-let-body term)
              (cons var names)
              (cons (cons var rhs) pairs))
            (cons (rev pairs) term)))
      (cons (rev pairs) term)))

(define (mir-pop-let-pairs-rev rev-pairs env acc)
  (if (null? rev-pairs)
      (cons acc env)
      (let ((p (car rev-pairs)))
        (let ((res (mir-pop-atom (cdr p) env)))
          (mir-pop-let-pairs-rev (cdr rev-pairs) (cdr res)
            (cons (cons (cons 100 (car p)) (car res)) acc))))))

(define (mir-join-to-core-env jid param jbody body env)
  (if (mir-value-join-body? jid body)
      (if (mir-env-any-used? env body)
          (mir-flush-env env (mir-join-to-core-env jid param jbody body ()))
          (let ((val-expr (mir-term-to-core-env (mir-strip-jump jid body) ())))
            (if (if (mir-tagged? jbody MIR-RET-TAG)
                    (mir-var-in-atom? param (mir-return-atom jbody))
                    #f)
                (mir-flush-env env val-expr)
                (if (not (mir-var-used-in-term? param jbody))
                    (mir-flush-env env
                      (cons 216
                        (cons val-expr
                              (cons (mir-term-to-core-env jbody ()) ()))))
                    (mir-term-to-core-env jbody
                      (cons (cons param val-expr) env))))))
      (mir-flush-env env
        (cons 214
          (cons (cons (cons (cons 100 jid)
                            (cons 212
                              (cons (cons (cons 100 param) ())
                                    (cons (cons (mir-term-to-core-env jbody ()) ())
                                          ()))))
                      ())
                (cons (cons (mir-term-to-core-env body ()) ()) ()))))))

(define (mir-stack-alloc-simple? s)
  (if (mir-tagged? s MIR-PRIM-TAG)
      (let ((op (mir-prim-op s)))
        (cond
          ((string=? op "%stack-cons") #t)
          ((string=? op "%stack-vector") #t)
          ((string=? op "%stack-record") #t)
          (else #f)))
      #f))

(define (mir-count-var-atoms name atoms acc)
  (if (or (null? atoms) (>= acc 2))
      acc
      (mir-count-var-atoms name (cdr atoms)
        (if (mir-var-in-atom? name (car atoms)) (+ acc 1) acc))))

(define (mir-count-var-simple name s acc)
  (if (>= acc 2)
      acc
      (cond
        ((mir-atom? s) (if (mir-var-in-atom? name s) (+ acc 1) acc))
        ((mir-tagged? s MIR-PRIM-TAG) (mir-count-var-atoms name (mir-prim-args s) acc))
        ((mir-tagged? s MIR-LAMBDA-TAG)
         (if (mir-param-has? name (mir-lambda-params s))
             acc
             (mir-count-var-term name (mir-lambda-body s) acc)))
        ((mir-tagged? s MIR-SET-TAG)
         (let ((a1 (if (mir-var-in-atom? name (mir-set-sym s)) (+ acc 1) acc)))
           (if (mir-var-in-atom? name (mir-set-val s)) (+ a1 1) a1)))
        ((mir-tagged? s MIR-CALL-VAL-TAG)
         (let ((a1 (if (mir-var-in-atom? name (mir-call-val-fn s)) (+ acc 1) acc)))
           (mir-count-var-atoms name (mir-call-val-args s) a1)))
        (else acc))))

(define (mir-count-var-bindings name bs acc)
  (if (or (null? bs) (>= acc 2))
      acc
      (mir-count-var-bindings name (cdr bs)
        (mir-count-var-term name (cdr (car bs)) acc))))

(define (mir-count-var-term name term acc)
  (if (>= acc 2)
      acc
      (cond
        ((mir-tagged? term MIR-RET-TAG)
         (if (mir-var-in-atom? name (mir-return-atom term)) (+ acc 1) acc))
        ((mir-tagged? term MIR-JUMP-TAG)
         (if (mir-var-in-atom? name (mir-jump-arg term)) (+ acc 1) acc))
        ((mir-tagged? term MIR-LET-TAG)
         (let ((a1 (mir-count-var-simple name (mir-let-rhs term) acc)))
           (if (string=? name (mir-let-var term))
               a1
               (mir-count-var-term name (mir-let-body term) a1))))
        ((mir-tagged? term MIR-JOIN-TAG)
         (let ((a1 (if (string=? name (mir-join-param term))
                       acc
                       (mir-count-var-term name (mir-join-jbody term) acc))))
           (mir-count-var-term name (mir-join-body term) a1)))
        ((mir-tagged? term MIR-IF-TAG)
         (let* ((a1 (if (mir-var-in-atom? name (mir-if-test term)) (+ acc 1) acc))
                (a2 (mir-count-var-term name (mir-if-then term) a1)))
           (mir-count-var-term name (mir-if-else term) a2)))
        ((mir-tagged? term MIR-CALL-TAG)
         (let ((a1 (if (mir-var-in-atom? name (mir-call-fn term)) (+ acc 1) acc)))
           (mir-count-var-atoms name (mir-call-args term) a1)))
        ((mir-tagged? term MIR-LETREC-TAG)
         (if (assoc-string? name (mir-letrec-bindings term))
             acc
             (let ((a1 (mir-count-var-bindings name (mir-letrec-bindings term) acc)))
               (mir-count-var-term name (mir-letrec-body term) a1))))
        ((mir-tagged? term MIR-MARK-TAG)
         (let* ((a1 (if (mir-var-in-atom? name (mir-mark-key term)) (+ acc 1) acc))
                (a2 (if (mir-var-in-atom? name (mir-mark-val term)) (+ a1 1) a1)))
           (mir-count-var-term name (mir-mark-body term) a2)))
        ((mir-tagged? term MIR-SEQ-TAG)
         (let ((a1 (mir-count-var-simple name (mir-seq-simple term) acc)))
           (mir-count-var-term name (mir-seq-next term) a1)))
        (else acc))))

(define (mir-let-to-core-env term env)
  (let ((var (mir-let-var term))
        (raw-rhs (mir-let-rhs term))
        (body (mir-let-body term)))
    (if (if (mir-temp-var? var)
            (if (not (mir-stack-alloc-simple? raw-rhs))
                (<= (mir-count-var-term var body 0) 1)
                #f)
            #f)
        (let ((res (mir-pop-simple raw-rhs env)))
          (if (not (mir-var-used-in-term? var body))
              (mir-flush-env (cdr res)
                (cons 216
                  (cons (car res)
                        (cons (mir-term-to-core-env body ()) ()))))
              (mir-term-to-core-env body
                (cons (cons var (car res)) (cdr res)))))
        (if (and (mir-atom? raw-rhs) (not (mir-temp-var? var)))
            (let ((batch (mir-collect-user-lets term () ())))
              (let ((pres (mir-pop-let-pairs-rev (rev (car batch)) env ())))
                (mir-flush-env (cdr pres)
                  (cons 214
                    (cons (car pres)
                          (cons (cons (mir-term-to-core-env (cdr batch) ()) ())
                                ()))))))
            (let ((res (mir-pop-simple raw-rhs env)))
              (mir-flush-env (cdr res)
                (cons 214
                  (cons (cons (cons (cons 100 var) (car res)) ())
                        (cons (cons (mir-term-to-core-env body ()) ())
                              ())))))))))

(define (mir-term-to-core-env term env)
  (cond
    ((mir-tagged? term MIR-RET-TAG)
     (let ((res (mir-pop-atom (mir-return-atom term) env)))
       (mir-flush-env (cdr res) (car res))))
    ((mir-tagged? term MIR-LET-TAG)
     (mir-let-to-core-env term env))
    ((mir-tagged? term MIR-JOIN-TAG)
     (mir-join-to-core-env (mir-join-id term) (mir-join-param term)
                           (mir-join-jbody term) (mir-join-body term) env))
    ((mir-tagged? term MIR-JUMP-TAG)
     (let ((res (mir-pop-atom (mir-jump-arg term) env)))
       (mir-flush-env (cdr res)
         (cons (cons 100 (mir-jump-id term)) (cons (car res) ())))))
    ((mir-tagged? term MIR-IF-TAG)
     (let ((test (mir-if-test term))
           (then-t (mir-if-then term))
           (else-t (mir-if-else term)))
       (let ((can-pop (if (null? env)
                          #f
                          (if (mir-var-in-atom? (car (car env)) test)
                              (if (not (mir-var-used-in-term? (car (car env)) then-t))
                                  (not (mir-var-used-in-term? (car (car env)) else-t))
                                  #f)
                              #f))))
         (let ((core-test (if can-pop (cdr (car env)) test))
               (rem-env (if can-pop (cdr env) env)))
           (mir-flush-env rem-env
             (cons 213
               (cons core-test
                 (cons (mir-term-to-core-env then-t ())
                   (cons (mir-term-to-core-env else-t ()) ())))))))))
    ((mir-tagged? term MIR-CALL-TAG)
     (let ((ares (mir-pop-atoms (mir-call-args term) env)))
       (let ((fres (mir-pop-atom (mir-call-fn term) (cdr ares))))
         (mir-flush-env (cdr fres) (cons (car fres) (car ares))))))
    ((mir-tagged? term MIR-LETREC-TAG)
     (mir-flush-env env
       (cons (mir-letrec-kind term)
         (cons (mir-bindings-to-core (mir-letrec-bindings term))
               (cons (cons (mir-term-to-core-env (mir-letrec-body term) ()) ())
                     ())))))
    ((mir-tagged? term MIR-MARK-TAG)
     (let ((vres (mir-pop-atom (mir-mark-val term) env)))
       (let ((kres (mir-pop-atom (mir-mark-key term) (cdr vres))))
         (mir-flush-env (cdr kres)
           (cons 225
             (cons (car kres)
               (cons (car vres)
                 (cons (mir-term-to-core-env (mir-mark-body term) ()) ()))))))))
    ((mir-tagged? term MIR-SEQ-TAG)
     (let ((res (mir-pop-simple (mir-seq-simple term) env)))
       (mir-flush-env (cdr res)
         (cons 216
           (cons (car res)
                 (cons (mir-term-to-core-env (mir-seq-next term) ()) ()))))))
    (else (fatal "mir-to-core: invalid mir-term"))))

(define (mir-term-to-core term)
  (mir-term-to-core-env term ()))

(define (mir-fns-to-core fns)
  (if (null? fns)
      ()
      (let ((fn (car fns)))
        (cons
          (cons 211
            (cons (cons (cons 100 (mir-fn-name fn)) (mir-fn-params fn))
                  (cons (cons (mir-term-to-core (mir-fn-body fn)) ()) ())))
          (mir-fns-to-core (cdr fns))))))

(define (mir-inits-to-core inits)
  (if (null? inits)
      ()
      (let ((item (car inits)))
        (cons
          (if (mir-tagged? item MIR-INIT-GLOBAL-TAG)
              (cons 200
                (cons (cons 100 (car (cdr item)))
                      (cons (mir-term-to-core (car (cdr (cdr item)))) ())))
              (mir-term-to-core (car (cdr item))))
          (mir-inits-to-core (cdr inits))))))

(define (mir-module-to-core mod)
  (append (mir-fns-to-core (mir-module-functions mod))
               (mir-inits-to-core (mir-module-inits mod))))
