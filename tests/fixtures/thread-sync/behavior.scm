;; Multi-threaded synchronization, exceptions, and dynamic inheritance for (npl thread).
(define (report name value) (write (list name value)) (newline))

;; 1. Producer-consumer over mutex + condition variable
(let ((m (make-mutex 'pc))
      (cv (make-condition-variable 'pc-cv))
      (queue '())
      (done #f))
  (let ((producer
          (make-thread
            (lambda ()
              (for-each
                (lambda (x)
                  (mutex-lock! m)
                  (set! queue (append queue (list x)))
                  (condition-variable-signal! cv)
                  (mutex-unlock! m))
                '(1 2 3 4))
              (mutex-lock! m)
              (set! done #t)
              (condition-variable-broadcast! cv)
              (mutex-unlock! m)))))
    (thread-start! producer)
    (let loop ((acc '()))
      (mutex-lock! m)
      (cond
        ((pair? queue)
         (let ((item (car queue)))
           (set! queue (cdr queue))
           (mutex-unlock! m)
           (loop (cons item acc))))
        (done
         (mutex-unlock! m)
         (thread-join! producer)
         (report 'producer-consumer (reverse acc)))
        (else
         (mutex-unlock! m cv)
         (loop acc))))))

;; 2. Uncaught exception propagation
(let ((t (make-thread (lambda () (raise 'boom)))))
  (thread-start! t)
  (report 'uncaught-exception
          (guard (exn
                   ((uncaught-exception? exn)
                    (list #t (uncaught-exception-reason exn)))
                   (else 'unexpected))
            (thread-join! t))))

;; 3. Abandoned mutex exception
(let ((m (make-mutex 'abandon)))
  (let ((t (make-thread (lambda () (mutex-lock! m) 'left-locked))))
    (thread-start! t)
    (thread-join! t)
    (report 'abandoned-mutex
            (guard (exn
                     ((abandoned-mutex-exception? exn)
                      (mutex-unlock! m)
                      #t)
                     (else #f))
              (mutex-lock! m)
              #f))))

;; 4. Join timeout with default value and exception
(let* ((gate (make-mutex 'gate))
       (t (make-thread (lambda ()
                         (mutex-lock! gate)
                         (mutex-unlock! gate)
                         'finished))))
  (mutex-lock! gate)
  (thread-start! t)
  (report 'join-timeout-val (thread-join! t 0.01 'timed-out))
  (report 'join-timeout-exn
          (guard (exn ((join-timeout-exception? exn) #t) (else #f))
            (thread-join! t 0.01)
            #f))
  (mutex-unlock! gate)
  (report 'join-after-release (thread-join! t)))

;; 5. Thread termination
(let ((t (make-thread (lambda ()
                        (let loop () (thread-yield!) (loop))))))
  (thread-start! t)
  (thread-terminate! t)
  (report 'terminated-thread
          (guard (exn ((terminated-thread-exception? exn) #t) (else #f))
            (thread-join! t)
            #f)))

;; 6. Parameter inheritance across native threads
(let ((p (make-parameter 'root)))
  (parameterize ((p 'child-val))
    (let ((t (make-thread (lambda () (p)))))
      (thread-start! t)
      (report 'param-inherit (thread-join! t)))))
