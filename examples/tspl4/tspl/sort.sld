; TSPL4 Section 12.2, ported from (rnrs) to R7RS/NPL.
; R6RS (div n 2) is floor division; R7RS names it floor-quotient.
(define-library (tspl sort)
  (export sort merge)
  (import (scheme base))
  (begin
    (define (dosort pred? ls n)
      (if (= n 1)
          (list (car ls))
          (let ((i (floor-quotient n 2)))
            (domerge pred?
              (dosort pred? ls i)
              (dosort pred? (list-tail ls i) (- n i))))))

    (define (domerge pred? l1 l2)
      (cond
        ((null? l1) l2)
        ((null? l2) l1)
        ((pred? (car l2) (car l1))
         (cons (car l2) (domerge pred? l1 (cdr l2))))
        (else (cons (car l1) (domerge pred? (cdr l1) l2)))))

    (define (sort pred? l)
      (if (null? l) l (dosort pred? l (length l))))

    (define (merge pred? l1 l2)
      (domerge pred? l1 l2))))
