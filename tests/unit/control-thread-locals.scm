; T4-D D1: thread locals are per-logical-thread cells with an optional
; creation-time inheritance flag.
(import (scheme base) (scheme write) (npl test)
        (npl thread) (npl control thread-locals))

(test-begin "control-thread-locals")
(define local (make-thread-local 7))
(test-assert (thread-local? (make-thread-local 7)))
(test-equal 7 (tlref local))
(test-equal 9 (begin (tlset! local 9) (tlref local)))

(define inherited (make-thread-local 1 #t))
(tlset! inherited 5)
(let ((child (make-thread (lambda () (tlref inherited)))))
  (thread-start! child)
  (test-equal 5 (thread-join! child)))

(define isolated (make-thread-local 1 #f))
(tlset! isolated 6)
(let ((child (make-thread (lambda () (tlref isolated)))))
  (thread-start! child)
  (test-equal 1 (thread-join! child)))
(finish-tests "control-thread-locals")
