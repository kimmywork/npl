(import (scheme base) (scheme write))

(define label "pool-λ")
(define (result) (list "pool-λ" '("pool-λ") "pool-other"))

(let ((copy (string-copy label)))
  (string-set! copy 0 #\t)
  (write (list label (result) copy))
  (newline))
