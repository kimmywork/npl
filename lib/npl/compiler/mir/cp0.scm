; Single-pass cp0 simplifier over NPL-MIR (P1.2).
;
; Optimizations performed in one structural pass:
;   1. Constant propagation for immutable scalar constants.
;   2. Safe fixnum constant folding (+, -, *, =, <, <=, >, >=) and (not, null?).
;   3. Dead branch elimination on known constant tests in mir-if.
;   4. Zero-use and single-use mir-let-join shrinking (no code duplication).
;   5. Dead pure mir-let elimination (unreferenced pure bindings).

(define MIR-FOLD-BOUND 1000000000)

(define (mir-small-fixnum? v)
  (if (if (npl_integer_p v) (not (npl_inexact_p v)) #f)
      (if (>= v (- 0 MIR-FOLD-BOUND)) (<= v MIR-FOLD-BOUND) #f)
      #f))

(define (mir-const-propagable? atom)
  (cond
    ((number? atom) #t)
    ((mir-tagged? atom 108) #t)
    ((mir-tagged? atom 109) #t)
    ((mir-tagged? atom 110) #t)
    ((mir-tagged? atom 102) #t)
    ((null? atom) #t)
    (else #f)))

(define (mir-env-shadow-params params env)
  (cond
    ((null? params) env)
    ((sym-atom? params) (cons (cons (cdr params) #f) env))
    ((pair? params)
     (mir-env-shadow-params (cdr params)
       (cons (cons (cdr (car params)) #f) env)))
    (else env)))

(define (mir-env-shadow-bindings bs env)
  (if (null? bs)
      env
      (mir-env-shadow-bindings (cdr bs)
        (cons (cons (car (car bs)) #f) env))))

; ---- Variable occurrence / mutation checks ----

(define (mir-var-in-atom? name atom)
  (if (sym-atom? atom) (string=? name (cdr atom)) #f))

(define (mir-var-in-atoms? name atoms)
  (if (null? atoms)
      #f
      (if (mir-var-in-atom? name (car atoms))
          #t
          (mir-var-in-atoms? name (cdr atoms)))))

(define (mir-var-set-in-simple? name s)
  (cond
    ((mir-tagged? s MIR-SET-TAG) (mir-var-in-atom? name (mir-set-sym s)))
    ((mir-tagged? s MIR-LAMBDA-TAG)
     (if (mir-param-has? name (mir-lambda-params s))
         #f
         (mir-var-set-in-term? name (mir-lambda-body s))))
    (else #f)))

(define (mir-param-has? name params)
  (cond
    ((null? params) #f)
    ((sym-atom? params) (string=? name (cdr params)))
    ((pair? params)
     (if (string=? name (cdr (car params)))
         #t
         (mir-param-has? name (cdr params))))
    (else #f)))

(define (mir-var-set-in-term? name term)
  (cond
    ((mir-tagged? term MIR-RET-TAG) #f)
    ((mir-tagged? term MIR-LET-TAG)
     (if (mir-var-set-in-simple? name (mir-let-rhs term))
         #t
         (if (string=? name (mir-let-var term))
             #f
             (mir-var-set-in-term? name (mir-let-body term)))))
    ((mir-tagged? term MIR-JOIN-TAG)
     (if (if (string=? name (mir-join-param term))
             #f
             (mir-var-set-in-term? name (mir-join-jbody term)))
         #t
         (mir-var-set-in-term? name (mir-join-body term))))
    ((mir-tagged? term MIR-IF-TAG)
     (if (mir-var-set-in-term? name (mir-if-then term))
         #t
         (mir-var-set-in-term? name (mir-if-else term))))
    ((mir-tagged? term MIR-LETREC-TAG)
     (if (assoc-string? name (mir-letrec-bindings term))
         #f
         (if (mir-var-set-in-bindings? name (mir-letrec-bindings term))
             #t
             (mir-var-set-in-term? name (mir-letrec-body term)))))
    ((mir-tagged? term MIR-MARK-TAG)
     (mir-var-set-in-term? name (mir-mark-body term)))
    ((mir-tagged? term MIR-SEQ-TAG)
     (if (mir-var-set-in-simple? name (mir-seq-simple term))
         #t
         (mir-var-set-in-term? name (mir-seq-next term))))
    (else #f)))

(define (mir-var-set-in-bindings? name bs)
  (if (null? bs)
      #f
      (if (mir-var-set-in-term? name (cdr (car bs)))
          #t
          (mir-var-set-in-bindings? name (cdr bs)))))

(define (mir-var-used-in-simple? name s)
  (cond
    ((mir-atom? s) (mir-var-in-atom? name s))
    ((mir-tagged? s MIR-PRIM-TAG) (mir-var-in-atoms? name (mir-prim-args s)))
    ((mir-tagged? s MIR-LAMBDA-TAG)
     (if (mir-param-has? name (mir-lambda-params s))
         #f
         (mir-var-used-in-term? name (mir-lambda-body s))))
    ((mir-tagged? s MIR-SET-TAG)
     (if (mir-var-in-atom? name (mir-set-sym s))
         #t
         (mir-var-in-atom? name (mir-set-val s))))
    ((mir-tagged? s MIR-CALL-VAL-TAG)
     (if (mir-var-in-atom? name (mir-call-val-fn s))
         #t
         (mir-var-in-atoms? name (mir-call-val-args s))))
    (else #f)))

(define (mir-var-used-in-bindings? name bs)
  (if (null? bs)
      #f
      (if (mir-var-used-in-term? name (cdr (car bs)))
          #t
          (mir-var-used-in-bindings? name (cdr bs)))))

(define (mir-var-used-in-term? name term)
  (cond
    ((mir-tagged? term MIR-RET-TAG)
     (mir-var-in-atom? name (mir-return-atom term)))
    ((mir-tagged? term MIR-LET-TAG)
     (if (mir-var-used-in-simple? name (mir-let-rhs term))
         #t
         (if (string=? name (mir-let-var term))
             #f
             (mir-var-used-in-term? name (mir-let-body term)))))
    ((mir-tagged? term MIR-JOIN-TAG)
     (if (if (string=? name (mir-join-param term))
             #f
             (mir-var-used-in-term? name (mir-join-jbody term)))
         #t
         (mir-var-used-in-term? name (mir-join-body term))))
    ((mir-tagged? term MIR-JUMP-TAG)
     (mir-var-in-atom? name (mir-jump-arg term)))
    ((mir-tagged? term MIR-IF-TAG)
     (if (mir-var-in-atom? name (mir-if-test term))
         #t
         (if (mir-var-used-in-term? name (mir-if-then term))
             #t
             (mir-var-used-in-term? name (mir-if-else term)))))
    ((mir-tagged? term MIR-CALL-TAG)
     (if (mir-var-in-atom? name (mir-call-fn term))
         #t
         (mir-var-in-atoms? name (mir-call-args term))))
    ((mir-tagged? term MIR-LETREC-TAG)
     (if (assoc-string? name (mir-letrec-bindings term))
         #f
         (if (mir-var-used-in-bindings? name (mir-letrec-bindings term))
             #t
             (mir-var-used-in-term? name (mir-letrec-body term)))))
    ((mir-tagged? term MIR-MARK-TAG)
     (if (mir-var-in-atom? name (mir-mark-key term))
         #t
         (if (mir-var-in-atom? name (mir-mark-val term))
             #t
             (mir-var-used-in-term? name (mir-mark-body term)))))
    ((mir-tagged? term MIR-SEQ-TAG)
     (if (mir-var-used-in-simple? name (mir-seq-simple term))
         #t
         (mir-var-used-in-term? name (mir-seq-next term))))
    (else #f)))

; ---- Join point occurrence count & single-use inlining ----

(define (mir-count-jumps jid term)
  (cond
    ((mir-tagged? term MIR-JUMP-TAG)
     (if (string=? jid (mir-jump-id term)) 1 0))
    ((mir-tagged? term MIR-LET-TAG)
     (mir-count-jumps jid (mir-let-body term)))
    ((mir-tagged? term MIR-JOIN-TAG)
     (+ (mir-count-jumps jid (mir-join-jbody term))
        (if (string=? jid (mir-join-id term))
            0
            (mir-count-jumps jid (mir-join-body term)))))
    ((mir-tagged? term MIR-IF-TAG)
     (+ (mir-count-jumps jid (mir-if-then term))
        (mir-count-jumps jid (mir-if-else term))))
    ((mir-tagged? term MIR-LETREC-TAG)
     (if (> (mir-count-jumps jid (mir-letrec-body term)) 0) 2 0))
    ((mir-tagged? term MIR-MARK-TAG)
     (if (> (mir-count-jumps jid (mir-mark-body term)) 0) 2 0))
    ((mir-tagged? term MIR-SEQ-TAG)
     (mir-count-jumps jid (mir-seq-next term)))
    (else 0)))

(define (mir-inline-jump jid param jbody term)
  (cond
    ((mir-tagged? term MIR-JUMP-TAG)
     (if (string=? jid (mir-jump-id term))
         (mir-let param (mir-jump-arg term) jbody)
         term))
    ((mir-tagged? term MIR-LET-TAG)
     (mir-let (mir-let-var term) (mir-let-rhs term)
       (mir-inline-jump jid param jbody (mir-let-body term))))
    ((mir-tagged? term MIR-JOIN-TAG)
     (mir-let-join (mir-join-id term) (mir-join-param term)
       (mir-inline-jump jid param jbody (mir-join-jbody term))
       (if (string=? jid (mir-join-id term))
           (mir-join-body term)
           (mir-inline-jump jid param jbody (mir-join-body term)))))
    ((mir-tagged? term MIR-IF-TAG)
     (mir-if (mir-if-test term)
       (mir-inline-jump jid param jbody (mir-if-then term))
       (mir-inline-jump jid param jbody (mir-if-else term))))
    ((mir-tagged? term MIR-LETREC-TAG)
     (mir-letrec (mir-letrec-kind term) (mir-letrec-bindings term)
       (mir-inline-jump jid param jbody (mir-letrec-body term))))
    ((mir-tagged? term MIR-MARK-TAG)
     (mir-with-mark (mir-mark-key term) (mir-mark-val term)
       (mir-inline-jump jid param jbody (mir-mark-body term))))
    ((mir-tagged? term MIR-SEQ-TAG)
     (mir-seq (mir-seq-simple term)
       (mir-inline-jump jid param jbody (mir-seq-next term))))
    (else term)))

; ---- Pure primitive check & constant folding ----

(define (mir-simple-pure? s)
  (cond
    ((mir-atom? s) #t)
    ((mir-tagged? s MIR-LAMBDA-TAG) #t)
    ((mir-tagged? s MIR-PRIM-TAG)
     (mir-eff-pure? (mir-prim-effects (mir-prim-op s))))
    (else #f)))

(define (mir-bool-atom b) (if b (cons 108 ()) (cons 109 ())))

(define (mir-canonical-fold-op op)
  (let ((alias (numeric-alias-primitive-name op)))
    (if (> (string-length alias) 0) alias op)))

(define (mir-fold-prim op args)
  (let ((fop (mir-canonical-fold-op op)))
    (mir-fold-prim-canon op fop args)))

(define (mir-fold-prim-canon op fop args)
  (cond
    ((if (string=? fop "not") (if (pair? args) (null? (cdr args)) #f) #f)
     (let ((a (car args)))
       (cond
         ((mir-const-false? a) (cons 108 ()))
         ((mir-const-truthy? a) (cons 109 ()))
         (else (mir-prim op args)))))
    ((if (string=? fop "null?") (if (pair? args) (null? (cdr args)) #f) #f)
     (let ((a (car args)))
       (cond
         ((null? a) (cons 108 ()))
         ((if (mir-const-false? a) #t (mir-const-truthy? a)) (cons 109 ()))
         (else (mir-prim op args)))))
    ((if (string=? fop "boolean?") (if (pair? args) (null? (cdr args)) #f) #f)
     (let ((a (car args)))
       (cond
         ((if (mir-tagged? a 108) #t (mir-tagged? a 109)) (cons 108 ()))
         ((if (number? a) #t (if (null? a) #t (if (mir-tagged? a 101) #t (mir-tagged? a 102))))
          (cons 109 ()))
         (else (mir-prim op args)))))
    ((if (string=? fop "number?") (if (pair? args) (null? (cdr args)) #f) #f)
     (let ((a (car args)))
       (cond
         ((number? a) (cons 108 ()))
         ((if (null? a) #t (if (mir-tagged? a 108) #t (if (mir-tagged? a 109) #t (mir-tagged? a 101))))
          (cons 109 ()))
         (else (mir-prim op args)))))
    ((if (string=? fop "pair?") (if (pair? args) (null? (cdr args)) #f) #f)
     (let ((a (car args)))
       (if (if (number? a) #t
               (if (null? a) #t
                   (if (mir-tagged? a 108) #t
                       (if (mir-tagged? a 109) #t
                           (if (mir-tagged? a 101) #t (mir-tagged? a 102))))))
           (cons 109 ())
           (mir-prim op args))))
    ((if (pair? args) (if (pair? (cdr args)) (null? (cdr (cdr args))) #f) #f)
     (let ((a (car args)) (b (car (cdr args))))
       (cond
         ((if (string=? fop "eq?")
              (if (mir-small-fixnum? a) (mir-small-fixnum? b) #f)
              #f)
          (mir-bool-atom (= a b)))
         ((if (string=? fop "eq?")
              (if (if (mir-tagged? a 108) #t (if (mir-tagged? a 109) #t (null? a)))
                  (if (mir-tagged? b 108) #t (if (mir-tagged? b 109) #t (null? b)))
                  #f)
              #f)
          (mir-bool-atom
            (if (null? a) (null? b)
                (if (null? b) #f (= (car a) (car b))))))
         ((if (mir-small-fixnum? a) (mir-small-fixnum? b) #f)
          (cond
            ((string=? fop "+") (+ a b))
            ((string=? fop "-") (- a b))
            ((string=? fop "*") (* a b))
            ((string=? fop "=") (mir-bool-atom (= a b)))
            ((string=? fop "<") (mir-bool-atom (< a b)))
            ((string=? fop "<=") (mir-bool-atom (<= a b)))
            ((string=? fop ">") (mir-bool-atom (> a b)))
            ((string=? fop ">=") (mir-bool-atom (>= a b)))
            ((if (string=? fop "npl_number_quotient") (not (= b 0)) #f)
             (npl_number_quotient a b))
            ((if (string=? fop "npl_number_remainder") (not (= b 0)) #f)
             (npl_number_remainder a b))
            (else (mir-prim op args))))
         (else (mir-prim op args)))))
    (else (mir-prim op args))))

; ---- cp0 transformation ----

(define (mir-cp0-atom atom env)
  (if (sym-atom? atom)
      (let ((found (string-assoc-value (cdr atom) env)))
        (if found found atom))
      atom))

(define (mir-cp0-atoms atoms env)
  (if (null? atoms)
      ()
      (cons (mir-cp0-atom (car atoms) env)
            (mir-cp0-atoms (cdr atoms) env))))

(define (mir-cp0-callee-atom atom env)
  (let ((v (mir-cp0-atom atom env)))
    (if (number? v) atom v)))

(define (mir-cp0-call-args fn args env)
  (if (if (sym-atom? fn)
          (if (string=? (cdr fn) "apply") #t (control-transfer-name? (cdr fn)))
          #f)
      (mir-cp0-callee-atoms args env)
      (mir-cp0-atoms args env)))

(define (mir-cp0-callee-atoms atoms env)
  (if (null? atoms)
      ()
      (cons (mir-cp0-callee-atom (car atoms) env)
            (mir-cp0-callee-atoms (cdr atoms) env))))

(define (mir-cp0-simple s env)
  (cond
    ((mir-atom? s) (mir-cp0-atom s env))
    ((mir-tagged? s MIR-PRIM-TAG)
     (mir-fold-prim (mir-prim-op s) (mir-cp0-atoms (mir-prim-args s) env)))
    ((mir-tagged? s MIR-LAMBDA-TAG)
     (mir-lambda (mir-lambda-params s)
       (mir-cp0-term (mir-lambda-body s)
                     (mir-env-shadow-params (mir-lambda-params s) env))))
    ((mir-tagged? s MIR-SET-TAG)
     (mir-set (mir-set-sym s) (mir-cp0-atom (mir-set-val s) env)))
    ((mir-tagged? s MIR-CALL-VAL-TAG)
     (let ((fn (mir-cp0-callee-atom (mir-call-val-fn s) env)))
       (mir-call-val fn (mir-cp0-call-args fn (mir-call-val-args s) env))))
    (else s)))

(define (mir-cp0-bindings bs env)
  (if (null? bs)
      ()
      (cons (cons (car (car bs)) (mir-cp0-term (cdr (car bs)) env))
            (mir-cp0-bindings (cdr bs) env))))

; Simple structural equality for MIR atoms/terms (for identical-branch folding).
(define (mir-atom-equal? a b)
  (cond
    ((and (number? a) (number? b))
     (and (eq? (npl_inexact_p a) (npl_inexact_p b)) (= a b)))
    ((and (null? a) (null? b)) #t)
    ((and (sym-atom? a) (sym-atom? b)) (string=? (cdr a) (cdr b)))
    ((and (pair? a) (pair? b) (number? (car a)) (number? (car b))
          (= (car a) (car b)))
     (cond
       ((or (= (car a) 108) (= (car a) 109) (= (car a) 110)) #t)
       ((and (= (car a) 101) (string? (cdr a)) (string? (cdr b)))
        (string=? (cdr a) (cdr b)))
       (else #f)))
    (else #f)))

(define (mir-term-equal? a b)
  (cond
    ((and (mir-tagged? a MIR-RET-TAG) (mir-tagged? b MIR-RET-TAG))
     (mir-atom-equal? (mir-return-atom a) (mir-return-atom b)))
    ((and (mir-tagged? a MIR-JUMP-TAG) (mir-tagged? b MIR-JUMP-TAG))
     (and (string=? (mir-jump-id a) (mir-jump-id b))
          (mir-atom-equal? (mir-jump-arg a) (mir-jump-arg b))))
    (else #f)))

; Pure or non-raising allocation simple expression eligible for sinking into a
; single branch of a subsequent mir-if.
(define (mir-atom-safe-to-sink? a env)
  (if (sym-atom? a)
      (if (string-assoc (cdr a) env) #t #f)
      #t))

(define (mir-atoms-safe-to-sink? atoms env)
  (if (null? atoms)
      #t
      (and (mir-atom-safe-to-sink? (car atoms) env)
           (mir-atoms-safe-to-sink? (cdr atoms) env))))

(define (mir-simple-sinkable? s env)
  (cond
    ((mir-atom? s) (mir-atom-safe-to-sink? s env))
    ((mir-tagged? s MIR-LAMBDA-TAG) #t)
    ((mir-tagged? s MIR-PRIM-TAG)
     (and (mir-atoms-safe-to-sink? (mir-prim-args s) env)
          (or (mir-simple-pure? s)
              (let ((op (mir-prim-op s)))
                (or (string=? op "cons") (string=? op "npl_cons")
                    (string=? op "vector") (string=? op "list"))))))
    (else #f)))

(define (mir-cp0-term term env)
  (cond
    ((mir-tagged? term MIR-RET-TAG)
     (mir-return (mir-cp0-atom (mir-return-atom term) env)))
    ((mir-tagged? term MIR-LET-TAG)
     (let ((var (mir-let-var term))
           (rhs (mir-cp0-simple (mir-let-rhs term) env))
           (raw-body (mir-let-body term)))
       (let ((propagated
               (if (if (mir-const-propagable? rhs)
                       (not (mir-var-set-in-term? var raw-body))
                       #f)
                   (cons (cons var rhs) env)
                   (cons (cons var #f) env))))
         (let ((body (mir-cp0-term raw-body propagated)))
           (cond
             ((and (mir-simple-pure? rhs)
                   (not (mir-var-used-in-term? var body)))
              body)
             ; Branch fusion: (let ((t (not x))) (if t A B)) -> (if x B A)
             ((and (mir-tagged? rhs MIR-PRIM-TAG)
                   (string=? (mir-prim-op rhs) "not")
                   (pair? (mir-prim-args rhs))
                   (null? (cdr (mir-prim-args rhs)))
                   (mir-tagged? body MIR-IF-TAG)
                   (mir-var-in-atom? var (mir-if-test body))
                   (not (mir-var-used-in-term? var (mir-if-then body)))
                   (not (mir-var-used-in-term? var (mir-if-else body))))
              (mir-if (car (mir-prim-args rhs))
                      (mir-if-else body)
                      (mir-if-then body)))
             ; Single-branch code sinking: sink pure/allocating let into the only branch using var.
             ((and (mir-tagged? body MIR-IF-TAG)
                   (not (mir-var-in-atom? var (mir-if-test body)))
                   (not (mir-var-set-in-term? var body))
                   (mir-simple-sinkable? rhs env))
              (let ((in-then (mir-var-used-in-term? var (mir-if-then body)))
                    (in-else (mir-var-used-in-term? var (mir-if-else body))))
                (cond
                  ((and in-then (not in-else))
                   (mir-if (mir-if-test body)
                           (mir-let var rhs (mir-if-then body))
                           (mir-if-else body)))
                  ((and in-else (not in-then))
                   (mir-if (mir-if-test body)
                           (mir-if-then body)
                           (mir-let var rhs (mir-if-else body))))
                  (else (mir-let var rhs body)))))
             (else (mir-let var rhs body)))))))
    ((mir-tagged? term MIR-JOIN-TAG)
     (let ((jid (mir-join-id term))
           (param (mir-join-param term))
           (jbody (mir-cp0-term (mir-join-jbody term)
                                (cons (cons (mir-join-param term) #f) env)))
           (body (mir-cp0-term (mir-join-body term) env)))
       (let ((uses (mir-count-jumps jid body)))
         (cond
           ((= uses 0) body)
           ((= uses 1)
            (mir-cp0-term (mir-inline-jump jid param jbody body) env))
           (else (mir-let-join jid param jbody body))))))
    ((mir-tagged? term MIR-JUMP-TAG)
     (mir-jump (mir-jump-id term) (mir-cp0-atom (mir-jump-arg term) env)))
    ((mir-tagged? term MIR-IF-TAG)
     (let ((test (mir-cp0-atom (mir-if-test term) env)))
       (cond
         ((mir-const-false? test) (mir-cp0-term (mir-if-else term) env))
         ((mir-const-truthy? test) (mir-cp0-term (mir-if-then term) env))
         (else
          (let ((t-branch (mir-cp0-term (mir-if-then term) env))
                (e-branch (mir-cp0-term (mir-if-else term) env)))
            (if (and (not (sym-atom? test))
                     (mir-term-equal? t-branch e-branch))
                t-branch
                (mir-if test t-branch e-branch)))))))
    ((mir-tagged? term MIR-CALL-TAG)
     (let ((fn (mir-cp0-callee-atom (mir-call-fn term) env)))
       (mir-call fn (mir-cp0-call-args fn (mir-call-args term) env))))
    ((mir-tagged? term MIR-LETREC-TAG)
     (let ((inner-env (mir-env-shadow-bindings (mir-letrec-bindings term) env)))
       (mir-letrec (mir-letrec-kind term)
         (mir-cp0-bindings (mir-letrec-bindings term) inner-env)
         (mir-cp0-term (mir-letrec-body term) inner-env))))
    ((mir-tagged? term MIR-MARK-TAG)
     (mir-with-mark (mir-cp0-atom (mir-mark-key term) env)
                    (mir-cp0-atom (mir-mark-val term) env)
                    (mir-cp0-term (mir-mark-body term) env)))
    ((mir-tagged? term MIR-SEQ-TAG)
     (let ((s (mir-cp0-simple (mir-seq-simple term) env))
           (next (mir-cp0-term (mir-seq-next term) env)))
       (if (mir-simple-pure? s) next (mir-seq s next))))
    (else term)))

; Collect all set!-targeted names across the entire module.
(define (mir-collect-sets-simple s acc)
  (cond
    ((mir-tagged? s MIR-SET-TAG)
     (let ((sym (mir-set-sym s)))
       (if (sym-atom? sym) (cons (cdr sym) acc) acc)))
    ((mir-tagged? s MIR-LAMBDA-TAG)
     (mir-collect-sets-term (mir-lambda-body s) acc))
    (else acc)))

(define (mir-collect-sets-bindings bs acc)
  (if (null? bs)
      acc
      (mir-collect-sets-bindings (cdr bs)
        (mir-collect-sets-term (cdr (car bs)) acc))))

(define (mir-collect-sets-term term acc)
  (cond
    ((mir-tagged? term MIR-LET-TAG)
     (mir-collect-sets-term (mir-let-body term)
       (mir-collect-sets-simple (mir-let-rhs term) acc)))
    ((mir-tagged? term MIR-JOIN-TAG)
     (mir-collect-sets-term (mir-join-body term)
       (mir-collect-sets-term (mir-join-jbody term) acc)))
    ((mir-tagged? term MIR-IF-TAG)
     (mir-collect-sets-term (mir-if-else term)
       (mir-collect-sets-term (mir-if-then term) acc)))
    ((mir-tagged? term MIR-LETREC-TAG)
     (mir-collect-sets-term (mir-letrec-body term)
       (mir-collect-sets-bindings (mir-letrec-bindings term) acc)))
    ((mir-tagged? term MIR-MARK-TAG)
     (mir-collect-sets-term (mir-mark-body term) acc))
    ((mir-tagged? term MIR-SEQ-TAG)
     (mir-collect-sets-term (mir-seq-next term)
       (mir-collect-sets-simple (mir-seq-simple term) acc)))
    (else acc)))

(define (mir-collect-sets-fns fns acc)
  (if (null? fns)
      acc
      (mir-collect-sets-fns (cdr fns)
        (mir-collect-sets-term (mir-fn-body (car fns)) acc))))

(define (mir-collect-sets-inits inits acc)
  (if (null? inits)
      acc
      (let ((item (car inits)))
        (mir-collect-sets-inits (cdr inits)
          (mir-collect-sets-term
            (if (mir-tagged? item MIR-INIT-GLOBAL-TAG)
                (car (cdr (cdr item)))
                (car (cdr item)))
            acc)))))

; Only number? and null? globals are statically emitted in .data before any
; initializer runs, so propagating them is sound even if a function runs
; during an earlier top-level initializer.
(define (mir-static-global-const? atom)
  (if (number? atom) #t (null? atom)))

(define (mir-collect-const-globals inits mutated acc)
  (if (null? inits)
      acc
      (let ((item (car inits)))
        (if (mir-tagged? item MIR-INIT-GLOBAL-TAG)
            (let ((name (car (cdr item)))
                  (term (car (cdr (cdr item)))))
              (if (if (not (string-member? name mutated))
                      (if (mir-tagged? term MIR-RET-TAG)
                          (mir-static-global-const? (mir-return-atom term))
                          #f)
                      #f)
                  (mir-collect-const-globals (cdr inits) mutated
                    (cons (cons name (mir-return-atom term)) acc))
                  (mir-collect-const-globals (cdr inits) mutated acc)))
            (mir-collect-const-globals (cdr inits) mutated acc)))))

(define (mir-cp0-fns fns global-env)
  (if (null? fns)
      ()
      (let ((fn (car fns)))
        (let ((fn-env (mir-env-shadow-params (mir-fn-params fn) global-env)))
          (let ((body (mir-cp0-term (mir-fn-body fn) fn-env)))
            (cons (make-mir-fn (mir-fn-name fn) (mir-fn-params fn)
                               (mir-fn-vis fn) (mir-compute-effects body) body)
                  (mir-cp0-fns (cdr fns) global-env)))))))

(define (mir-cp0-inits inits global-env)
  (if (null? inits)
      ()
      (let ((item (car inits)))
        (cons
          (if (mir-tagged? item MIR-INIT-GLOBAL-TAG)
              (make-mir-init-global (car (cdr item))
                (mir-cp0-term (car (cdr (cdr item))) global-env))
              (make-mir-init-expr (mir-cp0-term (car (cdr item)) global-env)))
          (mir-cp0-inits (cdr inits) global-env)))))

(define (mir-cp0-module mod)
  (let ((fns (mir-module-functions mod))
        (inits (mir-module-inits mod)))
    (let ((mutated (mir-collect-sets-inits inits
                     (mir-collect-sets-fns fns ()))))
      (let ((global-env (mir-collect-const-globals inits mutated
                          (if (cell-get MIR-ALLOW-BARE-PRIMS)
                              (nplm-ipo-consts-list)
                              ()))))
        (make-mir-module
          (mir-module-id mod)
          (mir-module-kind mod)
          (mir-module-globals mod)
          (mir-cp0-fns fns global-env)
          (mir-cp0-inits inits global-env))))))
