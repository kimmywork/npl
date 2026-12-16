; Verify (npl compiler mir-effects) standalone library:
; MIR constructors/accessors, bitmask ops, and call effect analysis.
(import (scheme base)
        (npl test)
        (npl compiler mir-effects))

(test-begin "compiler-mir-effects")

; Tags & effect constants
(test-assert "tags-distinct"
  (and (number? MIR-MOD-TAG) (number? MIR-RET-TAG) (number? MIR-LET-TAG)
       (number? MIR-JOIN-TAG) (number? MIR-JUMP-TAG) (number? MIR-IF-TAG)
       (number? MIR-CALL-TAG) (number? MIR-LETREC-TAG) (number? MIR-MARK-TAG)
       (number? MIR-SEQ-TAG) (number? MIR-PRIM-TAG) (number? MIR-LAMBDA-TAG)
       (number? MIR-SET-TAG) (number? MIR-CALL-VAL-TAG)
       (number? MIR-INIT-GLOBAL-TAG) (number? MIR-INIT-EXPR-TAG)))
(test-assert "eff-consts"
  (and (= MIR-EFF-PURE 0)
       (mir-eff-bit? MIR-EFF-ALL MIR-EFF-CONT)
       (mir-eff-bit? MIR-EFF-ALL MIR-EFF-MARKS)
       (mir-eff-bit? MIR-EFF-ALLOC-RAISES MIR-EFF-ALLOC)
       (mir-eff-bit? MIR-EFF-ALLOC-RAISES MIR-EFF-RAISES)
       (mir-eff-bit? MIR-EFF-READ-RAISES MIR-EFF-READ)
       (not (mir-eff-bit? MIR-EFF-ALLOC-RAISES MIR-EFF-WRITE))))
(test-equal "eff-or" MIR-EFF-READ-RAISES (mir-eff-or MIR-EFF-READ MIR-EFF-RAISES))

