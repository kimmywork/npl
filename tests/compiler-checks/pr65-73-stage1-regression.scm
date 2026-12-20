(import (scheme base) (npl test))
(define (raises? thunk)
  (guard (e (else #t)) (thunk) #f))
(test-begin "pr65-73-stage1")
;; MIR tag 205 (keyword) must not be mis-tagged as vector
(test-equal #f (vector? #:foo))
(test-assert (raises? (lambda () (vector-length #:foo))))
;; vector-ref SROA must reject non-exact float index without hanging
(test-assert (raises? (lambda () (let ((v (vector 10 20))) (vector-ref v 0.5)))))
(test-end "pr65-73-stage1")
(finish-tests "pr65-73-stage1")
