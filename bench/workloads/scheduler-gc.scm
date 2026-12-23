(import (scheme base) (scheme write) (scheme time) (scheme file)
        (scheme process-context)
        (npl thread) (npl thread virtual) (npl net) (npl port custom)
        (npl control marks))

(define (micros begin)
  (quotient (* (- (current-jiffy) begin) 1000000) (jiffies-per-second)))

(define (micros-between begin end)
  (let ((delta (- end begin)))
    (if (< delta 0)
        0
        (quotient (* delta 1000000) (jiffies-per-second)))))

(define (worker thunk)
  (let ((t (make-virtual-thread thunk)))
    (virtual-thread-start! t)
    t))

(define (allocation count)
  (let ((ring (make-vector 127 #f)))
    (let loop ((i 0))
      (if (= i count)
          (car (vector-ref ring (modulo (- i 1) 127)))
          (begin
            (vector-set! ring (modulo i 127) (cons i (- i)))
            (when (= (modulo i 2048) 0) (virtual-thread-yield!))
            (loop (+ i 1)))))))

(define (allocate-workers count per-worker)
  (let loop ((left count) (workers '()))
    (if (= left 0)
        (for-each (lambda (t)
                    (unless (= (virtual-thread-join! t) (- per-worker 1))
                      (error "bad allocation result")))
                  workers)
        (loop (- left 1) (cons (worker (lambda () (allocation per-worker))) workers)))))

(define (read-fifo fifo)
  (call-with-port (open-binary-input-file fifo) read-u8))

(define (read-custom)
  (call-with-port
    (make-custom-binary-input-port
      "delayed input"
      (lambda (bytes start count)
        (thread-sleep! 0.03)
        (bytevector-u8-set! bytes start 42)
        1)
      #f #f #f)
    read-u8))

;; Compare the identical operation with and without a helper. Measure a
;; runnable probe separately from overall wall time, so merely waiting for
;; the external peer is not mistaken for time occupying a carrier.
(define (blocking-probe operation helper?)
  (let* ((begin (current-jiffy))
         (task (worker (lambda ()
                         (if helper? (virtual-thread-block! operation)
                             (operation)))))
         (probe (worker (lambda () (micros begin))))
         (ready (virtual-thread-join! probe))
         (value (virtual-thread-join! task)))
    (unless (equal? value 42) (error "blocking I/O data mismatch" value))
    (display "READY ") (display ready) (newline)))

;; Saturate the helper pool (e.g. 12 blocking tasks over a 4-helper cap) and
;; measure runnable-task wait latency for 32 ordinary virtual-thread probes
;; submitted while helpers are full and queued.
(define (helper-saturated blockers probes)
  (let loop ((left blockers) (tasks '()))
    (if (> left 0)
        (loop (- left 1)
              (cons (worker (lambda ()
                              (virtual-thread-block!
                                (lambda ()
                                  (thread-sleep! 0.03)
                                  42))))
                    tasks))
        (begin
          (thread-sleep! 0.005)
          (let probe-loop ((rem probes) (samples '()))
            (if (= rem 0)
                (begin
                  (for-each (lambda (t)
                              (unless (equal? (virtual-thread-join! t) 42)
                                (error "helper-saturated blocker mismatch")))
                            tasks)
                  (display "SAMPLES ") (write (reverse samples)) (newline))
                (let* ((begin (current-jiffy))
                       (probe (worker (lambda () (micros begin))))
                       (wait-us (virtual-thread-join! probe)))
                  (probe-loop (- rem 1) (cons wait-us samples)))))))))

(define (make-loopback-pair)
  (let* ((srv (tcp-listen "127.0.0.1" 0))
         (port (tcp-local-port srv))
         (cli (tcp-connect "127.0.0.1" port))
         (conn (tcp-accept srv)))
    (values srv cli conn)))

;; Measure virtual-thread network I/O cancel-to-resume latency: a virtual
;; thread parks in socket-read-line on a loopback TCP socket, then the caller
;; triggers either thread-terminate! (poller interrupt) or socket-close
;; (fd close cancellation), recording time until the virtual thread's guard
;; handler resumes on a carrier.
(define (io-cancel count close-mode?)
  (let loop ((left count) (samples '()))
    (if (= left 0)
        (begin (display "SAMPLES ") (write (reverse samples)) (newline))
        (call-with-values make-loopback-pair
          (lambda (srv cli conn)
            (let ((entered #f)
                  (resumed #f)
                  (how 'not-done))
              (let ((vt (make-virtual-thread
                          (lambda ()
                            (set! entered #t)
                            (guard (e (#t
                                       (set! resumed (current-jiffy))
                                       (set! how
                                             (if (error-object? e)
                                                 (error-object-message e)
                                                 'non-error))))
                              (socket-read-line cli)
                              (set! how 'read))))))
                (virtual-thread-start! vt)
                (let wait-enter ((tries 0))
                  (when (and (not entered) (< tries 200))
                    (thread-sleep! 0.0005)
                    (wait-enter (+ tries 1))))
                ;; Allow the virtual thread to arm and park in the poller.
                (thread-sleep! 0.004)
                (let ((begin (current-jiffy)))
                  (if close-mode?
                      (socket-close cli)
                      (thread-terminate! vt))
                  (virtual-thread-join! vt)
                  (unless close-mode? (socket-close cli))
                  (socket-close conn)
                  (tcp-close srv)
                  (unless resumed
                    (error "io-cancel: virtual thread did not resume via guard" how))
                  (when (and (not close-mode?)
                             (not (equal? how "socket-read: interrupted")))
                    (error "io-cancel: unexpected error message" how))
                  (loop (- left 1)
                        (cons (micros-between begin resumed) samples))))))))))

(define (mixed fifo)
  (let* ((listener (tcp-listen "127.0.0.1" 0))
         (server
          (worker
           (lambda ()
             (let* ((socket (tcp-accept listener))
                    (contents (socket-read-exact socket 1)))
               (socket-close socket)
               (unless (equal? contents #u8(42)) (error "network data mismatch"))))))
         (client
          (worker
           (lambda ()
             (let ((socket (tcp-connect "127.0.0.1" (tcp-local-port listener))))
               (virtual-thread-sleep! 0.02)
               (socket-write-all socket #u8(42))
               (socket-close socket)))))
         (file-task (worker (lambda () (read-fifo fifo))))
         (custom-task (worker read-custom)))
    (allocate-workers 8 25000)
    (unless (and (equal? (virtual-thread-join! file-task) 42)
                 (equal? (virtual-thread-join! custom-task) 42))
      (error "mixed I/O data mismatch"))
    (for-each virtual-thread-join! (list server client))
    (tcp-close listener)))

(define (cancel-blocked count)
  (let loop ((left count) (samples '()))
    (if (= left 0)
        (begin (display "CANCEL ") (write samples) (newline))
        (let ((t (make-thread (lambda () (thread-sleep! 5)))))
          (thread-start! t)
          (thread-sleep! 0.002)
          (let ((begin (current-jiffy)))
            (thread-terminate! t)
            (loop (- left 1) (cons (micros begin) samples)))))))

(define (marks copy?)
  (with-continuation-marks (( 'a 1) ('b 2) ('c 3) ('d 4)
                            ('e 5) ('f 6) ('g 7) ('h 8))
    (let loop ((i 0) (sum 0))
      (if (= i 20000)
          (unless (= sum 160000) (error "invalid mark result"))
          (let* ((set (current-continuation-marks))
                 (value (if copy?
                            (vector-ref (car (continuation-mark-set->list* set '(a b c d e f g h))) 7)
                            (continuation-mark-set-first set 'h))))
            (loop (+ i 1) (+ sum value)))))))

(let ((mode (cadr (command-line))) (begin (current-jiffy)))
  (cond ((string=? mode "allocate") (allocate-workers 8 125000))
        ((string=? mode "mixed") (mixed (list-ref (command-line) 2)))
        ((or (string=? mode "fifo-direct") (string=? mode "fifo-helper"))
         (blocking-probe (lambda () (read-fifo (list-ref (command-line) 2)))
                         (string=? mode "fifo-helper")))
        ((or (string=? mode "custom-direct") (string=? mode "custom-helper"))
         (blocking-probe read-custom (string=? mode "custom-helper")))
        ((string=? mode "helper-saturated") (helper-saturated 12 32))
        ((string=? mode "io-cancel") (io-cancel 32 #f))
        ((string=? mode "io-cancel-close") (io-cancel 32 #t))
        ((string=? mode "cancel") (cancel-blocked 32))
        ((string=? mode "marks-lookup") (marks #f))
        ((string=? mode "marks-copy") (marks #t))
        (else (error "unknown workload" mode)))
  (display "BENCH ") (display (micros begin)) (newline))
