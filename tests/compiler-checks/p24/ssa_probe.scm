(import (scheme base) (scheme write))

(define (make-pair-chain n acc)
  (if (= n 0)
      acc
      (make-pair-chain (- n 1) (cons n acc))))

(define (float-sum n acc)
  (if (= n 0)
      acc
      (float-sum (- n 1) (+ acc 1.5))))

(define (make-adder x)
  (let ((cell x))
    (lambda (y)
      (set! cell (+ cell y))
      cell)))

(let ((f (make-adder 10)))
  (display (length (make-pair-chain 100 '())))
  (display " ")
  (display (float-sum 10 0.0))
  (display " ")
  (display (f 5))
  (newline))
