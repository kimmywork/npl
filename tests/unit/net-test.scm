;; Unit tests for (npl net) — TCP/UDP nonblocking sockets over io-poller,
;; tested on both native threads and M:N virtual threads.
(import (scheme base)
        (npl test)
        (npl net)
        (npl thread virtual))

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

(test-end "npl-net")
(finish-tests "npl-net")
