;; Escape analysis observer safety (mir/escape.scm). A non-escaping aggregate is
;; rewritten to a stack slot only when every observer of it keeps the operand
;; out of the error object a failing primitive builds: a wrong-type or bad-index
;; rejection stores the operand in a heap R7RS error record that outlives the
;; frame, so those observers must keep the aggregate on the heap.
(import (scheme base) (npl internal primitive))

(define (safe-pair n)
  (let ((p (cons n (+ n 1))))
    (+ (car p) (cdr p))))

(define (safe-vector n)
  (let ((v (vector n (+ n 1))))
    (+ (vector-ref v 0) (vector-length v))))

; wrong type: the error object keeps the rejected pair
(define (retained-pair n)
  (let ((p (cons n (+ n 1))))
    (vector-ref p 0)))

; wrong type: the error object keeps the rejected vector
(define (retained-vector n)
  (let ((v (vector n (+ n 1))))
    (car v)))

; bad index: the error object keeps the index operand
(define (retained-index n)
  (let ((v (vector n n)))
    (vector-ref v v)))

; record accessor: the error object keeps the record unless the type matches
(define (retained-record n)
  (let ((r (npl_make_record 'point n)))
    (npl_record_ref r 'point 1)))

(display (list (safe-pair 1) (safe-vector 2)
               (guard (e (else 'rejected)) (retained-pair 3))
               (guard (e (else 'rejected)) (retained-vector 4))
               (guard (e (else 'rejected)) (retained-index 5))
               (guard (e (else 'rejected)) (retained-record 6))))
(newline)
