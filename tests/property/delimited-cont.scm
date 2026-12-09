;; Property tests for Class 6 (ff84627, d8d998e):
;;   SRFI-226 Delimited Continuation algebraic properties:
;;   randomly nested parameterize + with-continuation-mark +
;;   call-with-continuation-prompt + abort-current-continuation +
;;   cross-virtual-thread yield verifying marks stack matches reference model.
(import (except (scheme base) call/cc call-with-current-continuation)
        (npl test)
        (npl test property)
        (npl control)
        (npl control marks)
        (npl thread virtual))

(test-begin "pbt-delimited-cont")

(define p1 (make-parameter 0))
(define p2 (make-parameter 'init))

;; 1. Nested parameterize + with-continuation-mark stack matches reference model
(test-property
  (lambda (a b c)
    (let ((tag (make-continuation-prompt-tag 'pbt)))
      (let ((observed
              (parameterize ((p1 a))
                (with-continuation-mark 'k a
                  (call-with-continuation-prompt
                    (lambda ()
                      (parameterize ((p1 b) (p2 c))
                        (with-continuation-mark 'k b
                          (let ((m (continuation-mark-set->list
                                     (current-continuation-marks tag) 'k)))
                            (list (p1) (p2) m)))))
                    tag
                    (lambda (v) v))))))
        (and (equal? (list-ref observed 0) b)
             (equal? (list-ref observed 1) c)
             (equal? (list-ref observed 2) (list b a))
             (= (p1) 0)))))
  (list (exact-integer-generator)
        (exact-integer-generator)
        (exact-integer-generator))
  100)

;; 2. Abort unwinds inner parameterize & marks cleanly back to enclosing prompt
(test-property
  (lambda (outer inner aborted)
    (let ((tag (make-continuation-prompt-tag 'abort-pbt)))
      (let ((res
              (parameterize ((p1 outer))
                (call-with-continuation-prompt
                  (lambda ()
                    (parameterize ((p1 inner))
                      (with-continuation-mark 'k inner
                        (abort-current-continuation tag aborted))))
                  tag
                  (lambda (v) (list v (p1)))))))
        (and (equal? res (list aborted outer))
             (= (p1) 0)))))
  (list (exact-integer-generator)
        (exact-integer-generator)
        (exact-integer-generator))
  100)

;; 3. Continuation marks & parameterize remain isolated across virtual thread yields
(test-property
  (lambda (a b)
    (let* ((t1 (virtual-thread-start!
                 (make-virtual-thread
                   (lambda ()
                     (let ((me (current-virtual-thread)))
                       (parameterize ((p1 a))
                         (with-continuation-mark 'vt a
                           (begin
                             (virtual-thread-yield!)
                             (call-with-immediate-continuation-mark
                               'vt (lambda (v) (list (eq? me (current-virtual-thread)) (p1) v)) #f)))))))))
           (t2 (virtual-thread-start!
                 (make-virtual-thread
                   (lambda ()
                     (let ((me (current-virtual-thread)))
                       (parameterize ((p1 b))
                         (with-continuation-mark 'vt b
                           (begin
                             (virtual-thread-yield!)
                             (call-with-immediate-continuation-mark
                               'vt (lambda (v) (list (eq? me (current-virtual-thread)) (p1) v)) #f))))))))))
      (and (equal? (virtual-thread-join! t1) (list #t a a))
           (equal? (virtual-thread-join! t2) (list #t b b)))))
  (list (exact-integer-generator) (exact-integer-generator))
  40)

(finish-tests "pbt-delimited-cont")
