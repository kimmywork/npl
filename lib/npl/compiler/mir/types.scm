; Dominator Tag/Type & Value Range Propagation over NPL-MIR (P2.2 + Wave 4A).
;
; Tracks immutable local variable types (including fixnum/flonum) and simple
; value-range facts (non-negative fixnums, bytevector/vector length aliases,
; bounded indices i < (length c), mutable fresh containers, u8 byte values).
; Folds dominated predicates, eliminates dead branches, specializes fixnum
; comparisons (%fx<, ...), and lowers bounds-proven vector/bytevector accessors
; to zero-check %unsafe-* intrinsics.

(define (mir-penv-invalidate name penv)
  (if (null? penv)
      ()
      (let ((entry (car penv))
            (rest (mir-penv-invalidate name (cdr penv))))
        (let ((k (car entry))
              (v (cdr entry)))
          (if (string=? k name)
              rest
              (if (and v (pair? v))
                  (let ((tag (car v)))
                    (cond
                      ((eq? tag 'pred)
                       (if (string=? (cdr (cdr v)) name)
                           (cons (cons k #f) rest)
                           (cons entry rest)))
                      ((eq? tag 'cmp)
                       (let ((a (car (cdr (cdr v))))
                             (b (cdr (cdr (cdr v)))))
                         (if (or (and (sym-atom? a) (string=? (cdr a) name))
                                 (and (sym-atom? b) (string=? (cdr b) name)))
                             (cons (cons k #f) rest)
                             (cons entry rest))))
                      (else (cons entry rest))))
                  (cons entry rest)))))))

(define (mir-penv-shadow-params params penv)
  (cond
    ((null? params) penv)
    ((sym-atom? params)
     (cons (cons (cdr params) #f) (mir-penv-invalidate (cdr params) penv)))
    ((pair? params)
     (let ((nm (cdr (car params))))
       (mir-penv-shadow-params (cdr params)
         (cons (cons nm #f) (mir-penv-invalidate nm penv)))))
    (else penv)))

(define (mir-penv-shadow-bindings bs penv)
  (if (null? bs)
      penv
      (let ((nm (car (car bs))))
        (mir-penv-shadow-bindings (cdr bs)
          (cons (cons nm #f) (mir-penv-invalidate nm penv))))))

; ---- Value Range Environment (renv) ----

(define (mir-renv-entry-mentions? entry name)
  (let ((tag (car entry)) (val (cdr entry)))
    (if (or (eq? tag 'len-of) (eq? tag 'lt-len))
        (or (string=? (car val) name) (string=? (cdr val) name))
        (string=? val name))))

(define (mir-renv-invalidate name renv)
  (if (null? renv)
      ()
      (if (mir-renv-entry-mentions? (car renv) name)
          (mir-renv-invalidate name (cdr renv))
          (cons (car renv) (mir-renv-invalidate name (cdr renv))))))

(define (mir-renv-shadow-params params renv)
  (cond
    ((null? params) renv)
    ((sym-atom? params) (mir-renv-invalidate (cdr params) renv))
    ((pair? params)
     (mir-renv-shadow-params (cdr params)
       (mir-renv-invalidate (cdr (car params)) renv)))
    (else renv)))

(define (mir-renv-shadow-bindings bs renv)
  (if (null? bs)
      renv
      (mir-renv-shadow-bindings (cdr bs)
        (mir-renv-invalidate (car (car bs)) renv))))

(define (mir-renv-has-flag? tag name renv)
  (if (null? renv)
      #f
      (let ((e (car renv)))
        (if (and (eq? (car e) tag) (string? (cdr e)) (string=? (cdr e) name))
            #t
            (mir-renv-has-flag? tag name (cdr renv))))))

(define (mir-renv-len-of name renv)
  (if (null? renv)
      #f
      (let ((e (car renv)))
        (if (and (eq? (car e) 'len-of) (string=? (car (cdr e)) name))
            (cdr (cdr e))
            (mir-renv-len-of name (cdr renv))))))

(define (mir-renv-lt-len? idx-name container-name renv)
  (if (null? renv)
      #f
      (let ((e (car renv)))
        (if (and (eq? (car e) 'lt-len)
                 (string=? (car (cdr e)) idx-name)
                 (string=? (cdr (cdr e)) container-name))
            #t
            (mir-renv-lt-len? idx-name container-name (cdr renv))))))

(define MIR-FIXNUM-MIN -2305843009213693952)
(define MIR-FIXNUM-MAX 2305843009213693951)

(define (mir-fixnum-literal? atom)
  (and (number? atom) (npl_integer_p atom) (not (npl_inexact_p atom))
       (>= atom MIR-FIXNUM-MIN) (<= atom MIR-FIXNUM-MAX)))

(define (mir-range-nonneg? atom renv)
  (cond
    ((mir-fixnum-literal? atom) (>= atom 0))
    ((sym-atom? atom)
     (or (mir-renv-has-flag? 'nonneg (cdr atom) renv)
         (mir-renv-has-flag? 'u8 (cdr atom) renv)))
    (else #f)))

(define (mir-range-u8? atom renv)
  (cond
    ((mir-fixnum-literal? atom) (and (>= atom 0) (<= atom 255)))
    ((sym-atom? atom) (mir-renv-has-flag? 'u8 (cdr atom) renv))
    (else #f)))

(define (mir-range-mutable? atom renv)
  (and (sym-atom? atom) (mir-renv-has-flag? 'mutable (cdr atom) renv)))

(define (mir-range-in-bounds? container idx tenv renv)
  (and (sym-atom? container)
       (sym-atom? idx)
       (let ((ti (mir-atom-type idx tenv)))
         (and ti (string=? ti "fixnum")))
       (mir-range-nonneg? idx renv)
       (mir-renv-lt-len? (cdr idx) (cdr container) renv)))

; ---- Type Lattice & Primitives ----

(define (mir-atom-type atom tenv)
  (cond
    ((number? atom)
     (cond
       ((mir-fixnum-literal? atom) "fixnum")
       ((and (npl_inexact_p atom) (not (npl_complex_p atom))) "flonum")
       (else "number")))
    ((null? atom) "null")
    ((mir-tagged? atom 108) "true")
    ((mir-tagged? atom 109) "false")
    ((mir-tagged? atom 101) "string")
    ((mir-tagged? atom 102) "char")
    ((mir-tagged? atom 103) "symbol")
    ((mir-tagged? atom 104) "bytevector")
    ((mir-tagged? atom 205) "keyword")
    ((sym-atom? atom) (string-assoc-value (cdr atom) tenv))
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
    ((string=? target "number")
     (or (string=? ty "number") (string=? ty "fixnum") (string=? ty "flonum")))
    (else (string=? ty target))))

(define (mir-fx-cmp-op fop)
  (cond
    ((string=? fop "<") "%fx<")
    ((string=? fop "<=") "%fx<=")
    ((string=? fop "=") "%fx=")
    ((string=? fop ">") "%fx>")
    ((string=? fop ">=") "%fx>=")
    (else #f)))

(define (mir-type-fold-prim op args tenv renv)
  (let ((fop (mir-canonical-fold-op op)))
    (cond
      ; 1-arg primitives
      ((and (pair? args) (null? (cdr args)))
       (let* ((a (car args)) (ty (mir-atom-type a tenv)))
         (if ty
             (cond
               ((string=? fop "not")
                (cond
                  ((string=? ty "false") (cons 108 ()))
                  ((mir-type-truthy? ty) (cons 109 ()))
                  (else (mir-prim op args))))
               ((and (cell-get MIR-STACK-OPS-ACTIVE)
                     (string=? fop "car") (string=? ty "pair"))
                (mir-prim "%unsafe-car" args))
               ((and (cell-get MIR-STACK-OPS-ACTIVE)
                     (string=? fop "cdr") (string=? ty "pair"))
                (mir-prim "%unsafe-cdr" args))
               ((and (cell-get MIR-STACK-OPS-ACTIVE)
                     (string=? fop "vector-length") (string=? ty "vector"))
                (mir-prim "%unsafe-vector-length" args))
               ((and (cell-get MIR-STACK-OPS-ACTIVE)
                     (string=? fop "bytevector-length") (string=? ty "bytevector"))
                (mir-prim "%unsafe-bytevector-length" args))
               (else
                (let ((target (mir-pred-target-type fop)))
                  (if target
                      (if (mir-type-matches-pred? ty target)
                          (cons 108 ())
                          (cons 109 ()))
                      (mir-prim op args)))))
             (mir-prim op args))))
      ; 2-arg primitives: %fx* comparisons and %unsafe-*-ref
      ((and (cell-get MIR-STACK-OPS-ACTIVE)
            (pair? args) (pair? (cdr args)) (null? (cdr (cdr args))))
       (let ((a (car args)) (b (car (cdr args))))
         (let ((fxop (mir-fx-cmp-op fop)))
           (cond
             ((and fxop
                   (let ((ta (mir-atom-type a tenv)) (tb (mir-atom-type b tenv)))
                     (and ta tb (string=? ta "fixnum") (string=? tb "fixnum"))))
              (mir-prim fxop args))
             ((and (string=? fop "vector-ref")
                   (let ((ta (mir-atom-type a tenv)))
                     (and ta (string=? ta "vector")))
                   (mir-range-in-bounds? a b tenv renv))
              (mir-prim "%unsafe-vector-ref" args))
             ((and (string=? fop "bytevector-u8-ref")
                   (let ((ta (mir-atom-type a tenv)))
                     (and ta (string=? ta "bytevector")))
                   (mir-range-in-bounds? a b tenv renv))
              (mir-prim "%unsafe-bytevector-u8-ref" args))
             (else (mir-prim op args))))))
      ; 3-arg primitives: %unsafe-*-set!
      ((and (cell-get MIR-STACK-OPS-ACTIVE)
            (pair? args) (pair? (cdr args)) (pair? (cdr (cdr args)))
            (null? (cdr (cdr (cdr args)))))
       (let ((c (car args)) (i (car (cdr args))) (v (car (cdr (cdr args)))))
         (cond
           ((and (string=? fop "vector-set!")
                 (let ((tc (mir-atom-type c tenv)))
                   (and tc (string=? tc "vector")))
                 (mir-range-mutable? c renv)
                 (mir-range-in-bounds? c i tenv renv))
            (mir-prim "%unsafe-vector-set!" args))
           ((and (string=? fop "bytevector-u8-set!")
                 (let ((tc (mir-atom-type c tenv)))
                   (and tc (string=? tc "bytevector")))
                 (mir-range-mutable? c renv)
                 (mir-range-in-bounds? c i tenv renv)
                 (mir-range-u8? v renv))
            (mir-prim "%unsafe-bytevector-u8-set!" args))
           (else (mir-prim op args)))))
      (else (mir-prim op args)))))

(define (mir-prim-result-type op)
  (cond
    ((or (string=? op "cons") (string=? op "npl_cons") (string=? op "%stack-cons"))
     "pair")
    ((or (string=? op "vector") (string=? op "make-vector") (string=? op "%stack-vector"))
     "vector")
    ((string=? op "make-bytevector") "bytevector")
    ((or (string=? op "make-string") (string=? op "string-append") (string=? op "substring"))
     "string")
    ((or (string=? op "vector-length") (string=? op "%unsafe-vector-length")
         (string=? op "string-length") (string=? op "bytevector-length")
         (string=? op "%unsafe-bytevector-length") (string=? op "bytevector-u8-ref")
         (string=? op "%unsafe-bytevector-u8-ref") (string=? op "char->integer"))
     "fixnum")
    ((mir-pred-target-type op) "boolean")
    ((or (string=? op "not") (string=? op "eq?") (string=? op "eqv?")
         (string=? op "=") (string=? op "<") (string=? op "<=")
         (string=? op ">") (string=? op ">=") (string=? op "string=?")
         (string=? op "%fx=") (string=? op "%fx<") (string=? op "%fx<=")
         (string=? op "%fx>") (string=? op "%fx>="))
     "boolean")
    (else #f)))

(define (mir-simple-result-type s tenv)
  (cond
    ((mir-atom? s) (mir-atom-type s tenv))
    ((mir-tagged? s MIR-LAMBDA-TAG) "procedure")
    ((mir-tagged? s MIR-PRIM-TAG) (mir-prim-result-type (mir-prim-op s)))
    ((and (mir-tagged? s MIR-CALL-VAL-TAG) (sym-atom? (mir-call-val-fn s)))
     (nplm-ipo-ret-type (cdr (mir-call-val-fn s))))
    (else #f)))

; Record range facts produced by a binding `var = rhs`.
(define (mir-record-range-facts var rhs renv)
  (let ((base (mir-renv-invalidate var renv)))
    (cond
      ((mir-fixnum-literal? rhs)
       (let ((r1 (if (>= rhs 0) (cons (cons 'nonneg var) base) base)))
         (if (and (>= rhs 0) (<= rhs 255)) (cons (cons 'u8 var) r1) r1)))
      ((mir-tagged? rhs MIR-PRIM-TAG)
       (let ((op (mir-prim-op rhs)) (args (mir-prim-args rhs)))
         (cond
           ((or (string=? op "make-vector") (string=? op "vector")
                (string=? op "make-bytevector"))
            (cons (cons 'mutable var) base))
           ((or (string=? op "bytevector-u8-ref") (string=? op "%unsafe-bytevector-u8-ref"))
            (cons (cons 'u8 var) (cons (cons 'nonneg var) base)))
           ((or (string=? op "vector-length") (string=? op "%unsafe-vector-length")
                (string=? op "bytevector-length") (string=? op "%unsafe-bytevector-length"))
            (let ((r1 (cons (cons 'nonneg var) base)))
              (if (and (pair? args) (null? (cdr args)) (sym-atom? (car args))
                       (not (mir-assigned? (cdr (car args)))))
                  (cons (cons 'len-of (cons var (cdr (car args)))) r1)
                  r1)))
           ((or (string=? op "string-length") (string=? op "char->integer"))
            (cons (cons 'nonneg var) base))
           (else base))))
      (else base))))

(define (mir-types-simple s tenv penv renv)
  (cond
    ((mir-tagged? s MIR-PRIM-TAG)
     (mir-type-fold-prim (mir-prim-op s) (mir-prim-args s) tenv renv))
    ((mir-tagged? s MIR-LAMBDA-TAG)
     (let ((ps (mir-lambda-params s)))
       (mir-lambda ps
         (mir-types-term (mir-lambda-body s)
           (mir-env-shadow-params ps tenv)
           (mir-penv-shadow-params ps penv)
           (mir-renv-shadow-params ps renv)))))
    (else s)))

(define (mir-types-bindings bs tenv penv renv)
  (if (null? bs)
      ()
      (cons (cons (car (car bs)) (mir-types-term (cdr (car bs)) tenv penv renv))
            (mir-types-bindings (cdr bs) tenv penv renv))))

(define (mir-cmp-fact-op op)
  (let ((fop (mir-canonical-fold-op op)))
    (cond
      ((or (string=? fop "<") (string=? fop "%fx<")) "<")
      ((or (string=? fop "<=") (string=? fop "%fx<=")) "<=")
      ((or (string=? fop ">") (string=? fop "%fx>")) ">")
      ((or (string=? fop ">=") (string=? fop "%fx>=")) ">=")
      (else #f))))

(define (mir-record-pred-fact var rhs tenv penv)
  (if (mir-tagged? rhs MIR-PRIM-TAG)
      (let ((op (mir-prim-op rhs))
            (args (mir-prim-args rhs)))
        (cond
          ((and (pair? args) (null? (cdr args)) (sym-atom? (car args)))
           (let ((arg-name (cdr (car args))))
             (if (and (or (mir-pred-target-type op) (string=? op "not"))
                      (pair? (string-assoc arg-name tenv))
                      (not (mir-assigned? arg-name)))
                 (cons (cons var (cons 'pred (cons op arg-name))) penv)
                 (cons (cons var #f) (mir-penv-invalidate var penv)))))
          ((and (pair? args) (pair? (cdr args)) (null? (cdr (cdr args)))
                (mir-cmp-fact-op op))
           (let ((cop (mir-cmp-fact-op op))
                 (a (car args)) (b (car (cdr args))))
             (if (and (or (not (sym-atom? a)) (not (mir-assigned? (cdr a))))
                      (or (not (sym-atom? b)) (not (mir-assigned? (cdr b)))))
                 (cons (cons var (cons 'cmp (cons cop (cons a b)))) penv)
                 (cons (cons var #f) (mir-penv-invalidate var penv)))))
          (else (cons (cons var #f) penv))))
      (cons (cons var #f) penv)))

; Refine renv given a comparison fact `(cop a b)` known to hold (truthy? = #t)
; or fail (truthy? = #f).
(define (mir-refine-renv-cmp cop a b truthy? renv)
  (let ((eff-op
          (if truthy?
              cop
              (cond
                ((string=? cop "<") ">=")
                ((string=? cop "<=") ">")
                ((string=? cop ">") "<=")
                (else "<")))))
    (cond
      ; i < len  or  len > i
      ((and (string=? eff-op "<") (sym-atom? a) (sym-atom? b))
       (let ((c (mir-renv-len-of (cdr b) renv)))
         (if c (cons (cons 'lt-len (cons (cdr a) c)) renv) renv)))
      ((and (string=? eff-op ">") (sym-atom? a) (sym-atom? b))
       (let ((c (mir-renv-len-of (cdr a) renv)))
         (if c (cons (cons 'lt-len (cons (cdr b) c)) renv) renv)))
      ; x >= 0, x > -1, 0 <= x, -1 < x
      ((and (string=? eff-op ">=") (sym-atom? a) (mir-fixnum-literal? b) (>= b 0))
       (cons (cons 'nonneg (cdr a)) renv))
      ((and (string=? eff-op ">") (sym-atom? a) (mir-fixnum-literal? b) (>= b -1))
       (cons (cons 'nonneg (cdr a)) renv))
      ((and (string=? eff-op "<=") (mir-fixnum-literal? a) (>= a 0) (sym-atom? b))
       (cons (cons 'nonneg (cdr b)) renv))
      ((and (string=? eff-op "<") (mir-fixnum-literal? a) (>= a -1) (sym-atom? b))
       (cons (cons 'nonneg (cdr b)) renv))
      (else renv))))

; Collect uniform static type across all (mir-jump jid arg) in term.
; Returns 'none (no jumps), a type string, or #f (mixed/unknown).
(define (mir-join-merge-type t1 t2)
  (cond
    ((eq? t1 'none) t2)
    ((eq? t2 'none) t1)
    ((and (string? t1) (string? t2) (string=? t1 t2)) t1)
    (else #f)))

(define (mir-join-jump-type jid term tenv)
  (cond
    ((mir-tagged? term MIR-JUMP-TAG)
     (if (string=? jid (mir-jump-id term))
         (mir-atom-type (mir-jump-arg term) tenv)
         'none))
    ((mir-tagged? term MIR-LET-TAG)
     (let* ((var (mir-let-var term))
            (rhs (mir-let-rhs term))
            (body (mir-let-body term))
            (ty (if (mir-var-set-in-term? var body) #f (mir-simple-result-type rhs tenv))))
       (mir-join-jump-type jid body (cons (cons var ty) tenv))))
    ((mir-tagged? term MIR-JOIN-TAG)
     (mir-join-merge-type
       (mir-join-jump-type jid (mir-join-jbody term)
                           (cons (cons (mir-join-param term) #f) tenv))
       (if (string=? jid (mir-join-id term))
           'none
           (mir-join-jump-type jid (mir-join-body term) tenv))))
    ((mir-tagged? term MIR-IF-TAG)
     (mir-join-merge-type
       (mir-join-jump-type jid (mir-if-then term) tenv)
       (mir-join-jump-type jid (mir-if-else term) tenv)))
    ((mir-tagged? term MIR-LETREC-TAG)
     (let ((inner-t (mir-env-shadow-bindings (mir-letrec-bindings term) tenv)))
       (mir-join-jump-type jid (mir-letrec-body term) inner-t)))
    ((mir-tagged? term MIR-MARK-TAG)
     (mir-join-jump-type jid (mir-mark-body term) tenv))
    ((mir-tagged? term MIR-SEQ-TAG)
     (mir-join-jump-type jid (mir-seq-next term) tenv))
    (else 'none)))

(define (mir-types-term term tenv penv renv)
  (cond
    ((mir-tagged? term MIR-LET-TAG)
     (let ((var (mir-let-var term))
           (rhs (mir-types-simple (mir-let-rhs term) tenv penv renv))
           (body (mir-let-body term)))
       (let ((mutable (mir-var-set-in-term? var body)))
         (let ((rhs-ty (if mutable #f (mir-simple-result-type rhs tenv))))
           (let ((next-tenv (cons (cons var rhs-ty) tenv))
                 (next-penv (if mutable
                                (cons (cons var #f) penv)
                                (mir-record-pred-fact var rhs tenv (mir-penv-invalidate var penv))))
                 (next-renv (if mutable
                                (mir-renv-invalidate var renv)
                                (mir-record-range-facts var rhs renv))))
             (mir-let var rhs (mir-types-term body next-tenv next-penv next-renv)))))))
    ((mir-tagged? term MIR-JOIN-TAG)
     (let* ((jid (mir-join-id term))
            (param (mir-join-param term))
            (opt-body (mir-types-term (mir-join-body term) tenv penv renv))
            (jty-raw (mir-join-jump-type jid opt-body tenv))
            (jty (if (string? jty-raw) jty-raw #f)))
       (mir-let-join jid param
         (mir-types-term (mir-join-jbody term)
           (cons (cons param jty) tenv)
           (cons (cons param #f) (mir-penv-invalidate param penv))
           (mir-renv-invalidate param renv))
         opt-body)))
    ((mir-tagged? term MIR-IF-TAG)
     (let ((test (mir-if-test term))
           (then-t (mir-if-then term))
           (else-t (mir-if-else term)))
       (let ((tty (mir-atom-type test tenv)))
         (cond
           ((if tty (string=? tty "false") #f)
            (mir-types-term else-t tenv penv renv))
           ((mir-type-truthy? tty)
            (mir-types-term then-t tenv penv renv))
           (else
            (let ((fact (if (sym-atom? test)
                            (string-assoc-value (cdr test) penv)
                            #f)))
              (let ((then-tenv
                      (if (and fact (eq? (car fact) 'pred)
                               (mir-pred-target-type (car (cdr fact))))
                          (cons (cons (cdr (cdr fact))
                                      (mir-pred-target-type (car (cdr fact))))
                                tenv)
                          tenv))
                    (else-tenv
                      (if (and fact (eq? (car fact) 'pred)
                               (string=? (car (cdr fact)) "not"))
                          (let ((inner (string-assoc-value (cdr (cdr fact)) penv)))
                            (if (and inner (eq? (car inner) 'pred)
                                     (mir-pred-target-type (car (cdr inner))))
                                (cons (cons (cdr (cdr inner))
                                            (mir-pred-target-type (car (cdr inner))))
                                      tenv)
                                tenv))
                          tenv))
                    (then-renv
                      (cond
                        ((and fact (eq? (car fact) 'cmp))
                         (let ((c (cdr fact)))
                           (mir-refine-renv-cmp (car c) (car (cdr c)) (cdr (cdr c)) #t renv)))
                        ((and fact (eq? (car fact) 'pred) (string=? (car (cdr fact)) "not"))
                         (let ((inner (string-assoc-value (cdr (cdr fact)) penv)))
                           (if (and inner (eq? (car inner) 'cmp))
                               (let ((c (cdr inner)))
                                 (mir-refine-renv-cmp (car c) (car (cdr c)) (cdr (cdr c)) #f renv))
                               renv)))
                        (else renv)))
                    (else-renv
                      (cond
                        ((and fact (eq? (car fact) 'cmp))
                         (let ((c (cdr fact)))
                           (mir-refine-renv-cmp (car c) (car (cdr c)) (cdr (cdr c)) #f renv)))
                        ((and fact (eq? (car fact) 'pred) (string=? (car (cdr fact)) "not"))
                         (let ((inner (string-assoc-value (cdr (cdr fact)) penv)))
                           (if (and inner (eq? (car inner) 'cmp))
                               (let ((c (cdr inner)))
                                 (mir-refine-renv-cmp (car c) (car (cdr c)) (cdr (cdr c)) #t renv))
                               renv)))
                        (else renv))))
                (mir-if test
                  (mir-types-term then-t then-tenv penv then-renv)
                  (mir-types-term else-t else-tenv penv else-renv)))))))))
    ((mir-tagged? term MIR-LETREC-TAG)
     (let ((bs (mir-letrec-bindings term)))
       (let ((inner-t (mir-env-shadow-bindings bs tenv))
             (inner-p (mir-penv-shadow-bindings bs penv))
             (inner-r (mir-renv-shadow-bindings bs renv)))
         (mir-letrec (mir-letrec-kind term)
           (mir-types-bindings bs inner-t inner-p inner-r)
           (mir-types-term (mir-letrec-body term) inner-t inner-p inner-r)))))
    ((mir-tagged? term MIR-MARK-TAG)
     (mir-with-mark (mir-mark-key term) (mir-mark-val term)
       (mir-types-term (mir-mark-body term) tenv penv renv)))
    ((mir-tagged? term MIR-SEQ-TAG)
     (mir-seq (mir-types-simple (mir-seq-simple term) tenv penv renv)
              (mir-types-term (mir-seq-next term) tenv penv renv)))
    (else term)))

(define (mir-types-fns fns)
  (if (null? fns)
      ()
      (let ((fn (car fns)))
        (let ((body (mir-types-term (mir-fn-body fn)
                      (mir-env-shadow-params (mir-fn-params fn) ()) () ())))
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
                (mir-types-term (car (cdr (cdr item))) () () ()))
              (make-mir-init-expr (mir-types-term (car (cdr item)) () () ())))
          (mir-types-inits (cdr inits))))))

(define (mir-types-module mod)
  (make-mir-module
    (mir-module-id mod)
    (mir-module-kind mod)
    (mir-module-globals mod)
    (mir-types-fns (mir-module-functions mod))
    (mir-types-inits (mir-module-inits mod))))
