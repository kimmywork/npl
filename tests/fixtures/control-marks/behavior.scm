; Deterministic continuation-mark surface.  The nplc and npli outputs must be
; identical: marks attach to semantic frames, not scheduling traces.
(define (report name value) (write (list name value)) (newline))

(define key (make-continuation-mark-key 'key))
(define key1 (make-continuation-mark-key 'key1))
(define key2 (make-continuation-mark-key 'key2))

(define (mark-list . arguments)
  (apply continuation-mark-set->list arguments))

(report 'set?
        (with-continuation-mark key 'a
          (continuation-mark-set? (current-continuation-marks))))
(report 'single
        (with-continuation-mark key 'a (mark-list #f key)))
(report 'missing
        (with-continuation-mark key 'a
          (list (mark-list #f 'other)
                (continuation-mark-set-first #f 'other 'none)
                (continuation-mark-set-first #f 'other))))
(report 'immediate
        (with-continuation-mark key 'a
          (call-with-immediate-continuation-mark key values 'none)))
(report 'immediate-outward
        (let ((tag (make-continuation-prompt-tag)))
          (with-continuation-mark key 'a
            (call-with-continuation-prompt
              (lambda ()
                (call-with-immediate-continuation-mark key values 'none))
              tag))))
(report 'tail-bounded
        (let loop ((n 0))
          (if (= n 5000)
              (mark-list #f key)
              (with-continuation-mark key n
                (loop (+ n 1))))))
(report 'duplicate-identity
        (let ((left (make-continuation-mark-key 'same))
              (right (make-continuation-mark-key 'same)))
          (with-continuation-mark left 'left
            (list (mark-list #f left)
                  (mark-list #f right)
                  (equal? left right)
                  (eqv? left right)))))
(report 'snapshot
        (let ((tag (make-continuation-prompt-tag))
              (saved #f))
          (with-continuation-mark key 'outer
            (call-with-continuation-prompt
              (lambda ()
                (call/cc (lambda (k) (set! saved k) 0)))
              tag))
          (with-continuation-mark key 'later
            (mark-list (continuation-marks saved) key))))
(report 'wind
        (let ((saved #f))
          (dynamic-wind
            (lambda () (values))
            (lambda ()
              (with-continuation-mark key 'inner
                (call/cc (lambda (k) (set! saved k) 0))))
            (lambda () (values)))
          (mark-list (continuation-marks saved) key)))
(report 'converter
        (let ((seen #f))
          (let ((parameter
                 (make-parameter 0
                   (lambda (value)
                     (set! seen (mark-list #f key))
                     value))))
            (with-continuation-mark key 'converter (parameter 1))
            seen)))
(report 'promise
        (with-continuation-mark key 'promise
          (force (delay (mark-list #f key)))))
(report 'apply
        (with-continuation-mark key 'apply
          (apply (lambda () (mark-list #f key)) '())))
(report 'values
        (with-continuation-mark key 'values
          (call-with-values
            (lambda () (values 1 2))
            (lambda (a b) (list a b (mark-list #f key))))))
(report 'iterator
        (with-continuation-mark key 'a
          (let ((iterator (continuation-mark-set->iterator
                            #f (list key) 'none)))
            (let-values (((head tail) (iterator)))
              (let-values (((end past) (tail)))
                (list (vector->list head) end (procedure? past)))))))
(report 'missing-delimiter
        (guard (condition ((continuation-violation? condition) #t)
                          (else #f))
          (current-continuation-marks (make-continuation-prompt-tag))))
