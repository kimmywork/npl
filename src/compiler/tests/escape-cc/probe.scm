;; Local escape-continuation lowering (frontend/control-capture.scm): the tag
;; test must not run `=` on a car that is not a number. An application or a
;; variable in the `call/cc` argument position falls back to full capture.
(import (scheme base) (scheme write))

(define (make-escaper v) (lambda (k) (k v)))

(define (via-let)
  (call/cc (let ((f (lambda (k) (k 99)))) f)))

(define (via-application)
  (call/cc ((lambda () (lambda (k) (k 99))))))

(define (via-variable)
  (call/cc (make-escaper 7)))

(display (list (via-let) (via-application) (via-variable)))
(newline)
