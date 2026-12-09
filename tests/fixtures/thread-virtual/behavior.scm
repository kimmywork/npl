;; Differential expect tests for (npl thread virtual).
(define (report name value) (write (list name value)) (newline))

(report 'outside-current (current-virtual-thread))

;; 1. Basic create, start, yield, join
(let ((vt (make-virtual-thread
            (lambda ()
              (let ((inside (virtual-thread? (current-virtual-thread))))
                (virtual-thread-yield!)
                (list inside 99)))
            'vt-basic)))
  (report 'is-vthread (virtual-thread? vt))
  (virtual-thread-start! vt)
  (report 'basic-join (virtual-thread-join! vt)))

;; 2. Nested virtual-to-virtual join + virtual sleep + virtual-thread-block!
(let ((outer
        (make-virtual-thread
          (lambda ()
            (let ((inner (make-virtual-thread
                           (lambda ()
                             (virtual-thread-sleep! 0.005)
                             (virtual-thread-block! (lambda () (+ 20 22)))))))
              (virtual-thread-start! inner)
              (virtual-thread-join! inner))))))
  (virtual-thread-start! outer)
  (report 'nested-join-sleep-block (virtual-thread-join! outer)))

;; 3. Fan-out / fan-in across many virtual threads
(let ((vts (let loop ((i 0) (acc '()))
             (if (= i 16)
                 (reverse acc)
                 (let ((vt (make-virtual-thread
                             (lambda ()
                               (virtual-thread-yield!)
                               (* i i)))))
                   (virtual-thread-start! vt)
                   (loop (+ i 1) (cons vt acc)))))))
  (report 'fan-out-sum
          (let loop ((xs (map virtual-thread-join! vts)) (s 0))
            (if (null? xs) s (loop (cdr xs) (+ s (car xs)))))))

;; 4. Uncaught exception re-raised on virtual-thread-join!
(let ((vt (make-virtual-thread (lambda () (raise 'vt-boom)))))
  (virtual-thread-start! vt)
  (report 'uncaught-vthread
          (guard (exn
                   ((uncaught-exception? exn)
                    (list #t (uncaught-exception-reason exn)))
                   (else 'unexpected))
            (virtual-thread-join! vt))))

;; 5. Parameter inheritance across virtual threads
(let ((p (make-parameter 'default)))
  (parameterize ((p 'vt-param))
    (let ((vt (make-virtual-thread
                (lambda ()
                  (virtual-thread-yield!)
                  (p)))))
      (virtual-thread-start! vt)
      (report 'vt-param-inherit (virtual-thread-join! vt)))))
