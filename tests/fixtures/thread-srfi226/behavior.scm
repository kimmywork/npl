;; Differential expect tests for SRFI 226 threads, interrupts, promises, time.
(define (report name value) (write (list name value)) (newline))

;; 1. Multi-value thread-join!
(let ((t (make-thread (lambda () (values 10 20 30)))))
  (thread-start! t)
  (report 'mv-join (call-with-values (lambda () (thread-join! t)) list)))

;; 2. Nested interrupt masking and deferred delivery
(let ((log '()))
  (let ((l0 (current-interrupt-level)))
    (disable-interrupts!)
    (let ((l1 (current-interrupt-level)))
      (disable-interrupts!)
      (let ((l2 (current-interrupt-level)))
        (thread-interrupt! (current-thread) (lambda () (set! log (cons 'a log))))
        (thread-interrupt! (current-thread) (lambda () (set! log (cons 'b log))))
        (let ((during log))
          (enable-interrupts!)
          (let ((still-masked log))
            (enable-interrupts!)
            (report 'interrupt-masking
                    (list l0 l1 l2 during still-masked
                          (current-interrupt-level) log))))))))

;; 3. Sticky interrupt wakeup on condvar wait (A4 — no manual mutex barrier)
(let* ((m (make-mutex))
       (cv (make-condition-variable))
       (waiting (make-atomic-flag))
       (woke (make-atomic-flag))
       (worker
         (make-thread
           (lambda ()
             (thread-specific-set! (current-thread) 'keep-me)
             (mutex-lock! m)
             (atomic-flag-test-and-set! waiting (memory-order release))
             (mutex-unlock! m cv)
             (thread-yield!)
             (thread-specific (current-thread))))))
  (thread-start! worker)
  (let spin ()
    (unless (atomic-flag-test-and-set! waiting (memory-order acquire))
      (atomic-flag-clear! waiting (memory-order relaxed))
      (thread-yield!)
      (spin)))
  (thread-interrupt! worker
    (lambda () (atomic-flag-test-and-set! woke (memory-order release))))
  (let ((spec (thread-join! worker))
        (was-woken (atomic-flag-test-and-set! woke (memory-order acquire))))
    (report 'sticky-interrupt-cv (list spec was-woken))))

;; 4. SRFI 226 conditions
(let ((ue (make-uncaught-exception-condition 'err))
      (to (make-thread-timeout-condition))
      (tm (make-thread-already-terminated-condition))
      (ab (make-thread-abandoned-mutex-condition)))
  (report 'conditions
          (list (thread-condition? ue)
                (uncaught-exception-condition? ue)
                (uncaught-exception-condition-reason ue)
                (thread-timeout-condition? to)
                (thread-already-terminated-condition? tm)
                (thread-abandoned-mutex-condition? ab))))

;; 5. SRFI 226 promises + time
(let* ((calls 0)
       (p (p:delay (begin (set! calls (+ calls 1)) 77)))
       (v1 (p:force p))
       (v2 (p:force p))
       (now (current-time)))
  (report 'promises-and-time
          (list (p:promise? p) v1 v2 calls (time? now))))
