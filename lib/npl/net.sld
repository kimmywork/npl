;; (npl net) — Cross-platform nonblocking TCP/UDP networking over io-poller.
;;
;; Virtual threads park transparently on runtime/io-poller.c via armed-park
;; (%io-arm-wait + virtual-thread-yield!) without blocking carriers or helper
;; threads; native threads wait via %io-wait-native (npl_gc_block_begin/end).
(define-library (npl net)
  (export tcp-listener? tcp-socket? udp-socket?
          tcp-listen tcp-accept tcp-connect tcp-close tcp-local-port
          socket-read socket-write socket-write-all
          socket-read-exact socket-read-line
          socket-timeout socket-timeout-set!
          socket-close socket-shutdown
          udp-open udp-bind! udp-local-port
          udp-send-to udp-receive-from udp-close
          ;; Diagnostic: sockets whose slot has not been closed and drained.
          ;; A leaked wait lease keeps one alive, so this must return to 0.
          net-open-socket-count)
  (import (scheme base)
          (scheme case-lambda)
          (npl thread virtual))
  (begin
    (native-package "npl_net")

    ;; Runtime poller primitives (always in npl_runtime)
    (define-c-primitive (%io-arm-wait (fd any) (events any) (timeout any)) any
      "npl_io_arm_wait")
    (define-c-primitive (%io-wait-native (fd any) (events any) (timeout any)) any
      "npl_io_wait_native_prim")

    ;; Core native package npl_net primitives
    (define-c-primitive (%net-tcp-listen (host any) (port any) (backlog any)) any
      "npl_net_tcp_listen")
    (define-c-primitive (%net-tcp-connect-start (host any) (port any)) any
      "npl_net_tcp_connect_start")
    (define-c-primitive (%net-tcp-connect-finish (id any)) any
      "npl_net_tcp_connect_finish")
    (define-c-primitive (%net-tcp-accept (id any)) any
      "npl_net_tcp_accept")
    (define-c-primitive (%net-local-port (id any)) any
      "npl_net_local_port")
    (define-c-primitive (%net-fd (id any)) any
      "npl_net_fd")
    ;; Handle-based waits: the slot is validated at registration time and the
    ;; native path holds a lease across the wait, so a concurrent close can
    ;; never leave a waiter on a closed or reused descriptor.
    (define-c-primitive (%net-io-arm-wait (id any) (events any)
                                             (timeout any)) any
      "npl_net_io_arm_wait")
    (define-c-primitive (%net-io-wait (id any) (events any)
                                         (timeout any)) any
      "npl_net_io_wait")
    (define-c-primitive (%net-recv (id any) (bv any) (start any) (len any)) any
      "npl_net_recv")
    (define-c-primitive (%net-send (id any) (bv any) (start any) (len any)) any
      "npl_net_send")
    (define-c-primitive (%net-shutdown (id any) (how any)) any
      "npl_net_shutdown")
    (define-c-primitive (%net-close (id any)) any
      "npl_net_close")
    ;; define-c-primitive needs at least one parameter, so the diagnostic
    ;; takes an ignored argument.
    (define-c-primitive (net-open-socket-count (ignored any)) any
      "npl_net_open_socket_count")
    (define-c-primitive (%net-udp-open (ipv6 any)) any
      "npl_net_udp_open")
    (define-c-primitive (%net-udp-bind (id any) (host any) (port any)) any
      "npl_net_udp_bind")
    (define-c-primitive (%net-udp-send-to (id any) (bv any) (start any)
                                          (len any) (host any) (port any)) any
      "npl_net_udp_send_to")
    (define-c-primitive (%net-udp-recv-from (id any) (bv any)
                                            (start any) (len any)) any
      "npl_net_udp_recv_from")

    (define IO-READ 1)
    (define IO-WRITE 2)

    (define-record-type <tcp-listener>
      (make-tcp-listener id)
      tcp-listener?
      (id listener-id))

    (define-record-type <tcp-socket>
      (%make-tcp-socket id rbuf rpos rlen timeout)
      tcp-socket?
      (id tcp-socket-id)
      (rbuf tcp-socket-rbuf tcp-socket-rbuf-set!)
      (rpos tcp-socket-rpos tcp-socket-rpos-set!)
      (rlen tcp-socket-rlen tcp-socket-rlen-set!)
      ;; Milliseconds to wait for readiness, or #f to wait as long as it
      ;; takes. A server sets this so one idle peer cannot pin a connection
      ;; (and a worker) forever.
      (timeout tcp-socket-timeout socket-timeout-set!))

    (define (make-tcp-socket id)
      (%make-tcp-socket id #f 0 0 #f))

    ;; Milliseconds to wait for readiness on a socket, or #f.
    (define (socket-timeout sock)
      (cond
        ((tcp-socket? sock) (tcp-socket-timeout sock))
        (else #f)))

    (define RBUF-SIZE 8192)

    (define (tcp-ensure-rbuf! sock)
      (or (tcp-socket-rbuf sock)
          (let ((bv (make-bytevector RBUF-SIZE)))
            (tcp-socket-rbuf-set! sock bv)
            bv)))

    (define (raw-recv-blocking id bv start len timeout)
      (let loop ()
        (let ((res (%net-recv id bv start len)))
          (if (eq? res 'would-block)
              (let ((w (wait-io id IO-READ timeout)))
                (if (= w 0)
                    (error "socket-read: timed out" timeout)
                    (begin
                      (wait-io-ready-or-error w "socket-read")
                      (loop))))
              res))))

    (define (tcp-fill-buf! sock)
      (let* ((buf (tcp-ensure-rbuf! sock))
             (n (raw-recv-blocking (tcp-socket-id sock) buf 0 RBUF-SIZE
                                   (tcp-socket-timeout sock))))
        (tcp-socket-rpos-set! sock 0)
        (tcp-socket-rlen-set! sock n)
        n))

    (define-record-type <udp-socket>
      (make-udp-socket id)
      udp-socket?
      (id udp-socket-id))

    (define (socket-id-of sock who)
      (cond
        ((tcp-socket? sock) (tcp-socket-id sock))
        ((tcp-listener? sock) (listener-id sock))
        ((udp-socket? sock) (udp-socket-id sock))
        (else (error who "expected a socket" sock))))

    ;; Wait until the socket is ready for events (IO-READ / IO-WRITE).
    ;; Returns: 1 ready, 0 timeout, -1 closed, -2 error, -3 interrupted.
    ;;
    ;; Registration goes through the socket handle, never the raw descriptor:
    ;; %net-fd released its slot lease, so a close landing between reading
    ;; the descriptor and registering the wait could arm a wait on a
    ;; descriptor the OS had already handed to an unrelated socket. The
    ;; native path additionally holds a lease across the wait, so the
    ;; descriptor cannot be closed underneath it.
    (define (wait-io id events . maybe-timeout)
      (let ((timeout-ms (if (null? maybe-timeout) #f (car maybe-timeout))))
        (if (current-virtual-thread)
            (let ((armed (%net-io-arm-wait id events timeout-ms)))
              (if (< armed 0)
                  -1
                  (virtual-thread-yield!)))
            (%net-io-wait id events timeout-ms))))

    ;; Turn a wait result into "ready", or raise the matching error. `who` is
    ;; the operation; a zero result means the socket stayed unreadable for the
    ;; configured timeout.
    (define (wait-io-ready-or-error res who)
      (cond
        ((>= res 0) res)
        ((= res -1) (error (string-append who ": socket closed")))
        ((= res -3) (error (string-append who ": interrupted")))
        (else (error (string-append who ": poller error") res))))

    (define tcp-listen
      (case-lambda
        ((port) (tcp-listen "127.0.0.1" port 128))
        ((host port) (tcp-listen host port 128))
        ((host port backlog)
         (make-tcp-listener (%net-tcp-listen host port backlog)))))

    (define (tcp-local-port listener-or-sock)
      (%net-local-port (socket-id-of listener-or-sock "tcp-local-port")))

    (define (tcp-accept listener)
      (unless (tcp-listener? listener)
        (error "tcp-accept: expected a tcp-listener" listener))
      (let ((id (listener-id listener)))
        (let loop ()
          (let ((res (%net-tcp-accept id)))
            (if (eq? res 'would-block)
                (let ((w (wait-io id IO-READ #f)))
                  (if (< w 0)
                      (error "tcp-accept: listener closed or interrupted")
                      (loop)))
                (make-tcp-socket res))))))

    (define (tcp-connect host port)
      (let* ((pair (%net-tcp-connect-start host port))
             (id (car pair))
             (status (cdr pair)))
        (when (eq? status 'in-progress)
          ;; Any raise between here and a completed connect must not leak the
          ;; half-open socket: close it before re-raising.
          (guard (exn (else (%net-close id) (raise exn)))
            (let ((w (wait-io id IO-WRITE #f)))
              (if (< w 0)
                  (error "tcp-connect: connection cancelled or failed" host port)
                  (%net-tcp-connect-finish id)))))
        (make-tcp-socket id)))

    (define (tcp-close listener-or-sock)
      (%net-close (socket-id-of listener-or-sock "tcp-close")))

    (define (socket-close sock)
      (%net-close (socket-id-of sock "socket-close")))

    (define socket-shutdown
      (case-lambda
        ((sock) (socket-shutdown sock 'both))
        ((sock how)
         (let ((code (cond
                       ((or (eq? how 'read) (eqv? how 0)) 0)
                       ((or (eq? how 'write) (eqv? how 1)) 1)
                       ((or (eq? how 'both) (eqv? how 2)) 2)
                       (else (error "socket-shutdown: invalid mode" how)))))
           (%net-shutdown (socket-id-of sock "socket-shutdown") code)))))

    ;; Read up to `count` bytes (or into provided bytevector slice).
    ;; Drains any buffered bytes from <tcp-socket> first so mixed
    ;; socket-read-line / socket-read / socket-read-exact stay byte-accurate.
    (define socket-read
      (case-lambda
        ((sock count)
         (when (< count 0)
           (error "socket-read: negative count" count))
         (if (= count 0)
             #u8()
             (let* ((bv (make-bytevector count))
                    (n (socket-read sock bv 0 count)))
               (cond
                 ((= n 0) (eof-object))
                 ((= n count) bv)
                 (else (bytevector-copy bv 0 n))))))
        ((sock bv start len)
         (let ((blen (bytevector-length bv)))
           (when (or (< start 0) (< len 0) (> start blen) (> len (- blen start)))
             (error "socket-read: buffer range out of bounds" start len blen)))
         (cond
           ((= len 0) 0)
           ((and (tcp-socket? sock)
                 (< (tcp-socket-rpos sock) (tcp-socket-rlen sock)))
            (let* ((rpos (tcp-socket-rpos sock))
                   (avail (- (tcp-socket-rlen sock) rpos))
                   (take (if (< len avail) len avail)))
              (bytevector-copy! bv start (tcp-socket-rbuf sock) rpos (+ rpos take))
              (tcp-socket-rpos-set! sock (+ rpos take))
              take))
           (else
            (raw-recv-blocking (socket-id-of sock "socket-read") bv start len
                               (socket-timeout sock)))))))

    (define socket-write
      (case-lambda
        ((sock data)
         (let ((bv (if (string? data) (string->utf8 data) data)))
           (socket-write sock bv 0 (bytevector-length bv))))
        ((sock bv start len)
         (let ((id (socket-id-of sock "socket-write"))
               (timeout (socket-timeout sock)))
           (let loop ()
             (let ((res (%net-send id bv start len)))
               (if (eq? res 'would-block)
                   (let ((w (wait-io id IO-WRITE timeout)))
                     (if (= w 0)
                         (error "socket-write: timed out" timeout)
                         (begin
                           (wait-io-ready-or-error w "socket-write")
                           (loop))))
                   res)))))))

    (define (socket-write-all sock data)
      (let* ((bv (if (string? data) (string->utf8 data) data))
             (total (bytevector-length bv)))
        (let loop ((offset 0))
          (when (< offset total)
            (let ((n (socket-write sock bv offset (- total offset))))
              (if (<= n 0)
                  (error "socket-write-all: write returned 0 bytes")
                  (loop (+ offset n))))))
        total))

    (define (socket-read-exact sock count)
      (when (< count 0)
        (error "socket-read-exact: negative count" count))
      (let ((bv (make-bytevector count)))
        (let loop ((offset 0))
          (if (= offset count)
              bv
              (let ((n (socket-read sock bv offset (- count offset))))
                (if (= n 0)
                    (if (= offset 0)
                        (eof-object)
                        (error "socket-read-exact: unexpected EOF" offset count))
                    (loop (+ offset n))))))))

    ;; Buffered CRLF- or LF-terminated line reader.
    ;; Scans the 8KB socket read buffer directly (1 recv per chunk, zero consing).
    (define (find-lf bv start end)
      (let loop ((i start))
        (cond
          ((>= i end) #f)
          ((= (bytevector-u8-ref bv i) 10) i)
          (else (loop (+ i 1))))))

    (define (strip-cr bv start end)
      (if (and (> end start) (= (bytevector-u8-ref bv (- end 1)) 13))
          (- end 1)
          end))

    (define socket-read-line
      (case-lambda
        ((sock) (socket-read-line sock 65536))
        ((sock max-len)
         (unless (tcp-socket? sock)
           (error "socket-read-line: expected a tcp-socket" sock))
         (let ((rpos (tcp-socket-rpos sock))
               (rlen (tcp-socket-rlen sock)))
           ;; Fast path: buffer already has a complete line
           (let ((nl (and (< rpos rlen)
                          (find-lf (tcp-socket-rbuf sock) rpos rlen))))
             (if nl
                 (let* ((buf (tcp-socket-rbuf sock))
                        (end (strip-cr buf rpos nl)))
                   (when (> (- nl rpos) max-len)
                     (error "socket-read-line: line exceeds max-len" max-len))
                   (tcp-socket-rpos-set! sock (+ nl 1))
                   (utf8->string (bytevector-copy buf rpos end)))
                 ;; Slow path: fill buffer (and stitch chunks only if line wraps)
                 (let ((out #f) (total 0))
                   (let loop ()
                     (let ((pos (tcp-socket-rpos sock))
                           (len (tcp-socket-rlen sock)))
                       (cond
                         ((< pos len)
                          (let* ((buf (tcp-socket-rbuf sock))
                                 (found (find-lf buf pos len)))
                            (if found
                                (let ((seg-len (- found pos)))
                                  (when (> (+ total seg-len) max-len)
                                    (error "socket-read-line: line exceeds max-len" max-len))
                                  (tcp-socket-rpos-set! sock (+ found 1))
                                  (if (not out)
                                      (utf8->string
                                        (bytevector-copy buf pos (strip-cr buf pos found)))
                                      (begin
                                        (write-bytevector buf out pos found)
                                        (let* ((full (get-output-bytevector out))
                                               (flen (bytevector-length full))
                                               (end (strip-cr full 0 flen)))
                                          (utf8->string
                                            (if (= end flen) full (bytevector-copy full 0 end)))))))
                                (begin
                                  (when (> (+ total (- len pos)) max-len)
                                    (error "socket-read-line: line exceeds max-len" max-len))
                                  (unless out (set! out (open-output-bytevector)))
                                  (write-bytevector buf out pos len)
                                  (set! total (+ total (- len pos)))
                                  (tcp-socket-rpos-set! sock len)
                                  (loop)))))
                         (else
                          (let ((n (tcp-fill-buf! sock)))
                            (if (= n 0)
                                (if (not out)
                                    (eof-object)
                                    (let* ((full (get-output-bytevector out))
                                           (flen (bytevector-length full))
                                           (end (strip-cr full 0 flen)))
                                      (utf8->string
                                        (if (= end flen) full (bytevector-copy full 0 end)))))
                                (loop))))))))))))))

    ;; UDP API
    (define udp-open
      (case-lambda
        (() (make-udp-socket (%net-udp-open #f)))
        ((ipv6?) (make-udp-socket (%net-udp-open ipv6?)))))

    (define (udp-bind! sock host port)
      (unless (udp-socket? sock)
        (error "udp-bind!: expected a udp-socket" sock))
      (%net-udp-bind (udp-socket-id sock) host port))

    (define (udp-local-port sock)
      (%net-local-port (socket-id-of sock "udp-local-port")))

    (define (udp-send-to sock data host port)
      (unless (udp-socket? sock)
        (error "udp-send-to: expected a udp-socket" sock))
      (let* ((id (udp-socket-id sock))
             (bv (if (string? data) (string->utf8 data) data))
             (len (bytevector-length bv)))
        (let loop ()
          (let ((res (%net-udp-send-to id bv 0 len host port)))
            (if (eq? res 'would-block)
                (let ((w (wait-io id IO-WRITE #f)))
                  (if (< w 0)
                      (error "udp-send-to: socket closed")
                      (loop)))
                res)))))

    (define udp-receive-from
      (case-lambda
        ((sock) (udp-receive-from sock 65536))
        ((sock max-bytes)
         (unless (udp-socket? sock)
           (error "udp-receive-from: expected a udp-socket" sock))
         (when (< max-bytes 0)
           (error "udp-receive-from: negative max-bytes" max-bytes))
         (let ((id (udp-socket-id sock))
               (bv (make-bytevector max-bytes)))
           (let loop ()
             (let ((res (%net-udp-recv-from id bv 0 max-bytes)))
               (if (eq? res 'would-block)
                   (let ((w (wait-io id IO-READ #f)))
                     (if (< w 0)
                         (error "udp-receive-from: socket closed")
                         (loop)))
                   (let ((n (vector-ref res 0))
                         (host (vector-ref res 1))
                         (port (vector-ref res 2)))
                     (values (bytevector-copy bv 0 n) host port)))))))))

    (define (udp-close sock)
      (%net-close (socket-id-of sock "udp-close")))))
