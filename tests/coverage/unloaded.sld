(define-library (unloaded)
  (export unloaded-sign)
  (import (scheme base))
  (begin
    (define (unloaded-sign x)
      (if (< x 0) 'negative 'nonnegative))))
