(import (scheme base)
        (scheme write)
        (npl control marks))

(define (immediate)
  (with-continuation-mark 'key -50
    (with-continuation-mark 'key 47
      (call-with-immediate-continuation-mark 'key (lambda (mark) mark) -30))))

(write (immediate))
(newline)
(write
  (with-continuation-mark 'key 'mark
    (equal? (call-with-immediate-continuation-mark 'key values) 'mark)))
(newline)
