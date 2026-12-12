(import (scheme base) (scheme write))

(define (g) 42)
(define (use n f)
  (write n)
  (f))

(write (use 101 g))
(newline)
