(import (scheme base) (scheme write))

(define (check condition)
  (unless condition (error "profiled case changed semantics")))

(let ((if (lambda (a b) (error "generated case captured if" a b))))
  (case 2 ((1) (error "wrong branch")))
  (check (eq? 'one (case 1 ((1) 'one)))))

(let ((else #f))
  (case 2 ((1) (error "wrong branch")))
  (check (eq? 'one (case 1 ((1) 'one)))))

(display "case OK")
(newline)
