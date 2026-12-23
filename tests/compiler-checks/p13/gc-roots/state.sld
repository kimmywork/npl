(define-library (relocation state)
  (export store-pair! saved)
  (import (scheme base))
  (begin
    (define saved #f)
    (define (store-pair! value) (set! saved value))))
