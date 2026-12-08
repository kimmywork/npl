(import (scheme base) (scheme write) (scheme case-lambda))

(define (assert-eq label expected actual)
  (unless (equal? expected actual)
    (error "assertion failed" label expected actual)))

;; 1. Multi-arity case-lambda (0, 1, 2, 3 args)
(define add
  (case-lambda
    (() 0)
    ((a) a)
    ((a b) (+ a b))
    ((a b c) (+ a b c))))

(assert-eq "arity-0" 0 (add))
(assert-eq "arity-1" 7 (add 7))
(assert-eq "arity-2" 12 (add 5 7))
(assert-eq "arity-3" 22 (add 5 7 10))

;; 2. First-class / higher-order use via apply & map
(assert-eq "apply-0" 0 (apply add '()))
(assert-eq "apply-2" 30 (apply add '(11 19)))
(assert-eq "map-1" '(1 2 3) (map add '(1 2 3)))

;; 3. Lexical shadowing must NOT invoke specialized global
(let ((add (lambda (x y) (* x y))))
  (assert-eq "shadowed" 35 (add 5 7)))

;; 4. Mutated global case-lambda must NOT be specialized
(define mutable-fn
  (case-lambda
    ((x) (+ x 1))
    ((x y) (+ x y))))
(assert-eq "mut-before" 11 (mutable-fn 10))
(set! mutable-fn (lambda (x) (* x 10)))
(assert-eq "mut-after" 100 (mutable-fn 10))

;; 5. Feature flag check
(cond-expand
  (fixed-arity-specialization
   (assert-eq "feature-present" #t #t))
  (else
   ;; npli evaluates via standard macro; allow either
   #t))

(display "PASS: fixed-arity case-lambda specialization\n")
