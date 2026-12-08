(import (except (scheme base)
                call/cc call-with-current-continuation dynamic-wind
                make-parameter parameterize
                delay delay-force force make-promise promise?
                with-exception-handler raise raise-continuable guard)
        (scheme write)
        (srfi 226)
        (npl atomic)
        (only (npl thread)
              make-mutex mutex-lock! mutex-unlock!
              make-condition-variable thread-specific thread-specific-set!))

(define (assert-eq label expected actual)
  (unless (equal? expected actual)
    (error "assertion failed" label expected actual)))

;; 1. srfi-226 feature advertised
(cond-expand
  (srfi-226 (assert-eq "srfi-226-feature" #t #t))
  (else (error "srfi-226 feature missing")))

;; 2. call-in-initial-continuation isolates caller's prompt
(define outer-tag (make-continuation-prompt-tag 'outer))
(assert-eq "initial-cont-isolation" #f
  (call-with-continuation-prompt
    (lambda ()
      (call-in-initial-continuation
        (lambda () (continuation-prompt-available? outer-tag))))
    outer-tag))

;; 3. Compound conditions
(let ((c (condition (make-who-condition 'test)
                    (make-message-condition "bad arg")
                    (make-irritants-condition '(1 2))
                    (make-assertion-violation))))
  (assert-eq "cond-p" #t (condition? c))
  (assert-eq "who" 'test (condition-who c))
  (assert-eq "msg" "bad arg" (condition-message c))
  (assert-eq "irr" '(1 2) (condition-irritants c))
  (assert-eq "assert" #t (assertion-violation? c))
  (assert-eq "viol" #t (violation? c))
  (assert-eq "serious" #t (serious-condition? c)))

;; 4. SRFI 226 multi-value thread-join! + timeout rejection
(let ((t (make-thread (lambda () (values 10 20 30)))))
  (thread-start! t)
  (assert-eq "mv-join" '(10 20 30)
             (call-with-values (lambda () (thread-join! t)) list)))

(let ((rejected
        (guard (exn (else #t))
          (let ((t (make-thread (lambda () 1))))
            (thread-start! t)
            (thread-join! t 0.5))
          #f)))
  (assert-eq "reject-relative-timeout" #t rejected))

;; 5. Nested interrupt masking and deferred delivery
(define log '())
(assert-eq "ilevel-0" 0 (current-interrupt-level))
(disable-interrupts!)
(assert-eq "ilevel-1" 1 (current-interrupt-level))
(disable-interrupts!)
(assert-eq "ilevel-2" 2 (current-interrupt-level))
(thread-interrupt! (current-thread) (lambda () (set! log (cons 'int1 log))))
(thread-interrupt! (current-thread) (lambda () (set! log (cons 'int2 log))))
(assert-eq "masked-no-delivery" '() log)
(enable-interrupts!)
(assert-eq "still-masked" '() log)
(enable-interrupts!)
(assert-eq "ilevel-restored" 0 (current-interrupt-level))
(assert-eq "delivered-fifo" '(int2 int1) log)

;; 6. SRFI 226 promise + time
(let* ((t0 (current-time))
       (t1 (seconds+ t0 1.0))
       (p (delay (values 'ok (time? t1)))))
  (assert-eq "promise-time" '(ok #t)
             (call-with-values (lambda () (force p)) list)))

;; 7. Interrupt state does not clobber thread-specific, wakes CV wait, and
;;    is safe on already-terminated targets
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
  (thread-interrupt! worker
    (lambda () (atomic-flag-test-and-set! woke (memory-order release))))
  (assert-eq "specific-preserved" 'user-tag (thread-join! worker))
  (assert-eq "cv-wait-woken-and-delivered" #t
             (atomic-flag-test-and-set! woke (memory-order acquire)))
  ;; Interrupting an already-terminated thread must not error
  (thread-interrupt! worker (lambda () (error "must not run"))))

(display "PASS: composite (srfi 226) complete suite\n")
