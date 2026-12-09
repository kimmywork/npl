;; (npl control threads) — SRFI 226 thread and interrupt adapter.
;;
;; Adapts (npl thread) to SRFI 226 semantics without altering SRFI 18:
;;   - Timeouts accept only absolute `time` objects or `#f` (rejecting relative reals).
;;   - `thread-join!` returns multiple values produced by the thread thunk.
;;   - Nested `current-interrupt-level` masking and `thread-interrupt!` thunk
;;     queueing/delivery without clobbering `thread-specific`, waking blocked
;;     condition-variable waiters cleanly.
(define-library (npl control threads)
  (export &thread make-thread-condition thread-condition?
          &uncaught-exception make-uncaught-exception-condition
          uncaught-exception-condition? uncaught-exception-condition-reason
          &thread-already-terminated make-thread-already-terminated-condition
          thread-already-terminated-condition?
          &thread-timeout make-thread-timeout-condition thread-timeout-condition?
          &thread-abandoned-mutex make-thread-abandoned-mutex-condition
          thread-abandoned-mutex-condition?
          current-thread thread? make-thread
          thread-start! thread-yield! thread-terminate!
          thread-schedule-terminate! thread-join!
          current-interrupt-level disable-interrupts! enable-interrupts!
          thread-interrupt!)
  (import (scheme base)
          (scheme case-lambda)
          (npl atomic)
          (only (npl control time) time?)
          (only (npl thread)
                current-thread thread? thread-start! thread-terminate!)
          (only (npl thread virtual) virtual-thread?)
          (prefix (only (npl thread)
                        make-thread thread-yield!
                        thread-join! make-mutex mutex-lock! mutex-unlock!
                        join-timeout-exception? abandoned-mutex-exception?
                        terminated-thread-exception? uncaught-exception?
                        uncaught-exception-reason)
                  s18:))
  (begin
    (define-c-primitive (%thread-wake (thread any)) any "npl_thread_wake")
    (define-c-primitive (%thread-clear-interrupt) any
      "npl_thread_clear_interrupt")

    (define &thread '&thread)
    (define &uncaught-exception '&uncaught-exception)
    (define &thread-already-terminated '&thread-already-terminated)
    (define &thread-timeout '&thread-timeout)
    (define &thread-abandoned-mutex '&thread-abandoned-mutex)

    (define-record-type thread-cond
      (%make-tcond kind reason)
      thread-cond?
      (kind tcond-kind)
      (reason tcond-reason))

    (define (make-thread-condition) (%make-tcond 'thread #f))
    (define (thread-condition? obj)
      (or (thread-cond? obj)
          (s18:join-timeout-exception? obj)
          (s18:abandoned-mutex-exception? obj)
          (s18:terminated-thread-exception? obj)
          (s18:uncaught-exception? obj)))

    (define (make-uncaught-exception-condition reason)
      (%make-tcond 'uncaught reason))
    (define (uncaught-exception-condition? obj)
      (or (and (thread-cond? obj) (eq? (tcond-kind obj) 'uncaught))
          (s18:uncaught-exception? obj)))
    (define (uncaught-exception-condition-reason obj)
      (cond
        ((and (thread-cond? obj) (eq? (tcond-kind obj) 'uncaught))
         (tcond-reason obj))
        ((s18:uncaught-exception? obj)
         (s18:uncaught-exception-reason obj))
        (else (error "uncaught-exception-condition-reason: invalid object" obj))))

    (define (make-thread-already-terminated-condition)
      (%make-tcond 'terminated #f))
    (define (thread-already-terminated-condition? obj)
      (or (and (thread-cond? obj) (eq? (tcond-kind obj) 'terminated))
          (s18:terminated-thread-exception? obj)))

    (define (make-thread-timeout-condition) (%make-tcond 'timeout #f))
    (define (thread-timeout-condition? obj)
      (or (and (thread-cond? obj) (eq? (tcond-kind obj) 'timeout))
          (s18:join-timeout-exception? obj)))

    (define (make-thread-abandoned-mutex-condition) (%make-tcond 'abandoned #f))
    (define (thread-abandoned-mutex-condition? obj)
      (or (and (thread-cond? obj) (eq? (tcond-kind obj) 'abandoned))
          (s18:abandoned-mutex-exception? obj)))

    ;; Dedicated per-thread interrupt state table (independent of thread-specific).
    (define-record-type interrupt-state
      (make-interrupt-state level queue)
      interrupt-state?
      (level istate-level)
      (queue istate-queue))

    (define istate-lock (s18:make-mutex 'srfi-226-interrupt-table))
    (define istate-table '())

    (define (ensure-istate! t)
      (s18:mutex-lock! istate-lock)
      (let ((entry (assq t istate-table)))
        (if entry
            (let ((st (cdr entry)))
              (s18:mutex-unlock! istate-lock)
              st)
            (let ((st (make-interrupt-state
                        (make-atomic-fxbox 0)
                        (make-atomic-box '()))))
              (set! istate-table (cons (cons t st) istate-table))
              (s18:mutex-unlock! istate-lock)
              st))))

    (define (remove-istate! t)
      (s18:mutex-lock! istate-lock)
      (let loop ((xs istate-table) (acc '()))
        (cond
          ((null? xs)
           (set! istate-table (reverse acc)))
          ((eq? (caar xs) t)
           (loop (cdr xs) acc))
          (else
           (loop (cdr xs) (cons (car xs) acc)))))
      (s18:mutex-unlock! istate-lock))

    (define (deliver-pending-interrupts!)
      (let ((st (ensure-istate! (current-thread))))
        (when (= (atomic-fxbox-ref (istate-level st) (memory-order acquire)) 0)
          (%thread-clear-interrupt)
          (let ((q (atomic-box-swap! (istate-queue st) '()
                                     (memory-order acquire-release))))
            (when (pair? q)
              (for-each (lambda (thunk) (thunk)) (reverse q)))))))

    (define (current-interrupt-level)
      (let ((st (ensure-istate! (current-thread))))
        (atomic-fxbox-ref (istate-level st) (memory-order acquire))))

    (define (disable-interrupts!)
      (let ((st (ensure-istate! (current-thread))))
        (atomic-fxbox+/fetch! (istate-level st) 1 (memory-order acquire-release))
        (values)))

    (define (enable-interrupts!)
      (let* ((st (ensure-istate! (current-thread)))
             (prev (atomic-fxbox-/fetch! (istate-level st) 1
                                         (memory-order acquire-release))))
        (when (<= prev 0)
          (atomic-fxbox-set! (istate-level st) 0 (memory-order release))
          (error "enable-interrupts!: interrupt level already zero"))
        (when (= prev 1)
          (deliver-pending-interrupts!))
        (values)))

    (define (thread-interrupt! target thunk)
      (unless (procedure? thunk)
        (error "thread-interrupt!: expected a thunk" thunk))
      (if (virtual-thread? target)
          ;; A virtual thread has no interrupt queue and cannot run `thunk`
          ;; in its own dynamic context; what it can receive is a wake. Any
          ;; operation it is blocked on -- in particular an io-poller wait,
          ;; which completes with NPL_IO_RES_INTERRUPTED (-3) and re-queues
          ;; the thread -- is interrupted. `thunk` is not run.
          (begin (%thread-wake target) (values))
          (let* ((st (ensure-istate! target))
                 (qbox (istate-queue st)))
            (unless (thread? target)
              (error "thread-interrupt!: expected a thread" target))
            (let push ()
              (let* ((old (atomic-box-ref qbox (memory-order acquire)))
                     (cur (atomic-box-compare-and-swap!
                            qbox old (cons thunk old)
                            (memory-order acquire-release))))
                (unless (eq? cur old) (push))))
            (%thread-wake target)
            (when (eq? target (current-thread))
              (deliver-pending-interrupts!))
            (values))))

    (define-record-type mv-box
      (make-mv-box vals)
      mv-box?
      (vals mv-box-vals))

    (define (check-srfi226-timeout timeout who)
      (unless (or (eq? timeout #f) (time? timeout))
        (error who "SRFI 226 timeout must be a time object or #f" timeout)))

    (define (make-thread thunk)
      (unless (procedure? thunk)
        (error "make-thread: expected a procedure" thunk))
      (let ((t (s18:make-thread
                 (lambda ()
                   (let ((self (current-thread)))
                     (dynamic-wind
                       (lambda () (values))
                       (lambda ()
                         (deliver-pending-interrupts!)
                         (call-with-values thunk
                           (lambda vals
                             (deliver-pending-interrupts!)
                             (make-mv-box vals))))
                       (lambda () (remove-istate! self))))))))
        (ensure-istate! t)
        t))

    (define (thread-yield!)
      (deliver-pending-interrupts!)
      (s18:thread-yield!)
      (deliver-pending-interrupts!))

    (define (thread-schedule-terminate! t)
      (thread-terminate! t))

    (define (unwrap-mv res)
      (if (mv-box? res)
          (apply values (mv-box-vals res))
          res))

    (define thread-join!
      (case-lambda
        ((t)
         (deliver-pending-interrupts!)
         (unwrap-mv (s18:thread-join! t)))
        ((t timeout)
         (check-srfi226-timeout timeout "thread-join!")
         (deliver-pending-interrupts!)
         (unwrap-mv (s18:thread-join! t timeout)))
        ((t timeout timeout-val)
         (check-srfi226-timeout timeout "thread-join!")
         (deliver-pending-interrupts!)
         (let ((sentinel (list 'timeout)))
           (let ((res (s18:thread-join! t timeout sentinel)))
             (if (eq? res sentinel)
                 timeout-val
                 (unwrap-mv res)))))))))
