(import (scheme base) (scheme write))

(define (dead-function)
  17)

(define (live-function)
  (let ((datum '#0=(literal . #0#)))
    (if (pair? datum) 42 0)))

(write (live-function))
(newline)
