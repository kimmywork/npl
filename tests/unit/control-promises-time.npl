(import (except (scheme base)
                delay delay-force force make-promise promise?
                make-parameter parameterize)
        (scheme write)
        (srfi 226 promise)
        (srfi 226 parameter)
        (srfi 226 time)
        (only (npl thread)
              make-thread thread-start! thread-join! time->seconds))

(define (assert-eq label expected actual)
  (unless (equal? expected actual)
    (error "assertion failed" label expected actual)))

;; 1. Parameterization capture at delay
(define p (make-parameter 10))
(define prom
  (parameterize ((p 42))
    (delay (p))))
(assert-eq "parameterization-captured" 42 (force prom))

;; 2. Multiple values (0, 1, 3 values)
(define zero-p (delay (values)))
(assert-eq "zero-values" '()
           (call-with-values (lambda () (force zero-p)) list))
(define three-p (delay (values 'a 'b 'c)))
(assert-eq "three-values" '(a b c)
           (call-with-values (lambda () (force three-p)) list))

;; 3. Stored exception re-raised on repeated force
(define err-p (delay (error "boom-promise")))
(define (catch-msg thunk)
  (guard (exn (else (if (error-object? exn) (error-object-message exn) exn)))
    (thunk)))
(assert-eq "stored-exc-1" "boom-promise" (catch-msg (lambda () (force err-p))))
(assert-eq "stored-exc-2" "boom-promise" (catch-msg (lambda () (force err-p))))

;; 4. Bounded-space tail forcing with delay-force
(define (countdown n)
  (delay-force
    (if (= n 0)
        (make-promise 'done)
        (countdown (- n 1)))))
(assert-eq "tail-force" 'done (force (countdown 2000)))

;; 5. Concurrent force from multiple native threads commits one consistent value
(define shared-p (delay (cons 'ok 99)))
(define t1 (make-thread (lambda () (force shared-p))))
(define t2 (make-thread (lambda () (force shared-p))))
(thread-start! t1)
(thread-start! t2)
(let ((r1 (thread-join! t1))
      (r2 (thread-join! t2)))
  (assert-eq "concurrent-eq" #t (eq? r1 r2))
  (assert-eq "concurrent-val" '(ok . 99) r1))

;; 6. SRFI 226 time: current-time, time?, seconds+
(let* ((t0 (current-time))
       (t1 (seconds+ t0 2.5)))
  (assert-eq "time-p-0" #t (time? t0))
  (assert-eq "time-p-1" #t (time? t1))
  (assert-eq "seconds+" #t (> (- (time->seconds t1) (time->seconds t0)) 2.4)))

(display "PASS: SRFI 226 promises and time\n")
