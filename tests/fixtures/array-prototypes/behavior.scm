; SRFI 47 prototypes keep their element kind through empty arrays and shared
; views: make-array must reject a value outside the prototype's constraints.
(define (report name value) (write (list name value)) (newline))

(report 'empty-at1 (array-ref (make-array (make-array (at1) 0) 2) 0))
(report 'empty-ar64 (array-ref (make-array (make-array (ar64) 0) 2) 0))
(report 'empty-au8 (array-ref (make-array (make-array (au8) 0) 2) 0))

(define (shared-rejects? view)
  (let ((copy (make-array view 2)))
    (guard (e (else 'rejected))
      (array-set! copy 999 0)
      'accepted)))

(report 'shared-kind
  (shared-rejects?
    (make-shared-array (make-array (au8) 2) (lambda (i) (list i)) 2)))
(report 'nested-shared-kind
  (let* ((base (make-array (au8) 2))
         (v1 (make-shared-array base (lambda (i) (list i)) 2))
         (v2 (make-shared-array v1 (lambda (i) (list i)) 2)))
    (shared-rejects? v2)))
