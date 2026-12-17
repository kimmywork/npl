; Unit tests for (npl compiler mir): end-to-end Core-AST -> MIR lowering,
; verification, optimization (CP0/types/contify/escape), printing, and
; lowering back to Core-AST.
(import (scheme base)
        (scheme write)
        (npl test)
        (npl compiler mir-effects)
        (npl compiler mir))

(test-begin "compiler-mir")

(test-assert "mir-shadowed-prims-cell" (pair? MIR-SHADOWED-PRIMS))

;; Build a minimal Core-AST program:
;; (define (inc x) (+ x 1))
;; (inc 41)
(let* ((fn-inc (list 211
                     (list (cons 100 "inc") (cons 100 "x"))
                     (list (list (cons 100 "+") (cons 100 "x") 1))))
       (call-inc (list (cons 100 "inc") 41))
       (forms (list fn-inc call-inc)))
  (test-assert "mir-lower-produces-module"
    (mir-tagged? (mir-lower-program "test-mod" forms) MIR-MOD-TAG))
  (test-assert "mir-verify-optimize-print-to-core"
    (let* ((mod (mir-lower-program "test-mod" forms))
           (_ (mir-verify-module! mod))
           (opt (mir-optimize-module mod))
           (_ (mir-verify-module! opt))
           (printed (let ((p (open-output-string)))
                      (mir-print-module opt p)
                      (get-output-string p)))
           (core (mir-module-to-core opt)))
      (and (mir-tagged? opt MIR-MOD-TAG)
           (string? printed)
           (> (string-length printed) 0)
           (list? core)
           (pair? core)))))

(test-end "compiler-mir")
(finish-tests "compiler-mir")
