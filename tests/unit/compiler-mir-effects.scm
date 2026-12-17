; Verify (npl compiler mir-effects) standalone library:
; MIR constructors/accessors, 8-bit effect bitmasks, primitive classification,
; shadowing/set! soundness, whole-module fixed-point propagation, and edge cases.
(import (scheme base)
        (npl test)
        (npl compiler support)
        (npl compiler mir-effects)
        (only (scheme internal frontend) display-name-of))

(test-begin "compiler-mir-effects")

; Tags & 8-bit effect constants
(test-assert "tags-distinct"
  (and (number? MIR-MOD-TAG) (number? MIR-RET-TAG) (number? MIR-LET-TAG)
       (number? MIR-JOIN-TAG) (number? MIR-JUMP-TAG) (number? MIR-IF-TAG)
       (number? MIR-CALL-TAG) (number? MIR-LETREC-TAG) (number? MIR-MARK-TAG)
       (number? MIR-SEQ-TAG) (number? MIR-PRIM-TAG) (number? MIR-LAMBDA-TAG)
       (number? MIR-SET-TAG) (number? MIR-CALL-VAL-TAG)
       (number? MIR-INIT-GLOBAL-TAG) (number? MIR-INIT-EXPR-TAG)))
(test-assert "eff-consts"
  (and (= MIR-EFF-PURE 0)
       (= MIR-EFF-BLOCKS 64)
       (= MIR-EFF-SAFEPOINT 128)
       (= MIR-EFF-ALL 255)
       (= MIR-EFF-ALLOC-SAFEPOINT 129)
       (= MIR-EFF-ALLOC-RAISES 137)
       (= MIR-EFF-ALLOC-WRITE-RAISES 141)
       (= MIR-EFF-SAFEPOINT-POLL 192)
       (= MIR-EFF-BLOCKS-MEM-SAFEPOINT-RAISES 206)
       (mir-eff-pure? MIR-EFF-PURE)
       (not (mir-eff-pure? MIR-EFF-RAISES))
       (not (mir-eff-pure? MIR-EFF-ALLOC-RAISES))
       (mir-eff-may-alloc? MIR-EFF-ALLOC-RAISES)
       (mir-eff-may-raise? MIR-EFF-ALLOC-RAISES)
       (mir-eff-may-safepoint? MIR-EFF-ALLOC-RAISES)
       (not (mir-eff-may-write? MIR-EFF-ALLOC-RAISES))
       (mir-eff-may-read? MIR-EFF-READ-RAISES)
       (mir-eff-may-write? MIR-EFF-ALLOC-WRITE-RAISES)
       (mir-eff-may-alloc? MIR-EFF-ALLOC-WRITE-RAISES)
       (mir-eff-may-safepoint? MIR-EFF-ALLOC-WRITE-RAISES)
       (mir-eff-may-block? MIR-EFF-SAFEPOINT-POLL)
       (mir-eff-may-safepoint? MIR-EFF-SAFEPOINT-POLL)
       (mir-eff-may-read? MIR-EFF-BLOCKS-MEM-SAFEPOINT-RAISES)
       (mir-eff-may-write? MIR-EFF-BLOCKS-MEM-SAFEPOINT-RAISES)
       (mir-eff-may-block? MIR-EFF-BLOCKS-MEM-SAFEPOINT-RAISES)
       (mir-eff-may-safepoint? MIR-EFF-BLOCKS-MEM-SAFEPOINT-RAISES)
       (mir-eff-may-capture-cont? MIR-EFF-ALL)
       (mir-eff-may-touch-marks? MIR-EFF-ALL)
       (not (mir-eff-bit? MIR-EFF-ALL MIR-EFF-PURE))
       (not (mir-eff-bit? MIR-EFF-PURE MIR-EFF-ALLOC))))
(test-equal "eff-or" MIR-EFF-READ-RAISES (mir-eff-or MIR-EFF-READ MIR-EFF-RAISES))

