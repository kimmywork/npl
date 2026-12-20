(import (scheme base) (scheme write))

(define-syntax choose
  (syntax-rules ()
    ((_ value) (if #t value #f))))

(define (flow x)
  (when (positive? x) (set! x (+ x 1)))
  (unless (positive? x) (set! x (- x 1)))
  (if (= x 0) (error "unreachable"))
  (if (and (positive? x) (or (= x 3) (= x 5)))
      (choose (abs x))
      (cond ((= x -2) => (lambda (_) 'minus-two))
            ((= x 2) 'two)
            (else (case x
                    ((-3 -4) 'negative)
                    ((1) 'one))))))

(define (still-unexecuted x)
  (if (negative? x)
      (abs x)
      (square x)))

(define (tail n)
  (or (zero? n)
      (tail (- n 1))))

(unless (tail 150000) (error "tail recursion failed"))
(write (map flow '(-3 -2 -1 1 2 3 4)))
(newline)
