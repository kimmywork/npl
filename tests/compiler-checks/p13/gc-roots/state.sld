(define-library (relocation state)
  (export store-pair! saved raise-after-store!)
  (import (scheme base))
  (begin
    (define saved #f)
    (define (store-pair! value) (set! saved value))
    (define (raise-after-store! value condition)
      (set! saved value)
      (raise condition))))
