; Intraprocedural Dominator-Tree GVN / CSE over NPL-MIR (Wave 4 Phase B).
;
; Eliminates redundant pure and immutable-length primitive computations along
; dominating paths, and redundant mutable reads when no intervening write or
; call/safepoint occurs. Canonicalizes commutative binary ops (+, *, =, eq?, %fx=).

(define (mir-gvn-immutable-length-op? op)
  (or (string=? op "vector-length")
      (string=? op "%unsafe-vector-length")
      (string=? op "bytevector-length")
      (string=? op "%unsafe-bytevector-length")
      (string=? op "string-length")))

(define (mir-gvn-mutable-read-op? op)
  (or (string=? op "car") (string=? op "%unsafe-car")
      (string=? op "cdr") (string=? op "%unsafe-cdr")
      (string=? op "vector-ref") (string=? op "%unsafe-vector-ref")
      (string=? op "bytevector-u8-ref") (string=? op "%unsafe-bytevector-u8-ref")))

(define (mir-gvn-pure-op? op)
  (let ((fop (mir-canonical-fold-op op)))
    (or (mir-prim-pure? op)
        (string=? fop "+") (string=? fop "-") (string=? fop "*")
        (string=? fop "=") (string=? fop "<") (string=? fop "<=")
        (string=? fop ">") (string=? fop ">="))))

(define (mir-gvn-commutative-op? op)
  (let ((fop (mir-canonical-fold-op op)))
    (or (string=? fop "+") (string=? fop "*")
        (string=? fop "=") (string=? fop "eq?") (string=? fop "%fx="))))