; Predicates
(test-assert "mir-tagged?" (mir-tagged? (mir-return 1) MIR-RET-TAG))
(test-assert "mir-atom?" (and (mir-atom? '(100 . "x")) (not (mir-atom? (mir-return 1)))))
(test-assert "mir-const-false?" (not (mir-const-false? '(100 . "x"))))
(test-assert "mir-const-truthy?" (not (mir-const-truthy? '(100 . "x"))))

; Module, function & init constructors/accessors
(let* ((ret (mir-return '(100 . "x")))
       (fn (make-mir-fn "f" '((100 . "x")) 'public MIR-EFF-PURE ret))
       (ig (make-mir-init-global "g" ret))
       (ie (make-mir-init-expr ret))
       (mod (make-mir-module "m" 'program (list ig) (list fn) (list ie))))
  (test-equal "mod-id" "m" (mir-module-id mod))
  (test-equal "mod-kind" 'program (mir-module-kind mod))
  (test-equal "mod-globals-len" 1 (length (mir-module-globals mod)))
  (test-equal "mod-fns-len" 1 (length (mir-module-functions mod)))
  (test-equal "mod-inits-len" 1 (length (mir-module-inits mod)))
  (test-equal "fn-name" "f" (mir-fn-name fn))
  (test-equal "fn-params-len" 1 (length (mir-fn-params fn)))
  (test-equal "fn-vis" 'public (mir-fn-vis fn))
  (test-equal "fn-effects" MIR-EFF-PURE (mir-fn-effects fn))
  (test-assert "fn-body" (mir-tagged? (mir-fn-body fn) MIR-RET-TAG))
  (test-equal "ret-atom" '(100 . "x") (mir-return-atom ret)))

; Term & simple constructors/accessors
(let* ((p (mir-prim "cons" '(1 2)))
       (lam (mir-lambda '((101 . "y")) (mir-return '(101 . "y"))))
       (st (mir-set "g" 1))
       (cv (mir-call-val '(100 . "f") '(1)))
       (lt (mir-let "p" p (mir-return '(100 . "p"))))
       (jn (mir-let-join "j" "a" (mir-return '(102 . "a")) (mir-jump "j" 1)))
       (jmp (mir-jump "j" 1))
       (br (mir-if #t (mir-return 1) (mir-return 2)))
       (cl (mir-call '(100 . "f") '(1)))
       (lr (mir-letrec 'rec (list (cons "x" lam)) (mir-return 0)))
       (mk (mir-with-mark 'k 'v (mir-return 1)))
       (sq (mir-seq st (mir-return 0))))
  (test-equal "prim-op" "cons" (mir-prim-op p))
  (test-equal "prim-args" '(1 2) (mir-prim-args p))
  (test-assert "prim-pure?" (and (mir-prim-pure? "not") (not (mir-prim-pure? "vector-set!"))))
  (test-assert "simple?" (and (mir-simple? p) (mir-simple? lam) (mir-simple? st) (mir-simple? cv)))
  (test-equal "lambda-params" 1 (length (mir-lambda-params lam)))
  (test-assert "lambda-body" (mir-tagged? (mir-lambda-body lam) MIR-RET-TAG))
  (test-equal "set-sym" "g" (mir-set-sym st))
  (test-equal "set-val" 1 (mir-set-val st))
  (test-equal "cv-fn" '(100 . "f") (mir-call-val-fn cv))
  (test-equal "cv-args" '(1) (mir-call-val-args cv))
  (test-equal "let-var" "p" (mir-let-var lt))
  (test-assert "let-rhs" (mir-tagged? (mir-let-rhs lt) MIR-PRIM-TAG))
  (test-assert "let-body" (mir-tagged? (mir-let-body lt) MIR-RET-TAG))
  (test-equal "join-id" "j" (mir-join-id jn))
  (test-equal "join-param" "a" (mir-join-param jn))
  (test-assert "join-jbody" (mir-tagged? (mir-join-jbody jn) MIR-RET-TAG))
  (test-assert "join-body" (mir-tagged? (mir-join-body jn) MIR-JUMP-TAG))
  (test-equal "jump-id" "j" (mir-jump-id jmp))
  (test-equal "jump-arg" 1 (mir-jump-arg jmp))
  (test-equal "if-test" #t (mir-if-test br))
  (test-assert "if-then" (mir-tagged? (mir-if-then br) MIR-RET-TAG))
  (test-assert "if-else" (mir-tagged? (mir-if-else br) MIR-RET-TAG))
  (test-equal "call-fn" '(100 . "f") (mir-call-fn cl))
  (test-equal "call-args" '(1) (mir-call-args cl))
  (test-equal "letrec-kind" 'rec (mir-letrec-kind lr))
  (test-equal "letrec-bindings" 1 (length (mir-letrec-bindings lr)))
  (test-assert "letrec-body" (mir-tagged? (mir-letrec-body lr) MIR-RET-TAG))
  (test-equal "mark-key" 'k (mir-mark-key mk))
  (test-equal "mark-val" 'v (mir-mark-val mk))
  (test-assert "mark-body" (mir-tagged? (mir-mark-body mk) MIR-RET-TAG))
  (test-assert "seq-simple" (mir-tagged? (mir-seq-simple sq) MIR-SET-TAG))
  (test-assert "seq-next" (mir-tagged? (mir-seq-next sq) MIR-RET-TAG))
  (test-equal "simple-eff-alloc" MIR-EFF-ALLOC-SAFEPOINT (mir-simple-effects p))
  (test-equal "bindings-eff" MIR-EFF-PURE (mir-bindings-effects (list (cons "x" (mir-return 0)))))
  (test-equal "term-alloc" MIR-EFF-ALLOC-SAFEPOINT (mir-compute-effects lt))
  (test-equal "term-call-all" MIR-EFF-ALL (mir-compute-effects cl)))


(define (check name cond) (test-assert name cond))
; 1. Bitmask helpers backed by SRFI 178
(check "bit-alloc" (mir-eff-may-alloc? MIR-EFF-ALLOC-RAISES))
(check "bit-raises" (mir-eff-may-raise? MIR-EFF-ALLOC-RAISES))
(check "bit-safepoint" (mir-eff-may-safepoint? MIR-EFF-ALLOC-RAISES))
(check "bit-no-write" (not (mir-eff-may-write? MIR-EFF-ALLOC-RAISES)))
(check "bit-no-block" (not (mir-eff-may-block? MIR-EFF-ALLOC-RAISES)))
(check "bit-no-cont" (not (mir-eff-may-capture-cont? MIR-EFF-ALLOC-RAISES)))
(check "eff-or" (= (mir-eff-or MIR-EFF-READ MIR-EFF-RAISES) MIR-EFF-READ-RAISES))
(check "eff-or-idem" (= (mir-eff-or MIR-EFF-WRITE MIR-EFF-WRITE) MIR-EFF-WRITE))
(check "eff-all-255" (= MIR-EFF-ALL 255))

; 2. Primitive effect classification across all 5 call-effect dimensions
(check "prim-pure" (mir-eff-pure? (mir-prim-effects "pair?")))
(check "prim-cmp-raises-only"
       (and (mir-eff-may-raise? (mir-prim-effects "<"))
            (not (mir-eff-may-alloc? (mir-prim-effects "<")))
            (not (mir-eff-may-safepoint? (mir-prim-effects "<")))))
(check "prim-add-alloc-raises-safepoint"
       (and (mir-eff-may-alloc? (mir-prim-effects "+"))
            (mir-eff-may-raise? (mir-prim-effects "+"))
            (mir-eff-may-safepoint? (mir-prim-effects "+"))))
(check "prim-read-raises" (= (mir-prim-effects "car") MIR-EFF-READ-RAISES))
(check "prim-cons-alloc-safepoint"
       (and (mir-eff-may-alloc? (mir-prim-effects "cons"))
            (mir-eff-may-safepoint? (mir-prim-effects "cons"))
            (not (mir-eff-may-raise? (mir-prim-effects "cons")))))
(check "prim-make-vec" (= (mir-prim-effects "make-vector") MIR-EFF-ALLOC-RAISES))
(check "prim-write-raises" (= (mir-prim-effects "set-car!") MIR-EFF-WRITE-RAISES))
(check "prim-safepoint-poll"
       (let ((e (mir-prim-effects "npl_safepoint_poll")))
         (and (mir-eff-may-safepoint? e)
              (mir-eff-may-block? e)
              (not (mir-eff-may-alloc? e))
              (not (mir-eff-may-raise? e)))))
(check "prim-yield-blocks-safepoint"
       (let ((e (mir-prim-effects "virtual-thread-yield!")))
         (and (mir-eff-may-block? e)
              (mir-eff-may-safepoint? e)
              (mir-eff-may-raise? e))))
(check "prim-call-cc-cont"
       (let ((e (mir-prim-effects "call/cc")))
         (and (mir-eff-may-capture-cont? e)
              (mir-eff-may-safepoint? e))))
(check "prim-unknown-all" (= (mir-prim-effects "unknown_c_fn") MIR-EFF-ALL))

; 3. Direct, CPS, FFI, safepoint, and unknown call classification
(define known-env
  (list (cons "pure_leaf" MIR-EFF-PURE)
        (cons "alloc_leaf" MIR-EFF-ALLOC-SAFEPOINT)))

(define eff-direct-pure
  (mir-call-effects '(100 . "pure_leaf") known-env 'direct))
(check "direct-known-includes-entry-safepoint"
       (and (mir-eff-may-safepoint? eff-direct-pure)
            (not (mir-eff-may-alloc? eff-direct-pure))
            (not (mir-eff-may-raise? eff-direct-pure))
            (not (mir-eff-may-capture-cont? eff-direct-pure))))

(define eff-direct-alloc
  (mir-call-effects '(100 . "alloc_leaf") known-env 'direct))
(check "direct-known-alloc"
       (and (mir-eff-may-alloc? eff-direct-alloc)
            (mir-eff-may-safepoint? eff-direct-alloc)
            (not (mir-eff-may-block? eff-direct-alloc))))

(check "direct-unknown-conservative"
       (= (mir-call-effects '(100 . "mystery") known-env 'direct) MIR-EFF-ALL))
(check "cps-call-conservative"
       (= (mir-call-effects '(100 . "pure_leaf") known-env 'cps) MIR-EFF-ALL))
(check "ffi-call-conservative"
       (= (mir-call-effects '(100 . "c_strlen") known-env 'ffi) MIR-EFF-ALL))
(check "safepoint-call-kind"
       (= (mir-call-effects '(100 . "npl_safepoint_poll") known-env 'safepoint)
          MIR-EFF-SAFEPOINT-POLL))
(check "unknown-call-kind"
       (= (mir-call-effects '(100 . "pure_leaf") known-env 'unknown) MIR-EFF-ALL))

; 4. Term & module fixed-point effect propagation
(define t-pure (mir-return 42))
(check "term-pure" (mir-eff-pure? (mir-compute-effects t-pure)))

(define t-alloc
  (mir-let "p" (mir-prim "cons" '(1 2))
    (mir-return '(100 . "p"))))
(check "term-alloc" (= (mir-compute-effects t-alloc) MIR-EFF-ALLOC-SAFEPOINT))

(define t-call (mir-call '(100 . "f") '(1)))
(check "term-call-all" (= (mir-compute-effects t-call) MIR-EFF-ALL))

(define sample-mod
  (make-mir-module "test-mod" "program" '()
    (list
      (make-mir-fn "leaf" '("x") "exported" MIR-EFF-PURE
        (mir-let "p" (mir-prim "cons" '((100 . "x") 1))
          (mir-return '(100 . "p"))))
      (make-mir-fn "caller" '("x") "exported" MIR-EFF-PURE
        (mir-call '(100 . "leaf") '((100 . "x"))))
      (make-mir-fn "opaque" '("f" "x") "exported" MIR-EFF-PURE
        (mir-call '(100 . "f") '((100 . "x")))))
    '()))

(define mod-effs (mir-compute-module-effects sample-mod))
(define leaf-eff (cdr (assoc "leaf" mod-effs)))
(define caller-eff (cdr (assoc "caller" mod-effs)))
(define opaque-eff (cdr (assoc "opaque" mod-effs)))

(check "mod-leaf-alloc-safepoint"
       (and (mir-eff-may-alloc? leaf-eff)
            (mir-eff-may-safepoint? leaf-eff)
            (not (mir-eff-may-raise? leaf-eff))))
(check "mod-caller-propagated"
       (and (mir-eff-may-alloc? caller-eff)
            (mir-eff-may-safepoint? caller-eff)
            (not (mir-eff-may-block? caller-eff))))
(check "mod-opaque-conservative"
       (= opaque-eff MIR-EFF-ALL))


(test-assert "pr4-extra-exports"
  (and (number? MIR-EFF-BLOCKS)
       (number? MIR-EFF-SAFEPOINT)
       (number? MIR-EFF-BLOCKS-SAFEPOINT-RAISES)
       (number? MIR-EFF-CALL-UNKNOWN)
       (number? MIR-EFF-CALL-CPS)
       (number? MIR-EFF-CALL-FFI)
       (mir-eff-may-read? MIR-EFF-READ-RAISES)
       (mir-eff-may-touch-marks? MIR-EFF-ALL)
       (number? (mir-simple-effects-with (mir-prim "not" '(1)) '()))
       (number? (mir-bindings-effects-with (list (cons "x" (mir-return 0))) '()))
       (number? (mir-compute-effects-with (mir-return 0) '()))
       (pair? (mir-compute-module-effects
                (make-mir-module "m2" 'program
                  (list (make-mir-init-global "g" (mir-return 0)))
                  (list (make-mir-fn "f" '() 'public MIR-EFF-PURE (mir-return 0)))
                  (list (make-mir-init-expr (mir-return 0))))))))

(test-end "compiler-mir-effects")
