;; Unit tests for (npl net) — TCP/UDP nonblocking sockets over io-poller,
;; tested on both native threads and M:N virtual threads.
(import (scheme base)
        (npl test)
        (npl net)
        (npl thread)
        (npl thread virtual)
        (only (npl control threads) thread-interrupt!))

(test-begin "npl-net")

;; 1. TCP echo server + client using virtual threads (nonblocking poller)
(test-equal "tcp-vthread-echo"
  '(#t #t "hello-vthread" "line-two" #u8(1 2 3 4))
  (let* ((srv (tcp-listen "127.0.0.1" 0))
         (port (tcp-local-port srv))
         (is-listener (tcp-listener? srv))
         (server-vt
           (make-virtual-thread
             (lambda ()
               (let ((conn (tcp-accept srv)))
                 (let ((line1 (socket-read-line conn))
                       (line2 (socket-read-line conn))
                       (raw (socket-read-exact conn 4)))
                   (socket-write-all conn (string-append line1 "\n" line2 "\n"))
                   (socket-write conn raw)
                   (socket-shutdown conn 'write)
                   (socket-close conn)
                   (tcp-close srv)))))))
    (virtual-thread-start! server-vt)
    (let* ((cli (tcp-connect "127.0.0.1" port))
           (is-sock (tcp-socket? cli)))
      (socket-write-all cli "hello-vthread\nline-two\r\n")
      (socket-write-all cli #u8(1 2 3 4))
      (let* ((r1 (socket-read-line cli))
             (r2 (socket-read-line cli))
             (r3 (socket-read cli 4)))
        (socket-close cli)
        (virtual-thread-join! server-vt)
        (list is-listener is-sock r1 r2 r3)))))

;; 2. Concurrent virtual-thread TCP clients against one virtual-thread server
(test-equal "tcp-concurrent-vthreads"
  '(0 1 2 3 4 5 6 7)
  (let* ((srv (tcp-listen "127.0.0.1" 0))
         (port (tcp-local-port srv))
         (n 8)
         (accept-vt
           (make-virtual-thread
             (lambda ()
               (let loop ((i 0) (workers '()))
                 (if (= i n)
                     (for-each virtual-thread-join! workers)
                     (let* ((conn (tcp-accept srv))
                            (w (make-virtual-thread
                                 (lambda ()
                                   (let ((line (socket-read-line conn)))
                                     (socket-write-all conn (string-append line "\n"))
                                     (socket-close conn))))))
                       (virtual-thread-start! w)
                       (loop (+ i 1) (cons w workers)))))
               (tcp-close srv)))))
    (virtual-thread-start! accept-vt)
    (let ((clients
            (let loop ((i 0) (acc '()))
              (if (= i n)
                  (reverse acc)
                  (let ((vt (make-virtual-thread
                              (lambda ()
                                (let ((c (tcp-connect "127.0.0.1" port)))
                                  (socket-write-all c (string-append (number->string i) "\n"))
                                  (let ((reply (socket-read-line c)))
                                    (socket-close c)
                                    (string->number reply)))))))
                    (virtual-thread-start! vt)
                    (loop (+ i 1) (cons vt acc)))))))
      (let ((results (map virtual-thread-join! clients)))
        (virtual-thread-join! accept-vt)
        results))))

;; 3. UDP send/receive on loopback
(test-equal "udp-loopback-roundtrip"
  '(#t #t "udp-ping")
  (let* ((rx (udp-open))
         (tx (udp-open)))
    (udp-bind! rx "127.0.0.1" 0)
    (let ((port (udp-local-port rx)))
      (udp-send-to tx "udp-ping" "127.0.0.1" port)
      (call-with-values
        (lambda () (udp-receive-from rx 128))
        (lambda (bv host rport)
          (let ((ok-rx (udp-socket? rx))
                (ok-port (and (string? host) (> rport 0))))
            (udp-close rx)
            (udp-close tx)
            (list ok-rx ok-port (utf8->string bv))))))))


;; Concurrent wait / close / terminate.
;;
;; A waiter holds a lease on the socket's slot from the moment it arms until
;; its wait ends, so a close landing in the arm-to-park window must not be able
;; to close the descriptor and hand it to an unrelated socket, and a
;; thread-terminate! that longjmps out of the poller's safepoint poll must not
;; leak the lease. Both failure modes are silent -- a leaked lease keeps a
;; descriptor open forever -- so this drives the three paths repeatedly and
;; requires every wait to come back instead of hanging.

(define (make-connected-pair)
  (let* ((srv (tcp-listen "127.0.0.1" 0))
         (port (tcp-local-port srv))
         (cli (tcp-connect "127.0.0.1" port))
         (conn (tcp-accept srv)))
    (values srv cli conn)))

;; A virtual thread parked on network I/O must be reachable by
;; thread-interrupt! / thread-terminate!: the poller waiter is completed with
;; NPL_IO_RES_INTERRUPTED (-3) and the thread is re-queued, which makes the
;; wait raise "socket-read: interrupted" instead of hanging, and releases the
;; socket lease.
(define (vthread-io-wake-test wake!)
  (call-with-values make-connected-pair
    (lambda (srv cli conn)
      (let ((done #f)
            (how 'not-done))
        (let ((vt (make-virtual-thread
                    (lambda ()
                      (guard (e (#t (set! how
                                          (if (error-object? e)
                                              (error-object-message e)
                                              'non-error))))
                        (socket-read-line cli)
                        (set! how 'read))
                      (set! done #t))
                    'waiter)))
          (virtual-thread-start! vt)
          ;; Let the thread arm and park on read.
          (thread-sleep! 0.3)
          (wake! vt)
          (let loop ((tries 0))
            (if (or done (> tries 100))
                #f
                (begin (thread-sleep! 0.02) (loop (+ tries 1)))))
          (let ((result (list done how)))
            ;; Release everything; only join once we know it is finished.
            (socket-close cli)
            (socket-close conn)
            (tcp-close srv)
            (if done (virtual-thread-join! vt) 'still-blocked)
            result))))))

(test-equal "vthread-io-thread-terminate!"
  '(#t "socket-read: interrupted")
  (vthread-io-wake-test thread-terminate!))

(test-equal "vthread-io-thread-interrupt!"
  '(#t "socket-read: interrupted")
  (vthread-io-wake-test
   (lambda (vt) (thread-interrupt! vt (lambda () (values))))))

;; A virtual thread blocked in socket-read-line, closed from under it.
(test-equal "vthread-wait-then-close"
  '(20 20)
  (let loop ((i 0) (finished 0))
    (if (= i 20)
        (list finished i)
        (call-with-values make-connected-pair
          (lambda (srv cli conn)
            (let ((vt (make-virtual-thread
                      (lambda ()
                        (guard (e (#t 'closed))
                          (socket-read-line cli)
                          'read))
                      'waiter)))
            (virtual-thread-start! vt)
            ;; Vary the delay so the close lands before the arm, between the
            ;; arm and the park, and after the wait is registered.
            (thread-sleep! (* 0.002 (modulo i 5)))
            (socket-close cli)
            (let ((outcome (virtual-thread-join! vt)))
              (socket-close conn)
              (tcp-close srv)
              (loop (+ i 1)
                    (if (eq? outcome 'closed) (+ finished 1) finished)))))))))

;; A lost wakeup in the window between "the wait decided to block" and "the
;; waiter is linked" used to leave thread-terminate! waiting forever: the
;; waker scans for a linked waiter, finds none, and the target sleeps with no
;; deadline. thread-terminate! is synchronous, so that is a hang, not a
;; failure. Repeat it enough times to have a chance at the window, and bound
;; the whole thing by the runner's per-program deadline.
(test-equal "native-terminate-wakeup-hammer"
  '(100 0)
  (let loop ((i 0) (timeouts 0))
    (if (= i 100)
        (list i timeouts)
        (call-with-values make-connected-pair
          (lambda (srv cli conn)
            (let ((th (make-thread (lambda () (socket-read-line cli)) 'waiter)))
              (thread-start! th)
              ;; Alternating yield shifts where the target is when the
              ;; termination request lands.
              (when (odd? i) (thread-yield!))
              (thread-terminate! th)
              (let ((outcome (guard (e ((terminated-thread-exception? e)
                                        'terminated)
                                       (#t 'raised))
                               (thread-join! th 5 (lambda () 'timeout)))))
                (socket-close cli)
                (socket-close conn)
                (tcp-close srv)
                (loop (+ i 1)
                      (if (eq? outcome 'timeout) (+ timeouts 1) timeouts)))))))))

;; The lease has to come back when the wait ends, not when the thread
;; finishes: a long-lived virtual thread that waits on many sockets would
;; otherwise hold every one of those descriptors open until it terminates.
;; The thread here stays alive on a second socket, so the count is observed
;; while it is still running.
(test-equal "vthread-lease-released-on-resume"
  '(2 slept)
  (call-with-values make-connected-pair
    (lambda (srv cli conn)
      (let ((vt (make-virtual-thread
                  (lambda ()
                    (guard (e (#t 'closed))
                      (socket-read-line cli)
                      'read)
                    ;; Stay alive without arming another I/O wait, and for
                    ;; longer than the settle loop below: a lease released
                    ;; only at termination, or only by the next arm, would
                    ;; still be held when the count is read.
                    (virtual-thread-sleep! 3)
                    'slept)
                  'waiter)))
        (virtual-thread-start! vt)
        ;; Let the thread arm and park first: a close that lands before the
        ;; arm finds no lease to hold, which would make this test pass even if
        ;; the lease were never released.
        (thread-sleep! 0.3)
        (socket-close cli)
        ;; srv and conn are still open, so the count settles at 2 once the
        ;; closed socket's lease comes back.
        (let ((settled
                (let loop ((tries 0))
                  (let ((n (net-open-socket-count #f)))
                    (if (or (= n 2) (> tries 50))
                        n
                        (begin (thread-sleep! 0.02) (loop (+ tries 1))))))))
          (socket-close conn)
          (tcp-close srv)
          (list settled (virtual-thread-join! vt)))))))

;; A native thread blocked in socket-read-line, terminated mid-wait: the
;; poller wakes it, its post-wait safepoint poll longjmps, and the lease has
;; to come back through the cleanup landing.
(test-equal "native-wait-then-terminate"
  '(10 10)
  (let loop ((i 0) (finished 0))
    (if (= i 10)
        (list finished i)
        (call-with-values make-connected-pair
          (lambda (srv cli conn)
            (let ((th (make-thread
                      (lambda ()
                        (guard (e (#t 'raised))
                          (socket-read-line cli)
                          'read))
                      'waiter)))
              (thread-start! th)
              (thread-terminate! th)
              ;; Joining a terminated thread raises terminated-thread-exception;
              ;; the timeout value is what a wait that never came back would
              ;; give, and that is the failure this is looking for.
              (let ((outcome (guard (e ((terminated-thread-exception? e)
                                        'terminated)
                                       (#t 'raised))
                                (thread-join! th 2 (lambda () 'timeout)))))
                (socket-close cli)
                (socket-close conn)
                (tcp-close srv)
                (loop (+ i 1)
                      (if (eq? outcome 'terminated)
                          (+ finished 1)
                          finished)))))))))

;; Every wait above ended -- by readiness, by a close, or by a terminate -- so
;; every socket lease must have come back. A lease that leaked on the
;; terminate path, where the poller's safepoint poll longjmps out of the wait,
;; would keep its slot alive here.
(test-equal "no-socket-lease-leaked"
  0
  (net-open-socket-count #f))

(test-end "npl-net")
(finish-tests "npl-net")