(define (mir-gvn-atom-key atom)
  (cond
    ((number? atom)
     (string-append (if (npl_inexact_p atom) "F:" "I:") (number->string atom)))
    ((null? atom) "N")
    ((sym-atom? atom) (string-append "V:" (cdr atom)))
    ((mir-tagged? atom 108) "T")
    ((mir-tagged? atom 109) "F")
    ((mir-tagged? atom 110) "U")
    ((mir-tagged? atom 101) (string-append "S:" (cdr atom)))
    (else #f)))

(define (mir-gvn-atoms-keys atoms acc)
  (if (null? atoms)
      (rev acc)
      (let ((a (car atoms)))
        (if (and (sym-atom? a) (mir-assigned? (cdr a)))
            #f
            (let ((k (mir-gvn-atom-key a)))
              (if k (mir-gvn-atoms-keys (cdr atoms) (cons k acc)) #f))))))

(define (mir-gvn-join-keys ks)
  (if (null? ks)
      ""
      (if (null? (cdr ks))
          (car ks)
          (string-append (car ks) "," (mir-gvn-join-keys (cdr ks))))))

; Build a canonical lookup key `(kind . key-string)` where kind is 'pure or 'read,
; or #f if the primitive is not eligible for GVN.
(define (mir-gvn-has-global-atom? atoms locals)
  (if (null? atoms)
      #f
      (let ((a (car atoms)))
        (if (and (sym-atom? a) (not (string-member? (cdr a) locals)))
            #t
            (mir-gvn-has-global-atom? (cdr atoms) locals)))))

(define (mir-gvn-prim-key op args locals)
  (let ((base-kind (cond
                     ((or (mir-gvn-pure-op? op) (mir-gvn-immutable-length-op? op)) 'pure)
                     ((mir-gvn-mutable-read-op? op) 'read)
                     (else #f))))
    (if (not base-kind)
        #f
        (let ((ks (mir-gvn-atoms-keys args ())))
          (if (not ks)
              #f
              (let ((kind (if (and (eq? base-kind 'pure)
                                   (mir-gvn-has-global-atom? args locals))
                              'read
                              base-kind))
                    (norm-ks
                      (if (and (mir-gvn-commutative-op? op)
                               (pair? ks) (pair? (cdr ks)) (null? (cdr (cdr ks)))
                               (string<? (car (cdr ks)) (car ks)))
                          (cons (car (cdr ks)) (cons (car ks) ()))
                          ks)))
                (cons kind (string-append (mir-canonical-fold-op op) "("
                                          (mir-gvn-join-keys norm-ks) ")"))))))))

(define (mir-gvn-lookup key vmap)
  (if (null? vmap)
      #f
      (let ((e (car vmap)))
        (if (string=? (car (cdr e)) key)
            (cdr (cdr e))
            (mir-gvn-lookup key (cdr vmap))))))

; Drop all 'read entries when a write or call occurs.
(define (mir-gvn-drop-reads vmap)
  (if (null? vmap)
      ()
      (if (eq? (car (car vmap)) 'read)
          (mir-gvn-drop-reads (cdr vmap))
          (cons (car vmap) (mir-gvn-drop-reads (cdr vmap))))))

; Drop any entry whose result var or operand var is shadowed.
(define (mir-gvn-key-mentions? key name)
  (let ((pat (string-append "V:" name)))
    (let ((plen (string-length pat)) (klen (string-length key)))
      (let loop ((i 0))
        (if (> (+ i plen) klen)
            #f
            (if (string=? (substring key i (+ i plen)) pat)
                #t
                (loop (+ i 1))))))))

(define (mir-gvn-shadow name vmap)
  (if (null? vmap)
      ()
      (let ((e (car vmap)))
        (if (or (string=? (cdr (cdr e)) name)
                (mir-gvn-key-mentions? (car (cdr e)) name))
            (mir-gvn-shadow name (cdr vmap))
            (cons e (mir-gvn-shadow name (cdr vmap)))))))

(define (mir-gvn-shadow-params params vmap)
  (cond
    ((null? params) vmap)
    ((sym-atom? params) (mir-gvn-shadow (cdr params) vmap))
    ((pair? params)
     (mir-gvn-shadow-params (cdr params) (mir-gvn-shadow (cdr (car params)) vmap)))
    (else vmap)))

(define (mir-gvn-shadow-bindings bs vmap)
  (if (null? bs)
      vmap
      (mir-gvn-shadow-bindings (cdr bs) (mir-gvn-shadow (car (car bs)) vmap))))

(define (mir-gvn-simple-clobbers-reads? s)
  (let ((eff (mir-simple-effects s)))
    (or (mir-eff-may-write? eff)
        (mir-tagged? s MIR-CALL-VAL-TAG)
        (mir-tagged? s MIR-SET-TAG))))

(define (mir-gvn-add-params params locals)
  (cond
    ((null? params) locals)
    ((sym-atom? params) (cons (cdr params) locals))
    ((pair? params)
     (mir-gvn-add-params (cdr params)
       (if (sym-atom? (car params)) (cons (cdr (car params)) locals) locals)))
    (else locals)))

(define (mir-gvn-add-fn-params params locals)
  (cond
    ((null? params) locals)
    ((string? params) (cons params locals))
    ((sym-atom? params) (cons (cdr params) locals))
    ((pair? params)
     (mir-gvn-add-fn-params (cdr params)
       (cond
         ((string? (car params)) (cons (car params) locals))
         ((sym-atom? (car params)) (cons (cdr (car params)) locals))
         (else locals))))
    (else locals)))

(define (mir-gvn-add-bindings bs locals)
  (if (null? bs)
      locals
      (mir-gvn-add-bindings (cdr bs) (cons (car (car bs)) locals))))

(define (mir-gvn-bindings bs vmap locals)
  (if (null? bs)
      ()
      (cons (cons (car (car bs)) (mir-gvn-term (cdr (car bs)) vmap locals))
            (mir-gvn-bindings (cdr bs) vmap locals))))

(define (mir-gvn-term term vmap locals)
  (cond
    ((mir-tagged? term MIR-LET-TAG)
     (let ((var (mir-let-var term))
           (rhs (mir-let-rhs term))
           (body (mir-let-body term))
           (next-locals (cons (mir-let-var term) locals)))
       (cond
         ((mir-tagged? rhs MIR-LAMBDA-TAG)
          (let ((new-rhs (mir-lambda (mir-lambda-params rhs)
                           (mir-gvn-term (mir-lambda-body rhs)
                             (mir-gvn-shadow-params (mir-lambda-params rhs) ())
                             (mir-gvn-add-params (mir-lambda-params rhs) locals)))))
            (mir-let var new-rhs (mir-gvn-term body (mir-gvn-shadow var vmap) next-locals))))
         ((mir-tagged? rhs MIR-PRIM-TAG)
          (let ((kinfo (mir-gvn-prim-key (mir-prim-op rhs) (mir-prim-args rhs) locals)))
            (if kinfo
                (let ((found (mir-gvn-lookup (cdr kinfo) vmap)))
                  (if found
                      (mir-let var (cons 100 found)
                        (mir-gvn-term body (mir-gvn-shadow var vmap) next-locals))
                      (let* ((base (mir-gvn-shadow var vmap))
                             (next-vmap (if (mir-var-set-in-term? var body)
                                            base
                                            (cons (cons (car kinfo) (cons (cdr kinfo) var))
                                                  base))))
                        (mir-let var rhs (mir-gvn-term body next-vmap next-locals)))))
                (let ((next-vmap (mir-gvn-shadow var
                                   (if (mir-gvn-simple-clobbers-reads? rhs)
                                       (mir-gvn-drop-reads vmap)
                                       vmap))))
                  (mir-let var rhs (mir-gvn-term body next-vmap next-locals))))))
         (else
          (let ((next-vmap (mir-gvn-shadow var
                             (if (mir-gvn-simple-clobbers-reads? rhs)
                                 (mir-gvn-drop-reads vmap)
                                 vmap))))
            (mir-let var rhs (mir-gvn-term body next-vmap next-locals)))))))
    ((mir-tagged? term MIR-JOIN-TAG)
     (let ((param (mir-join-param term)))
       (mir-let-join (mir-join-id term) param
         (mir-gvn-term (mir-join-jbody term) (mir-gvn-shadow param (mir-gvn-drop-reads vmap))
           (cons param locals))
         (mir-gvn-term (mir-join-body term) vmap locals))))
    ((mir-tagged? term MIR-IF-TAG)
     (mir-if (mir-if-test term)
       (mir-gvn-term (mir-if-then term) vmap locals)
       (mir-gvn-term (mir-if-else term) vmap locals)))
    ((mir-tagged? term MIR-LETREC-TAG)
     (let* ((bs (mir-letrec-bindings term))
            (inner (mir-gvn-shadow-bindings bs (mir-gvn-drop-reads vmap)))
            (inner-locals (mir-gvn-add-bindings bs locals)))
       (mir-letrec (mir-letrec-kind term)
         (mir-gvn-bindings bs inner inner-locals)
         (mir-gvn-term (mir-letrec-body term) inner inner-locals))))
    ((mir-tagged? term MIR-MARK-TAG)
     (mir-with-mark (mir-mark-key term) (mir-mark-val term)
       (mir-gvn-term (mir-mark-body term) (mir-gvn-drop-reads vmap) locals)))
    ((mir-tagged? term MIR-SEQ-TAG)
     (let* ((s (mir-seq-simple term))
            (next-vmap (if (mir-gvn-simple-clobbers-reads? s)
                           (mir-gvn-drop-reads vmap)
                           vmap)))
       (mir-seq s (mir-gvn-term (mir-seq-next term) next-vmap locals))))
    (else term)))

(define (mir-gvn-fns fns)
  (if (null? fns)
      ()
      (let ((fn (car fns)))
        (let ((body (mir-gvn-term (mir-fn-body fn) ()
                      (mir-gvn-add-fn-params (mir-fn-params fn) ()))))
          (cons (make-mir-fn (mir-fn-name fn) (mir-fn-params fn)
                             (mir-fn-vis fn) (mir-compute-effects body) body)
                (mir-gvn-fns (cdr fns)))))))

(define (mir-gvn-inits inits)
  (if (null? inits)
      ()
      (let ((item (car inits)))
        (cons (if (mir-tagged? item MIR-INIT-GLOBAL-TAG)
                  (make-mir-init-global (car (cdr item))
                    (mir-gvn-term (car (cdr (cdr item))) () ()))
                  (make-mir-init-expr (mir-gvn-term (car (cdr item)) () ())))
              (mir-gvn-inits (cdr inits))))))

(define (mir-gvn-module mod)
  (make-mir-module
    (mir-module-id mod)
    (mir-module-kind mod)
    (mir-module-globals mod)
    (mir-gvn-fns (mir-module-functions mod))
    (mir-gvn-inits (mir-module-inits mod))))
