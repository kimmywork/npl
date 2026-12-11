(define-library (my base)
  (import (scheme base))
  (export init-count make-pt pt? pt-x pt-y pt-sum add-all)
  (begin
    (define init-count 0)
    (set! init-count (+ init-count 1))
    (define-record-type <pt>
      (make-pt x y)
      pt?
      (x pt-x)
      (y pt-y))
    (define (pt-sum p)
      (+ (pt-x p) (pt-y p)))
    (define (add-all first . rest)
      (let loop ((acc first) (xs rest))
        (if (null? xs) acc (loop (+ acc (car xs)) (cdr xs)))))))
