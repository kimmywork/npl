(define-library (my b)
  (import (scheme base) (my base))
  (export check-pt b-total)
  (begin
    (define (check-pt p)
      (if (pt? p) (pt-sum p) -1))
    (define (b-total p)
      (add-all (pt-x p) (pt-y p) init-count))))
