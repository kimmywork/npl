; Wave 4 Phase B extended escape optimizations over NPL-MIR:
;   1. Non-escaping known-call closure elimination (single-use local lambda
;      beta-reduction: eliminates closure allocation and indirect npl_apply).
;   2. Fresh-object write-barrier elision within a basic block (when no GC
;      safepoint/allocation intervenes between allocation and mutation).

; ---- 1. Single-use non-escaping local lambda beta-reduction ----

; Count how many times `var` appears in `term`, returning -1 if it ever
; escapes (appears anywhere other than as the callee of a matching-arity
; mir-call or mir-call-val, or inside a nested lambda/letrec).
(define (mir-beta-merge-count a b)
  (if (or (< a 0) (< b 0)) -1 (+ a b)))

(define (mir-beta-count-simple var arity s)
  (cond
    ((mir-atom? s) (if (mir-var-in-atom? var s) -1 0))
    ((mir-tagged? s MIR-PRIM-TAG)
     (if (mir-var-in-atoms? var (mir-prim-args s)) -1 0))
    ((mir-tagged? s MIR-LAMBDA-TAG)
     (if (mir-param-has? var (mir-lambda-params s))
         0
         (if (mir-var-used-in-term? var (mir-lambda-body s)) -1 0)))
    ((mir-tagged? s MIR-SET-TAG)
     (if (or (mir-var-in-atom? var (mir-set-sym s))
             (mir-var-in-atom? var (mir-set-val s)))
         -1
         0))
    ((mir-tagged? s MIR-CALL-VAL-TAG)
     (if (mir-var-in-atoms? var (mir-call-val-args s))
         -1
         (if (mir-var-in-atom? var (mir-call-val-fn s))
             (if (= (length (mir-call-val-args s)) arity) 1 -1)
             0)))
    (else -1)))

(define (mir-beta-count-term var arity term)
  (cond
    ((mir-tagged? term MIR-RET-TAG)
     (if (mir-var-in-atom? var (mir-return-atom term)) -1 0))
    ((mir-tagged? term MIR-JUMP-TAG)
     (if (mir-var-in-atom? var (mir-jump-arg term)) -1 0))
    ((mir-tagged? term MIR-LET-TAG)
     (let ((c1 (mir-beta-count-simple var arity (mir-let-rhs term))))
       (if (< c1 0)
           -1
           (if (string=? var (mir-let-var term))
               c1
               (mir-beta-merge-count c1
                 (mir-beta-count-term var arity (mir-let-body term)))))))
    ((mir-tagged? term MIR-JOIN-TAG)
     (let ((c1 (if (string=? var (mir-join-param term))
                   0
                   (mir-beta-count-term var arity (mir-join-jbody term)))))
       (mir-beta-merge-count c1
         (mir-beta-count-term var arity (mir-join-body term)))))
    ((mir-tagged? term MIR-IF-TAG)
     (if (mir-var-in-atom? var (mir-if-test term))
         -1
         (mir-beta-merge-count
           (mir-beta-count-term var arity (mir-if-then term))
           (mir-beta-count-term var arity (mir-if-else term)))))
    ((mir-tagged? term MIR-CALL-TAG)
     (if (mir-var-in-atoms? var (mir-call-args term))
         -1
         (if (mir-var-in-atom? var (mir-call-fn term))
             (if (= (length (mir-call-args term)) arity) 1 -1)
             0)))
    ((mir-tagged? term MIR-LETREC-TAG)
     (if (mir-var-used-in-term? var term) -1 0))
    ((mir-tagged? term MIR-MARK-TAG)
     (if (or (mir-var-in-atom? var (mir-mark-key term))
             (mir-var-in-atom? var (mir-mark-val term)))
         -1
         (mir-beta-count-term var arity (mir-mark-body term))))
    ((mir-tagged? term MIR-SEQ-TAG)
     (mir-beta-merge-count
       (mir-beta-count-simple var arity (mir-seq-simple term))
       (mir-beta-count-term var arity (mir-seq-next term))))
    (else -1)))

