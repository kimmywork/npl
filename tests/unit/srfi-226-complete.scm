;; Composite (srfi 226) unit tests covering features, prompts, compound
;; conditions, exceptions, time, promises, thread conditions, and interrupts.
(import (except (scheme base)
                call/cc call-with-current-continuation dynamic-wind
                make-parameter parameterize
                delay delay-force force make-promise promise?
                with-exception-handler raise raise-continuable guard)
        (scheme write)
        (srfi 226)
        (npl atomic)
        (npl test)
        (only (npl thread)
              make-mutex mutex-lock! mutex-unlock!
              make-condition-variable thread-specific thread-specific-set!
              time->seconds))

(test-begin "srfi-226-complete")

;; 1. srfi-226 feature advertised
(test-assert "srfi-226-feature"
  (cond-expand
    (srfi-226 #t)
    (else #f)))

;; 2. call-in-initial-continuation isolates caller's prompt
(define outer-tag (make-continuation-prompt-tag 'outer))
(test-equal "initial-cont-isolation" #f
  (call-with-continuation-prompt
    (lambda ()
      (call-in-initial-continuation
        (lambda () (continuation-prompt-available? outer-tag))))
    outer-tag))

;; 3. Condition hierarchy, type tags, predicates, and accessors
(test-equal "condition-tags"
  '(&condition &message &irritants &who &serious &violation
    &assertion &implementation-restriction &non-continuable)
  (list &condition &message &irritants &who &serious &violation
        &assertion &implementation-restriction &non-continuable))

(test-assert "condition-hierarchy-and-accessors"
  (let* ((m (make-message-condition "bad arg"))
         (w (make-who-condition 'test))
         (i (make-irritants-condition '(1 2)))
         (s (make-serious-condition))
         (v (make-violation))
         (a (make-assertion-violation))
         (ir (make-implementation-restriction-violation))
         (nc (make-non-continuable-violation))
         (c (condition w m i a)))
    (and (condition? m)
         (not (condition? 42))
         (condition? c)
         (= 4 (length (simple-conditions c)))
         (who-condition? w)
         (who-condition? c)
         (not (who-condition? m))
         (eq? 'test (condition-who c))
         (message-condition? m)
         (message-condition? c)
         (not (message-condition? w))
         (equal? "bad arg" (condition-message c))
         (irritants-condition? i)
         (irritants-condition? c)
         (not (irritants-condition? w))
         (equal? '(1 2) (condition-irritants c))
         (serious-condition? s)
         (serious-condition? v)
         (serious-condition? c)
         (violation? v)
         (violation? a)
         (violation? ir)
         (violation? nc)
         (not (violation? s))
         (assertion-violation? a)
         (assertion-violation? c)
         (not (assertion-violation? v))
         (implementation-restriction-violation? ir)
         (not (implementation-restriction-violation? a))
         (non-continuable-violation? nc)
         (not (non-continuable-violation? a)))))

;; 4. Exceptions: exception-handler-stack
(test-assert "exception-handler-stack-list"
  (list? (exception-handler-stack)))

;; 5. Time: current-time, time?, seconds+
(test-equal "promise-and-seconds-plus" '(#t #t #f #t ok #t)
  (let* ((t0 (current-time))
         (t1 (seconds+ t0 1.5))
         (p (delay (values 'ok (time? t1)))))
    (append
      (list (time? t0) (time? t1) (time? 1.5)
            (> (- (time->seconds t1) (time->seconds t0)) 1.0))
      (call-with-values (lambda () (force p)) list))))

;; 6. Thread condition hierarchy, tags, predicates, and accessors
(test-equal "thread-condition-tags"
  '(&thread &uncaught-exception &thread-already-terminated
    &thread-timeout &thread-abandoned-mutex)
  (list &thread &uncaught-exception &thread-already-terminated
        &thread-timeout &thread-abandoned-mutex))

(test-assert "thread-condition-hierarchy"
  (let ((tc (make-thread-condition))
        (ue (make-uncaught-exception-condition 'boom))
        (at (make-thread-already-terminated-condition))
        (to (make-thread-timeout-condition))
        (am (make-thread-abandoned-mutex-condition)))
    (and (thread-condition? tc)
         (thread-condition? ue)
         (thread-condition? at)
         (thread-condition? to)
         (thread-condition? am)
         (not (thread-condition? 'nope))
         (uncaught-exception-condition? ue)
         (not (uncaught-exception-condition? tc))
         (eq? 'boom (uncaught-exception-condition-reason ue))
         (thread-already-terminated-condition? at)
         (not (thread-already-terminated-condition? tc))
         (thread-timeout-condition? to)
         (not (thread-timeout-condition? tc))
         (thread-abandoned-mutex-condition? am)
         (not (thread-abandoned-mutex-condition? tc)))))

;; 7. SRFI 226 multi-value thread-join! + timeout rejection + schedule-terminate!
(test-equal "mv-join" '(10 20 30)
  (let ((t (make-thread (lambda () (values 10 20 30)))))
    (thread-start! t)
    (call-with-values (lambda () (thread-join! t)) list)))

(test-error "reject-relative-timeout"
  (let ((t (make-thread (lambda () 1))))
    (thread-start! t)
    (thread-join! t 0.5)))

(test-assert "schedule-terminate-stops-thread"
  (let ((t (make-thread (lambda ()
                          (let loop () (thread-yield!) (loop))))))
    (thread-start! t)
    (thread-schedule-terminate! t)
    (guard (exn ((thread-already-terminated-condition? exn) #t)
                ((thread-condition? exn) #t)
                (else #f))
      (thread-join! t)
      #f)))

;; 8. Nested interrupt masking and deferred delivery
(test-equal "nested-interrupt-masking-and-delivery"
  '(0 1 2 () () 0 (int2 int1))
  (let ((log '()))
    (let ((l0 (current-interrupt-level)))
      (disable-interrupts!)
      (let ((l1 (current-interrupt-level)))
        (disable-interrupts!)
        (let ((l2 (current-interrupt-level)))
          (thread-interrupt! (current-thread) (lambda () (set! log (cons 'int1 log))))
          (thread-interrupt! (current-thread) (lambda () (set! log (cons 'int2 log))))
          (let ((m1 log))
            (enable-interrupts!)
            (let ((m2 log))
              (enable-interrupts!)
              (list l0 l1 l2 m1 m2 (current-interrupt-level) log))))))))

;; 9. Interrupt state does not clobber thread-specific, wakes CV wait, and
;;    is safe on already-terminated targets
(test-equal "interrupt-preserves-specific-and-wakes-cv" '(user-tag #t)
  (let* ((m (make-mutex))
         (cv (make-condition-variable))
         (waiting (make-atomic-flag))
         (woke (make-atomic-flag))
         (worker
           (make-thread
             (lambda ()
               (thread-specific-set! (current-thread) 'user-tag)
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
    ;; With sticky interrupt_pending (A4), no manual mutex barrier is needed:
    ;; even if thread-interrupt! races ahead of (mutex-unlock! m cv), the
    ;; worker wakes immediately without losing the wakeup.
    (thread-interrupt! worker
      (lambda () (atomic-flag-test-and-set! woke (memory-order release))))
    (let ((spec (thread-join! worker))
          (was-woken (atomic-flag-test-and-set! woke (memory-order acquire))))
      ;; Interrupting an already-terminated thread must not error
      (thread-interrupt! worker (lambda () (error "must not run")))
      (list spec was-woken))))

(test-end "srfi-226-complete")
(finish-tests "srfi-226-complete")
