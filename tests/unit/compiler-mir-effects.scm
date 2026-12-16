; Verify (npl internal compiler-mir-effects) standalone library:
; MIR constructors, SRFI 178-backed bitmask ops, call effect classification
; (alloc/raise/block/capture-cont/safepoint), direct/CPS/FFI/safepoint/unknown
; call handling, and whole-module fixed-point propagation.
(import (scheme base)
        (scheme write)
        (scheme process-context)
        (npl internal compiler-mir-effects))

(define (check name cond)
  (if (not cond)
      (begin
        (display "compiler-mir-effects FAIL: ")
        (display name)
        (newline)
        (exit 1))))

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

(display "compiler-mir-effects: PASS")
(newline)
(exit 0)