; Redirect every tail (mir-return a) in `lbody` to (mir-jump jid a).
(define (mir-beta-redirect-returns jid term)
  (cond
    ((mir-tagged? term MIR-RET-TAG) (mir-jump jid (mir-return-atom term)))
    ((mir-tagged? term MIR-LET-TAG)
     (mir-let (mir-let-var term) (mir-let-rhs term)
       (mir-beta-redirect-returns jid (mir-let-body term))))
    ((mir-tagged? term MIR-JOIN-TAG)
     (mir-let-join (mir-join-id term) (mir-join-param term)
       (mir-beta-redirect-returns jid (mir-join-jbody term))
       (mir-beta-redirect-returns jid (mir-join-body term))))
    ((mir-tagged? term MIR-IF-TAG)
     (mir-if (mir-if-test term)
       (mir-beta-redirect-returns jid (mir-if-then term))
       (mir-beta-redirect-returns jid (mir-if-else term))))
    ((mir-tagged? term MIR-LETREC-TAG)
     (mir-letrec (mir-letrec-kind term) (mir-letrec-bindings term)
       (mir-beta-redirect-returns jid (mir-letrec-body term))))
    ((mir-tagged? term MIR-MARK-TAG)
     (mir-with-mark (mir-mark-key term) (mir-mark-val term)
       (mir-beta-redirect-returns jid (mir-mark-body term))))
    ((mir-tagged? term MIR-SEQ-TAG)
     (mir-seq (mir-seq-simple term)
       (mir-beta-redirect-returns jid (mir-seq-next term))))
    ((mir-tagged? term MIR-CALL-TAG)
     (let ((t (mir-fresh-var "_mir_bt_")))
       (mir-let t (mir-call-val (mir-call-fn term) (mir-call-args term))
         (mir-jump jid (cons 100 t)))))
    (else term)))

(define (mir-beta-bind-params params args body)
  (if (null? params)
      body
      (mir-let (cdr (car params)) (car args)
        (mir-beta-bind-params (cdr params) (cdr args) body))))

; Inline the single call to `var` in `term`.
(define (mir-beta-inline-call var params lbody term)
  (cond
    ((mir-tagged? term MIR-CALL-TAG)
     (if (mir-var-in-atom? var (mir-call-fn term))
         (mir-beta-bind-params params (mir-call-args term) lbody)
         term))
    ((mir-tagged? term MIR-LET-TAG)
     (let ((lvar (mir-let-var term))
           (rhs (mir-let-rhs term))
           (body (mir-let-body term)))
       (if (and (mir-tagged? rhs MIR-CALL-VAL-TAG)
                (mir-var-in-atom? var (mir-call-val-fn rhs)))
           (let ((jid (mir-fresh-join)))
             (mir-let-join jid lvar body
               (mir-beta-bind-params params (mir-call-val-args rhs)
                 (mir-beta-redirect-returns jid lbody))))
           (mir-let lvar rhs
             (if (string=? var lvar)
                 body
                 (mir-beta-inline-call var params lbody body))))))
    ((mir-tagged? term MIR-JOIN-TAG)
     (let ((param (mir-join-param term)))
       (mir-let-join (mir-join-id term) param
         (if (string=? var param)
             (mir-join-jbody term)
             (mir-beta-inline-call var params lbody (mir-join-jbody term)))
         (mir-beta-inline-call var params lbody (mir-join-body term)))))
    ((mir-tagged? term MIR-IF-TAG)
     (mir-if (mir-if-test term)
       (mir-beta-inline-call var params lbody (mir-if-then term))
       (mir-beta-inline-call var params lbody (mir-if-else term))))
    ((mir-tagged? term MIR-MARK-TAG)
     (mir-with-mark (mir-mark-key term) (mir-mark-val term)
       (mir-beta-inline-call var params lbody (mir-mark-body term))))
    ((mir-tagged? term MIR-SEQ-TAG)
     (let ((s (mir-seq-simple term)) (next (mir-seq-next term)))
       (if (and (mir-tagged? s MIR-CALL-VAL-TAG)
                (mir-var-in-atom? var (mir-call-val-fn s)))
           (let ((jid (mir-fresh-join)) (ign (mir-fresh-var "_mir_bi_")))
             (mir-let-join jid ign next
               (mir-beta-bind-params params (mir-call-val-args s)
                 (mir-beta-redirect-returns jid lbody))))
           (mir-seq s (mir-beta-inline-call var params lbody next)))))
    (else term)))

; ---- 2. Fresh-object write-barrier elision ----