; Wide bitmask (> 16 bits) zero-truncation check
(let ((hi1 65536)
      (hi2 131072))
  (test-equal "bitmask-wide-ior" (+ hi1 hi2) (compiler-bitmask-ior hi1 hi2))
  (test-equal "bitmask-wide-and" hi1 (compiler-bitmask-and (+ hi1 hi2) hi1))
  (test-equal "bitmask-wide-clear" hi2 (compiler-bitmask-clear (+ hi1 hi2) hi1))
  (test-assert "bitmask-wide-bit?" (compiler-bitmask-bit? (+ hi1 hi2) hi2)))

; Predicates: mir-tagged?, mir-atom?, mir-const-false?, mir-const-truthy?
(test-assert "mir-tagged?" (mir-tagged? (mir-return 1) MIR-RET-TAG))
(test-assert "mir-tagged-nonpair" (not (mir-tagged? 42 MIR-RET-TAG)))
(test-assert "mir-atom-valid"
  (and (mir-atom? 42)
       (mir-atom? '())
       (mir-atom? '(100 . "x"))
       (mir-atom? '(108))
       (mir-atom? '(109))
       (mir-atom? '(204 . (1 2)))))
(test-assert "mir-atom-invalid"
  (and (not (mir-atom? (mir-return 1)))
       (not (mir-atom? '(999 . "bad")))
       (not (mir-atom? '("not-a-tag" . 1)))
       (not (mir-atom? #t))))
(test-assert "mir-const-false-cases"
  (and (mir-const-false? '(109))
       (not (mir-const-false? '(108)))
       (not (mir-const-false? '(100 . "x")))
       (not (mir-const-false? '(204 . #f)))
       (not (mir-const-false? 0))))
(test-assert "mir-const-truthy-cases"
  (and (mir-const-truthy? 0)
       (mir-const-truthy? '())
       (mir-const-truthy? '(108))
       (mir-const-truthy? '(205 . "x"))
       (not (mir-const-truthy? '(204 . #f)))
       (not (mir-const-truthy? '(109)))
       (not (mir-const-truthy? '(100 . "x")))))

; Primitive effect tiers & unknown primitive fallback
(test-equal "prim-eff-pure" MIR-EFF-PURE (mir-prim-effects "eq?"))
(test-equal "prim-eff-raises" MIR-EFF-RAISES (mir-prim-effects "<"))
(test-equal "prim-eff-arith-alloc-raises" MIR-EFF-ALLOC-RAISES (mir-prim-effects "+"))
(test-equal "prim-eff-read-raises" MIR-EFF-READ-RAISES (mir-prim-effects "car"))
(test-equal "prim-eff-alloc-safepoint" MIR-EFF-ALLOC-SAFEPOINT (mir-prim-effects "cons"))
(test-equal "prim-eff-alloc-raises" MIR-EFF-ALLOC-RAISES (mir-prim-effects "make-vector"))
(test-equal "prim-eff-write-raises" MIR-EFF-WRITE-RAISES (mir-prim-effects "vector-set!"))
(test-equal "prim-eff-ht-set" MIR-EFF-ALLOC-WRITE-RAISES (mir-prim-effects "npl_hash_table_set"))
(test-equal "prim-eff-safepoint-poll" MIR-EFF-SAFEPOINT-POLL (mir-prim-effects "npl_safepoint_poll"))
(test-equal "prim-eff-yield" MIR-EFF-BLOCKS-MEM-SAFEPOINT-RAISES (mir-prim-effects "virtual-thread-yield!"))
(test-equal "prim-eff-mutex" MIR-EFF-BLOCKS-MEM-SAFEPOINT-RAISES (mir-prim-effects "mutex-lock!"))
(test-equal "prim-eff-call-cc" MIR-EFF-ALL (mir-prim-effects "call/cc"))
(test-equal "prim-eff-unknown" MIR-EFF-ALL (mir-prim-effects "unknown-custom-op"))

; cp0 purity guard: raising/allocating primitives must never be pure
(test-assert "cp0-not-pure-raises" (not (mir-eff-pure? (mir-prim-effects "<"))))
(test-assert "cp0-not-pure-alloc-raises" (not (mir-eff-pure? (mir-prim-effects "+"))))
(test-assert "cp0-not-pure-make-vec" (not (mir-eff-pure? (mir-prim-effects "make-vector"))))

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

; Term & simple constructors/accessors + composite mir-compute-effects
(let* ((p (mir-prim "cons" '(1 2)))
       (rd (mir-prim "car" '((100 . "p"))))
       (lam (mir-lambda '((101 . "y")) (mir-return '(101 . "y"))))
       (st (mir-set "g" 1))
       (cv (mir-call-val '(100 . "f") '(1)))
       (lt (mir-let "p" p (mir-return '(100 . "p"))))
       (lt-rd (mir-let "v" rd (mir-return '(100 . "v"))))
       (jn (mir-let-join "j" "a" lt-rd (mir-jump "j" 1)))
       (jmp (mir-jump "j" 1))
       (br (mir-if '(100 . "c") lt lt-rd))
       (cl (mir-call '(100 . "f") '(1)))
       (lr (mir-letrec 'rec (list (cons "x" lt)) (mir-seq st (mir-return 0))))
       (mk (mir-with-mark 'k 'v lt))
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
  (test-assert "join-jbody" (mir-tagged? (mir-join-jbody jn) MIR-LET-TAG))
  (test-assert "join-body" (mir-tagged? (mir-join-body jn) MIR-JUMP-TAG))
  (test-equal "jump-id" "j" (mir-jump-id jmp))
  (test-equal "jump-arg" 1 (mir-jump-arg jmp))
  (test-equal "if-test" '(100 . "c") (mir-if-test br))
  (test-assert "if-then" (mir-tagged? (mir-if-then br) MIR-LET-TAG))
  (test-assert "if-else" (mir-tagged? (mir-if-else br) MIR-LET-TAG))
  (test-equal "call-fn" '(100 . "f") (mir-call-fn cl))
  (test-equal "call-args" '(1) (mir-call-args cl))
  (test-equal "letrec-kind" 'rec (mir-letrec-kind lr))
  (test-equal "letrec-bindings" 1 (length (mir-letrec-bindings lr)))
  (test-assert "letrec-body" (mir-tagged? (mir-letrec-body lr) MIR-SEQ-TAG))
  (test-equal "mark-key" 'k (mir-mark-key mk))
  (test-equal "mark-val" 'v (mir-mark-val mk))
  (test-assert "mark-body" (mir-tagged? (mir-mark-body mk) MIR-LET-TAG))
  (test-assert "seq-simple" (mir-tagged? (mir-seq-simple sq) MIR-SET-TAG))
  (test-assert "seq-next" (mir-tagged? (mir-seq-next sq) MIR-RET-TAG))
  (test-equal "simple-eff-alloc" MIR-EFF-ALLOC-SAFEPOINT (mir-simple-effects p))
  (test-equal "simple-eff-lambda" MIR-EFF-ALLOC-SAFEPOINT (mir-simple-effects lam))
  (test-equal "bindings-eff" MIR-EFF-PURE (mir-bindings-effects (list (cons "x" (mir-return 0)))))
  (test-equal "term-alloc" MIR-EFF-ALLOC-SAFEPOINT (mir-compute-effects lt))
  (test-equal "term-call-all" MIR-EFF-ALL (mir-compute-effects cl))
  (test-equal "term-if-union"
    (mir-eff-or MIR-EFF-ALLOC-SAFEPOINT MIR-EFF-READ-RAISES)
    (mir-compute-effects br))
  (test-equal "term-join" MIR-EFF-READ-RAISES (mir-compute-effects jn))
  (test-equal "term-letrec-union"
    (mir-eff-or MIR-EFF-ALLOC-SAFEPOINT MIR-EFF-WRITE)
    (mir-compute-effects lr))
  (test-equal "term-mark-union"
    (mir-eff-or MIR-EFF-MARKS MIR-EFF-ALLOC-SAFEPOINT)
    (mir-compute-effects mk))
  (test-equal "term-seq-write" MIR-EFF-WRITE (mir-compute-effects sq)))

; Call effect classification & shadowing
(let ((known (list (cons "pure_fn" MIR-EFF-PURE)
                   (cons "alloc_fn" MIR-EFF-ALLOC-SAFEPOINT))))
  (test-equal "call-direct-known" MIR-EFF-SAFEPOINT
    (mir-call-effects '(100 . "pure_fn") known 'direct))
  (test-equal "call-direct-shadowed" MIR-EFF-ALL
    (mir-call-effects-with '(100 . "pure_fn") known '("pure_fn") 'direct))
  (test-equal "call-direct-unknown" MIR-EFF-ALL
    (mir-call-effects '(100 . "mystery") known 'direct))
  (test-equal "call-cps" MIR-EFF-ALL
    (mir-call-effects '(100 . "pure_fn") known 'cps))
  (test-equal "call-ffi" MIR-EFF-ALL
    (mir-call-effects '(100 . "pure_fn") known 'ffi))
  (test-equal "call-safepoint" MIR-EFF-SAFEPOINT-POLL
    (mir-call-effects '(100 . "pure_fn") known 'safepoint))
  ; Composite nodes with known-effects propagation
  (test-equal "call-val-known" MIR-EFF-SAFEPOINT
    (mir-compute-effects-with
      (mir-let "r" (mir-call-val '(100 . "pure_fn") '(1)) (mir-return '(100 . "r")))
      known))
  (test-equal "join-with-known" MIR-EFF-ALLOC-SAFEPOINT
    (mir-compute-effects-with
      (mir-let-join "j" "a" (mir-call '(100 . "alloc_fn") '(1)) (mir-jump "j" 1))
      known))
  (test-equal "letrec-with-known" MIR-EFF-ALLOC-SAFEPOINT
    (mir-compute-effects-with
      (mir-letrec 'rec (list (cons "h" (mir-call '(100 . "alloc_fn") '(1)))) (mir-return 0))
      known))
  (test-equal "mark-with-known" (mir-eff-or MIR-EFF-MARKS MIR-EFF-SAFEPOINT)
    (mir-compute-effects-with
      (mir-with-mark 'k 'v (mir-call '(100 . "pure_fn") '(1)))
      known)))

; Whole-module fixed-point convergence: self-recursion, mutual recursion,
; parameter/let shadowing, set! mutation, duplicate names, and annotation.
(let* ((f-pure (make-mir-fn "f_pure" '((100 . "x")) 'exported MIR-EFF-PURE
                 (mir-return '(100 . "x"))))
       ; Self-recursive pure function converges to MIR-EFF-SAFEPOINT
       (f-self (make-mir-fn "f_self" '((100 . "n")) 'exported MIR-EFF-PURE
                 (mir-if '(100 . "n")
                         (mir-return 0)
                         (mir-call '(100 . "f_self") '(0)))))
       ; Mutual recursion cycle: m_a -> m_b (writes) -> m_a
       (m-a (make-mir-fn "m_a" '((100 . "x")) 'exported MIR-EFF-PURE
              (mir-call '(100 . "m_b") '((100 . "x")))))
       (m-b (make-mir-fn "m_b" '((100 . "x")) 'exported MIR-EFF-PURE
              (mir-seq (mir-set '(100 . "global_cell") 1)
                       (mir-call '(100 . "m_a") '((100 . "x"))))))
       ; Parameter shadows top-level pure fn -> must be MIR-EFF-ALL
       (f-param-shadow
         (make-mir-fn "f_param_shadow" '((100 . "f_pure")) 'exported MIR-EFF-PURE
           (mir-call '(100 . "f_pure") '(1))))
       ; Local let shadows top-level pure fn -> must be MIR-EFF-ALL
       (f-let-shadow
         (make-mir-fn "f_let_shadow" '((100 . "x")) 'exported MIR-EFF-PURE
           (mir-let "f_pure" '(100 . "x")
             (mir-call '(100 . "f_pure") '(1)))))
       ; Top-level fn mutated via set! in module init -> both target & caller are MIR-EFF-ALL
       (f-mutated
         (make-mir-fn "f_mutated" '((100 . "x")) 'exported MIR-EFF-PURE
           (mir-return '(100 . "x"))))
       (f-calls-mutated
         (make-mir-fn "f_calls_mutated" '((100 . "x")) 'exported MIR-EFF-PURE
           (mir-call '(100 . "f_mutated") '((100 . "x")))))
       (init-mut
         (make-mir-init-expr
           (mir-seq (mir-set '(100 . "f_mutated") '(100 . "f_pure"))
                    (mir-return 0))))
       (mod (make-mir-module "fp" 'program '()
              (list f-pure f-self m-a m-b f-param-shadow f-let-shadow
                    f-mutated f-calls-mutated)
              (list init-mut)))
       (effs (mir-compute-module-effects mod))
       (ann-mod (mir-annotate-module-effects mod))
       (ann-fns (mir-module-functions ann-mod)))
  (test-equal "fp-pure" MIR-EFF-SAFEPOINT (cdr (assoc "f_pure" effs)))
  (test-equal "fp-self-rec" MIR-EFF-SAFEPOINT (cdr (assoc "f_self" effs)))
  (test-equal "fp-mutual-a" (mir-eff-or MIR-EFF-WRITE MIR-EFF-SAFEPOINT)
    (cdr (assoc "m_a" effs)))
  (test-equal "fp-mutual-b" (mir-eff-or MIR-EFF-WRITE MIR-EFF-SAFEPOINT)
    (cdr (assoc "m_b" effs)))
  (test-equal "fp-param-shadow" MIR-EFF-ALL (cdr (assoc "f_param_shadow" effs)))
  (test-equal "fp-let-shadow" MIR-EFF-ALL (cdr (assoc "f_let_shadow" effs)))
  (test-equal "fp-mutated-target" MIR-EFF-ALL (cdr (assoc "f_mutated" effs)))
  (test-equal "fp-calls-mutated" MIR-EFF-ALL (cdr (assoc "f_calls_mutated" effs)))
  ; Annotated module writes fixed-point masks back into mir-fn-effects
  (test-equal "ann-pure" MIR-EFF-SAFEPOINT (mir-fn-effects (car ann-fns)))
  (test-equal "ann-mutual-a" (mir-eff-or MIR-EFF-WRITE MIR-EFF-SAFEPOINT)
    (mir-fn-effects (car (cdr (cdr ann-fns))))))

; Duplicate mir-fn names safely pin to MIR-EFF-ALL without oscillation
(let* ((d1 (make-mir-fn "dup" '() 'exported MIR-EFF-PURE (mir-return 1)))
       (d2 (make-mir-fn "dup" '() 'exported MIR-EFF-PURE
             (mir-seq (mir-set '(100 . "g") 2) (mir-return 2))))
       (dmod (make-mir-module "dupmod" 'program '() (list d1 d2) '()))
       (deffs (mir-compute-module-effects dmod)))
  (test-equal "fp-dup-pinned" MIR-EFF-ALL (cdr (assoc "dup" deffs))))

; Frontend display-name-of & compiler-number-list=? boundary cases
(test-equal "display-name-fallback" "unmapped_sym" (display-name-of "unmapped_sym"))
(test-assert "number-list=-empty" (compiler-number-list=? '() '()))
(test-assert "number-list=-len-mismatch" (not (compiler-number-list=? '(1 2) '(1 2 3))))
(test-assert "number-list=-mismatch-empty" (not (compiler-number-list=? '(1) '())))
(test-assert "number-list=-eq" (compiler-number-list=? '(0 -1 42) '(0 -1 42)))

(test-end "compiler-mir-effects")
(finish-tests "compiler-mir-effects")
