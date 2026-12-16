; Verify (npl internal compiler-mir-effects) standalone library:
; MIR constructors, SRFI 178-backed bitmask ops, and effect computation.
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

; Bitmask helpers backed by SRFI 178
(check "bit-alloc" (mir-eff-bit? MIR-EFF-ALLOC-RAISES MIR-EFF-ALLOC))
(check "bit-raises" (mir-eff-bit? MIR-EFF-ALLOC-RAISES MIR-EFF-RAISES))
(check "bit-no-write" (not (mir-eff-bit? MIR-EFF-ALLOC-RAISES MIR-EFF-WRITE)))
(check "eff-or" (= (mir-eff-or MIR-EFF-READ MIR-EFF-RAISES) MIR-EFF-READ-RAISES))
(check "eff-or-idem" (= (mir-eff-or MIR-EFF-WRITE MIR-EFF-WRITE) MIR-EFF-WRITE))

; Primitive effect classification
(check "prim-pure" (= (mir-prim-effects "pair?") MIR-EFF-PURE))
(check "prim-raises" (= (mir-prim-effects "+") MIR-EFF-RAISES))
(check "prim-read-raises" (= (mir-prim-effects "car") MIR-EFF-READ-RAISES))
(check "prim-alloc" (= (mir-prim-effects "cons") MIR-EFF-ALLOC))
(check "prim-alloc-raises" (= (mir-prim-effects "make-vector") MIR-EFF-ALLOC-RAISES))
(check "prim-write-raises" (= (mir-prim-effects "set-car!") MIR-EFF-WRITE-RAISES))
(check "prim-unknown" (= (mir-prim-effects "unknown_c_fn") MIR-EFF-ALL))

; Term effect computation
(define t-pure (mir-return 42))
(check "term-pure" (= (mir-compute-effects t-pure) MIR-EFF-PURE))

(define t-alloc
  (mir-let "p" (mir-prim "cons" '(1 2))
    (mir-return '(100 . "p"))))
(check "term-alloc" (= (mir-compute-effects t-alloc) MIR-EFF-ALLOC))

(define t-call (mir-call '(100 . "f") '(1)))
(check "term-call-all" (= (mir-compute-effects t-call) MIR-EFF-ALL))

(display "compiler-mir-effects: PASS")
(newline)
(exit 0)