(define (mir-fresh-alloc-kind s)
  (if (mir-tagged? s MIR-PRIM-TAG)
      (let ((op (mir-prim-op s)))
        (cond
          ((or (string=? op "cons") (string=? op "npl_cons")) 'pair)
          ((or (string=? op "vector") (string=? op "make-vector")) 'vector)
          (else #f)))
      #f))

(define (mir-simple-may-gc? s)
  (let ((eff (mir-simple-effects s)))
    (or (mir-eff-may-alloc? eff) (mir-eff-may-safepoint? eff))))

(define (mir-elide-wb-simple s fresh)
  (if (and (cell-get MIR-STACK-OPS-ACTIVE) (mir-tagged? s MIR-PRIM-TAG))
      (let ((op (mir-prim-op s)) (args (mir-prim-args s)))
        (cond
          ((and (string=? op "%unsafe-vector-set!")
                (pair? args) (sym-atom? (car args))
                (eq? (string-assoc-value (cdr (car args)) fresh) 'vector))
           (mir-prim "%unsafe-vector-set-nobarrier!" args))
          ((and (string=? op "set-car!")
                (pair? args) (sym-atom? (car args))
                (eq? (string-assoc-value (cdr (car args)) fresh) 'pair))
           (mir-prim "%unsafe-set-car-nobarrier!" args))
          ((and (string=? op "set-cdr!")
                (pair? args) (sym-atom? (car args))
                (eq? (string-assoc-value (cdr (car args)) fresh) 'pair))
           (mir-prim "%unsafe-set-cdr-nobarrier!" args))
          (else s)))
      s))

; Combined opt-escape pass over MIR terms.
(define (mir-opt-escape-simple s fresh)
  (if (mir-tagged? s MIR-LAMBDA-TAG)
      (mir-lambda (mir-lambda-params s)
        (mir-opt-escape-term (mir-lambda-body s) ()))
      (mir-elide-wb-simple s fresh)))

(define (mir-opt-escape-bindings bs)
  (if (null? bs)
      ()
      (cons (cons (car (car bs)) (mir-opt-escape-term (cdr (car bs)) ()))
            (mir-opt-escape-bindings (cdr bs)))))

(define (mir-opt-escape-term term fresh)
  (cond
    ((mir-tagged? term MIR-LET-TAG)
     (let* ((var (mir-let-var term))
            (rhs (mir-opt-escape-simple (mir-let-rhs term) fresh))
            (raw-body (mir-let-body term)))
       ; Try single-use non-escaping local lambda beta-reduction.
       (if (and (mir-tagged? rhs MIR-LAMBDA-TAG)
                (mir-proper-sym-params? (mir-lambda-params rhs))
                (not (mir-var-set-in-term? var raw-body))
                (= (mir-beta-count-term var (length (mir-lambda-params rhs)) raw-body) 1))
           (mir-opt-escape-term
             (mir-beta-inline-call var (mir-lambda-params rhs)
                                   (mir-lambda-body rhs) raw-body)
             fresh)
           (let* ((kind (mir-fresh-alloc-kind rhs))
                  (base-fresh (if (mir-simple-may-gc? rhs) () fresh))
                  (next-fresh (if kind
                                  (cons (cons var kind) base-fresh)
                                  (cons (cons var #f) base-fresh))))
             (mir-let var rhs (mir-opt-escape-term raw-body next-fresh))))))
    ((mir-tagged? term MIR-JOIN-TAG)
     (mir-let-join (mir-join-id term) (mir-join-param term)
       (mir-opt-escape-term (mir-join-jbody term) ())
       (mir-opt-escape-term (mir-join-body term) ())))
    ((mir-tagged? term MIR-IF-TAG)
     (mir-if (mir-if-test term)
       (mir-opt-escape-term (mir-if-then term) ())
       (mir-opt-escape-term (mir-if-else term) ())))
    ((mir-tagged? term MIR-LETREC-TAG)
     (mir-letrec (mir-letrec-kind term)
       (mir-opt-escape-bindings (mir-letrec-bindings term))
       (mir-opt-escape-term (mir-letrec-body term) ())))
    ((mir-tagged? term MIR-MARK-TAG)
     (mir-with-mark (mir-mark-key term) (mir-mark-val term)
       (mir-opt-escape-term (mir-mark-body term) ())))
    ((mir-tagged? term MIR-SEQ-TAG)
     (let* ((s (mir-opt-escape-simple (mir-seq-simple term) fresh))
            (next-fresh (if (mir-simple-may-gc? s) () fresh)))
       (mir-seq s (mir-opt-escape-term (mir-seq-next term) next-fresh))))
    (else term)))

(define (mir-opt-escape-fns fns)
  (if (null? fns)
      ()
      (let ((fn (car fns)))
        (let ((body (mir-opt-escape-term (mir-fn-body fn) ())))
          (cons (make-mir-fn (mir-fn-name fn) (mir-fn-params fn)
                             (mir-fn-vis fn) (mir-compute-effects body) body)
                (mir-opt-escape-fns (cdr fns)))))))

(define (mir-opt-escape-inits inits)
  (if (null? inits)
      ()
      (let ((item (car inits)))
        (cons (if (mir-tagged? item MIR-INIT-GLOBAL-TAG)
                  (make-mir-init-global (car (cdr item))
                    (mir-opt-escape-term (car (cdr (cdr item))) ()))
                  (make-mir-init-expr (mir-opt-escape-term (car (cdr item)) ())))
              (mir-opt-escape-inits (cdr inits))))))

(define (mir-opt-escape-module mod)
  (make-mir-module
    (mir-module-id mod)
    (mir-module-kind mod)
    (mir-module-globals mod)
    (mir-opt-escape-fns (mir-module-functions mod))
    (mir-opt-escape-inits (mir-module-inits mod))))
