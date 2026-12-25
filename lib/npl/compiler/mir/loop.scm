; Loop Optimizations over NPL-MIR (Wave 4 Phase B):
;   1. Loop-Invariant Code Motion (LICM) for self-tail-recursive loops:
;      hoists invariant pure / immutable-length computations (e.g. vector-length,
;      bytevector-length, string-length) out of the loop into a one-time wrapper
;      and passes the hoisted result as an extra loop parameter.
;   2. Loop Unswitching: hoists a loop-invariant boolean/test parameter out of a
;      self-tail-recursive loop into two specialized loops.

(define MIR-LOOP-LIFTED (cell ()))

(define (mir-loop-params-names params)
  (if (null? params)
      ()
      (cons (cdr (car params)) (mir-loop-params-names (cdr params)))))

(define (mir-loop-any-param-assigned? pnames)
  (if (null? pnames)
      #f
      (if (mir-assigned? (car pnames))
          #t
          (mir-loop-any-param-assigned? (cdr pnames)))))

; Collect all self tail-call argument lists `(args ...)` in `term`.
; Returns #f if `fn-name` is referenced in any non-tail position (e.g. call-val or value).
(define (mir-loop-collect-self-calls fn-name arity term acc)
  (cond
    ((mir-tagged? term MIR-CALL-TAG)
     (if (mir-var-in-atom? fn-name (mir-call-fn term))
         (if (and (= (length (mir-call-args term)) arity)
                  (not (mir-var-in-atoms? fn-name (mir-call-args term))))
             (cons (mir-call-args term) acc)
             #f)
         (if (mir-var-in-atoms? fn-name (mir-call-args term)) #f acc)))
    ((mir-tagged? term MIR-RET-TAG)
     (if (mir-var-in-atom? fn-name (mir-return-atom term)) #f acc))
    ((mir-tagged? term MIR-JUMP-TAG)
     (if (mir-var-in-atom? fn-name (mir-jump-arg term)) #f acc))
    ((mir-tagged? term MIR-LET-TAG)
     (if (mir-var-used-in-simple? fn-name (mir-let-rhs term))
         #f
         (if (string=? fn-name (mir-let-var term))
             acc
             (mir-loop-collect-self-calls fn-name arity (mir-let-body term) acc))))
    ((mir-tagged? term MIR-JOIN-TAG)
     (let ((a1 (if (string=? fn-name (mir-join-param term))
                   acc
                   (mir-loop-collect-self-calls fn-name arity (mir-join-jbody term) acc))))
       (if (not a1)
           #f
           (mir-loop-collect-self-calls fn-name arity (mir-join-body term) a1))))
    ((mir-tagged? term MIR-IF-TAG)
     (if (mir-var-in-atom? fn-name (mir-if-test term))
         #f
         (let ((a1 (mir-loop-collect-self-calls fn-name arity (mir-if-then term) acc)))
           (if (not a1)
               #f
               (mir-loop-collect-self-calls fn-name arity (mir-if-else term) a1)))))
    ((mir-tagged? term MIR-LETREC-TAG)
     (if (mir-var-used-in-term? fn-name term) #f acc))
    ((mir-tagged? term MIR-MARK-TAG)
     (if (or (mir-var-in-atom? fn-name (mir-mark-key term))
             (mir-var-in-atom? fn-name (mir-mark-val term)))
         #f
         (mir-loop-collect-self-calls fn-name arity (mir-mark-body term) acc)))
    ((mir-tagged? term MIR-SEQ-TAG)
     (if (mir-var-used-in-simple? fn-name (mir-seq-simple term))
         #f
         (mir-loop-collect-self-calls fn-name arity (mir-seq-next term) acc)))
    (else acc)))

; Return list of parameter names that are passed identically at EVERY self-call.
(define (mir-loop-nth-arg args idx)
  (if (= idx 0) (car args) (mir-loop-nth-arg (cdr args) (- idx 1))))

(define (mir-loop-param-invariant? pname idx calls)
  (if (null? calls)
      #t
      (let ((arg (mir-loop-nth-arg (car calls) idx)))
        (if (mir-var-in-atom? pname arg)
            (mir-loop-param-invariant? pname idx (cdr calls))
            #f))))

(define (mir-loop-invariant-params pnames idx calls)
  (if (null? pnames)
      ()
      (if (mir-loop-param-invariant? (car pnames) idx calls)
          (cons (car pnames) (mir-loop-invariant-params (cdr pnames) (+ idx 1) calls))
          (mir-loop-invariant-params (cdr pnames) (+ idx 1) calls))))

(define (mir-loop-atom-invariant? atom inv-params)
  (cond
    ((mir-const-propagable? atom) #t)
    ((sym-atom? atom) (string-member? (cdr atom) inv-params))
    (else #f)))

(define (mir-loop-atoms-invariant? atoms inv-params)
  (if (null? atoms)
      #t
      (if (mir-loop-atom-invariant? (car atoms) inv-params)
          (mir-loop-atoms-invariant? (cdr atoms) inv-params)
          #f)))

(define (mir-loop-hoistable-rhs? rhs inv-params)
  (if (mir-tagged? rhs MIR-PRIM-TAG)
      (let ((op (mir-prim-op rhs)) (args (mir-prim-args rhs)))
        (and (or (mir-gvn-immutable-length-op? op) (mir-prim-pure? op))
             (mir-loop-atoms-invariant? args inv-params)))
      #f))

; Rewrite self-calls `old-name(args ...)` to `new-name(args ..., extra-atom)`.
(define (mir-loop-rewrite-calls old-name new-name extra-atom term)
  (cond
    ((mir-tagged? term MIR-CALL-TAG)
     (if (mir-var-in-atom? old-name (mir-call-fn term))
         (mir-call (cons 100 new-name)
           (if extra-atom
               (append (mir-call-args term) (cons extra-atom ()))
               (mir-call-args term)))
         term))
    ((mir-tagged? term MIR-LET-TAG)
     (mir-let (mir-let-var term) (mir-let-rhs term)
       (mir-loop-rewrite-calls old-name new-name extra-atom (mir-let-body term))))
    ((mir-tagged? term MIR-JOIN-TAG)
     (mir-let-join (mir-join-id term) (mir-join-param term)
       (mir-loop-rewrite-calls old-name new-name extra-atom (mir-join-jbody term))
       (mir-loop-rewrite-calls old-name new-name extra-atom (mir-join-body term))))
    ((mir-tagged? term MIR-IF-TAG)
     (mir-if (mir-if-test term)
       (mir-loop-rewrite-calls old-name new-name extra-atom (mir-if-then term))
       (mir-loop-rewrite-calls old-name new-name extra-atom (mir-if-else term))))
    ((mir-tagged? term MIR-MARK-TAG)
     (mir-with-mark (mir-mark-key term) (mir-mark-val term)
       (mir-loop-rewrite-calls old-name new-name extra-atom (mir-mark-body term))))
    ((mir-tagged? term MIR-SEQ-TAG)
     (mir-seq (mir-seq-simple term)
       (mir-loop-rewrite-calls old-name new-name extra-atom (mir-seq-next term))))
    (else term)))

; Try hoisting a leading invariant mir-let out of a self-tail-recursive fn.
(define (mir-loop-try-licm fn inv-params)
  (let ((body (mir-fn-body fn)))
    (if (and (mir-tagged? body MIR-LET-TAG)
             (not (mir-var-set-in-term? (mir-let-var body) (mir-let-body body)))
             (mir-loop-hoistable-rhs? (mir-let-rhs body) inv-params))
        (let* ((fname (mir-fn-name fn))
               (params (mir-fn-params fn))
               (var (mir-let-var body))
               (rhs (mir-let-rhs body))
               (inner-name (mir-fresh-var "_mir_licm_"))
               (inner-params (append params (cons (cons 100 var) ())))
               (inner-body (mir-loop-rewrite-calls fname inner-name (cons 100 var)
                             (mir-let-body body)))
               (inner-fn (make-mir-fn inner-name inner-params "private"
                           (mir-compute-effects inner-body) inner-body))
               (wrapper-body (mir-let var rhs
                               (mir-call (cons 100 inner-name)
                                 (append params (cons (cons 100 var) ()))))))
          (cell-set! MIR-LOOP-LIFTED (cons inner-fn (cell-get MIR-LOOP-LIFTED)))
          (make-mir-fn fname params (mir-fn-vis fn)
                       (mir-compute-effects wrapper-body) wrapper-body))
        #f)))

; Try loop unswitching when the top-level body is `(mir-if test then else)`
; where `test` is a loop-invariant parameter.
(define (mir-loop-try-unswitch fn inv-params)
  (let ((body (mir-fn-body fn)))
    (if (and (mir-tagged? body MIR-IF-TAG)
             (sym-atom? (mir-if-test body))
             (string-member? (cdr (mir-if-test body)) inv-params))
        (let* ((fname (mir-fn-name fn))
               (params (mir-fn-params fn))
               (t-name (mir-fresh-var "_mir_unsw_t_"))
               (f-name (mir-fresh-var "_mir_unsw_f_"))
               (t-body (mir-loop-rewrite-calls fname t-name #f (mir-if-then body)))
               (f-body (mir-loop-rewrite-calls fname f-name #f (mir-if-else body)))
               (t-fn (make-mir-fn t-name params "private"
                       (mir-compute-effects t-body) t-body))
               (f-fn (make-mir-fn f-name params "private"
                       (mir-compute-effects f-body) f-body))
               (wrapper-body (mir-if (mir-if-test body)
                               (mir-call (cons 100 t-name) params)
                               (mir-call (cons 100 f-name) params))))
          (cell-set! MIR-LOOP-LIFTED
            (cons t-fn (cons f-fn (cell-get MIR-LOOP-LIFTED))))
          (make-mir-fn fname params (mir-fn-vis fn)
                       (mir-compute-effects wrapper-body) wrapper-body))
        #f)))

(define (mir-loop-opt-fn fn)
  (let ((params (mir-fn-params fn)))
    (if (not (mir-proper-sym-params? params))
        fn
        (let ((pnames (mir-loop-params-names params)))
          (if (or (null? pnames) (mir-loop-any-param-assigned? pnames)
                  (mir-assigned? (mir-fn-name fn)))
              fn
              (let ((calls (mir-loop-collect-self-calls
                             (mir-fn-name fn) (length params) (mir-fn-body fn) ())))
                (if (or (not calls) (null? calls))
                    fn
                    (let ((inv (mir-loop-invariant-params pnames 0 calls)))
                      (if (null? inv)
                          fn
                          (let ((hoisted (mir-loop-try-licm fn inv)))
                            (if hoisted
                                hoisted
                                (let ((unsw (mir-loop-try-unswitch fn inv)))
                                  (if unsw unsw fn)))))))))))))

(define (mir-loop-opt-fns fns)
  (if (null? fns)
      ()
      (cons (mir-loop-opt-fn (car fns)) (mir-loop-opt-fns (cdr fns)))))

(define (mir-loop-module mod)
  (cell-set! MIR-LOOP-LIFTED ())
  (let ((new-fns (mir-loop-opt-fns (mir-module-functions mod))))
    (make-mir-module
      (mir-module-id mod)
      (mir-module-kind mod)
      (mir-module-globals mod)
      (append (rev (cell-get MIR-LOOP-LIFTED)) new-fns)
      (mir-module-inits mod))))
