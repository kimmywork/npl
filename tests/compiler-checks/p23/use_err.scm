(import (scheme base) (demo err))
(define (trigger x)
  (+ 1 (explode x)))
(trigger 99)
