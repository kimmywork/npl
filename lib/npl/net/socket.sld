;; (npl net socket) — SRFI 106 Basic Socket Interface over (npl net) and (npl port custom).
(define-library (npl net socket)
  (export make-client-socket
          make-server-socket
          socket?
          socket-merge-flags
          socket-purge-flags
          socket-accept
          socket-send
          socket-recv
          socket-shutdown
          socket-close
          socket-input-port
          socket-output-port
          call-with-socket
          *af-unspec*
          *af-inet*
          *af-inet6*
          *sock-stream*
          *sock-dgram*
          *ai-canonname*
          *ai-numerichost*
          *ai-v4mapped*
          *ai-all*
          *ai-addrconfig*
          *ipproto-ip*
          *ipproto-tcp*
          *ipproto-udp*
          *msg-peek*
          *msg-oob*
          *msg-waitall*
          *shut-rd*
          *shut-wr*
          *shut-rdwr*
          address-family
          address-info
          socket-domain
          ip-protocol
          message-type
          shutdown-method)
  (import (scheme base)
          (scheme case-lambda)
          (npl net)
          (npl port custom)
          (npl thread))
  (begin
    ;; Track default peer (host . port) for UDP client sockets created via
    ;; make-client-socket so socket-close / socket-shutdown stay directly
    ;; re-exported from (npl net) without export-origin overlap.
    (define *dgram-peers-mu* (make-mutex))
    (define *dgram-peers* '())

    (define (dgram-peer-set! sock host port)
      (mutex-lock! *dgram-peers-mu*)
      (set! *dgram-peers* (cons (cons sock (cons host port)) *dgram-peers*))
      (mutex-unlock! *dgram-peers-mu*))

    (define (dgram-peer-ref sock)
      (mutex-lock! *dgram-peers-mu*)
      (let ((p (assq sock *dgram-peers*)))
        (mutex-unlock! *dgram-peers-mu*)
        (and p (cdr p))))

    (define (dgram-peer-delete! sock)
      (mutex-lock! *dgram-peers-mu*)
      (set! *dgram-peers*
            (let loop ((xs *dgram-peers*) (acc '()))
              (cond
                ((null? xs) (reverse acc))
                ((eq? (caar xs) sock) (loop (cdr xs) acc))
                (else (loop (cdr xs) (cons (car xs) acc))))))
      (mutex-unlock! *dgram-peers-mu*))

    (define (flag-ior a b)
      (let loop ((x a) (y b) (bit 1) (acc 0))
        (if (and (= x 0) (= y 0))
            acc
            (let ((bx (modulo x 2)) (by (modulo y 2)))
              (loop (quotient x 2) (quotient y 2) (* bit 2)
                    (if (or (= bx 1) (= by 1)) (+ acc bit) acc))))))

    (define (flag-andnot a b)
      (let loop ((x a) (y b) (bit 1) (acc 0))
        (if (= x 0)
            acc
            (let ((bx (modulo x 2)) (by (modulo y 2)))
              (loop (quotient x 2) (quotient y 2) (* bit 2)
                    (if (and (= bx 1) (= by 0)) (+ acc bit) acc))))))

    ;; Standard SRFI 106 constants
    (define *af-unspec* 0)
    (define *af-inet* 2)
    (define *af-inet6* 10)

    (define *sock-stream* 1)
    (define *sock-dgram* 2)

    (define *ai-canonname* 2)
    (define *ai-numerichost* 4)
    (define *ai-v4mapped* 8)
    (define *ai-all* 16)
    (define *ai-addrconfig* 32)

    (define *ipproto-ip* 0)
    (define *ipproto-tcp* 6)
    (define *ipproto-udp* 17)

    (define *msg-oob* 1)
    (define *msg-peek* 2)
    (define *msg-waitall* 256)

    (define *shut-rd* 0)
    (define *shut-wr* 1)
    (define *shut-rdwr* 2)

    ;; Symbolic flag helpers
    (define-syntax address-family
      (syntax-rules (inet inet6 unspec)
        ((address-family inet) *af-inet*)
        ((address-family inet6) *af-inet6*)
        ((address-family unspec) *af-unspec*)))

    (define-syntax socket-domain
      (syntax-rules (stream datagram)
        ((socket-domain stream) *sock-stream*)
        ((socket-domain datagram) *sock-dgram*)))

    (define-syntax ip-protocol
      (syntax-rules (ip tcp udp)
        ((ip-protocol ip) *ipproto-ip*)
        ((ip-protocol tcp) *ipproto-tcp*)
        ((ip-protocol udp) *ipproto-udp*)))

    (define-syntax address-info
      (syntax-rules (canoname canonname numerichost v4mapped all addrconfig)
        ((address-info) 0)
        ((address-info canoname rest ...) (flag-ior *ai-canonname* (address-info rest ...)))
        ((address-info canonname rest ...) (flag-ior *ai-canonname* (address-info rest ...)))
        ((address-info numerichost rest ...) (flag-ior *ai-numerichost* (address-info rest ...)))
        ((address-info v4mapped rest ...) (flag-ior *ai-v4mapped* (address-info rest ...)))
        ((address-info all rest ...) (flag-ior *ai-all* (address-info rest ...)))
        ((address-info addrconfig rest ...) (flag-ior *ai-addrconfig* (address-info rest ...)))))

    (define-syntax message-type
      (syntax-rules (none peek oob wait-all)
        ((message-type) 0)
        ((message-type none rest ...) (message-type rest ...))
        ((message-type peek rest ...) (flag-ior *msg-peek* (message-type rest ...)))
        ((message-type oob rest ...) (flag-ior *msg-oob* (message-type rest ...)))
        ((message-type wait-all rest ...) (flag-ior *msg-waitall* (message-type rest ...)))))

    (define-syntax shutdown-method
      (syntax-rules (read write)
        ((shutdown-method read) *shut-rd*)
        ((shutdown-method write) *shut-wr*)
        ((shutdown-method read write) *shut-rdwr*)
        ((shutdown-method write read) *shut-rdwr*)))

    (define (socket-merge-flags flag . flags)
      (let loop ((xs flags) (acc flag))
        (if (null? xs)
            acc
            (loop (cdr xs) (flag-ior acc (car xs))))))

    (define (socket-purge-flags base-flag . flags)
      (let loop ((xs flags) (acc base-flag))
        (if (null? xs)
            acc
            (loop (cdr xs) (flag-andnot acc (car xs))))))

    (define (parse-service service)
      (cond
        ((exact-integer? service) service)
        ((string? service)
         (let ((n (string->number service)))
           (cond
             ((and n (exact-integer? n)) n)
             ((string=? service "http") 80)
             ((string=? service "https") 443)
             ((string=? service "ssh") 22)
             ((string=? service "ftp") 21)
             ((string=? service "smtp") 25)
             ((string=? service "dns") 53)
             (else (error 'parse-service "unknown service name" service)))))
        (else (error 'parse-service "expected service string or port integer" service))))

    (define (socket? x)
      (or (tcp-socket? x) (tcp-listener? x) (udp-socket? x)))

    (define make-client-socket
      (case-lambda
        ((node service)
         (make-client-socket node service *af-inet* *sock-stream*
                             (socket-merge-flags *ai-v4mapped* *ai-addrconfig*)
                             *ipproto-ip*))
        ((node service ai-family)
         (make-client-socket node service ai-family *sock-stream*
                             (socket-merge-flags *ai-v4mapped* *ai-addrconfig*)
                             *ipproto-ip*))
        ((node service ai-family ai-socktype)
         (make-client-socket node service ai-family ai-socktype
                             (socket-merge-flags *ai-v4mapped* *ai-addrconfig*)
                             *ipproto-ip*))
        ((node service ai-family ai-socktype ai-flags)
         (make-client-socket node service ai-family ai-socktype ai-flags *ipproto-ip*))
        ((node service ai-family ai-socktype ai-flags ai-protocol)
         (unless (string? node)
           (error 'make-client-socket "expected node hostname string" node))
         (let ((port (parse-service service)))
           (if (= ai-socktype *sock-dgram*)
               (let ((u (udp-open (= ai-family *af-inet6*))))
                 (dgram-peer-set! u node port)
                 u)
               (tcp-connect node port))))))

    (define make-server-socket
      (case-lambda
        ((service)
         (make-server-socket service *af-inet* *sock-stream* *ipproto-ip*))
        ((service ai-family)
         (make-server-socket service ai-family *sock-stream* *ipproto-ip*))
        ((service ai-family ai-socktype)
         (make-server-socket service ai-family ai-socktype *ipproto-ip*))
        ((service ai-family ai-socktype ai-protocol)
         (let ((port (parse-service service))
               (host (if (= ai-family *af-inet6*) "::" "127.0.0.1")))
           (if (= ai-socktype *sock-dgram*)
               (let ((u (udp-open (= ai-family *af-inet6*))))
                 (udp-bind! u host port)
                 u)
               (tcp-listen host port))))))

    (define (socket-accept sock)
      (tcp-accept sock))

    (define socket-send
      (case-lambda
        ((sock bv) (socket-send sock bv 0))
        ((sock bv flags)
         (unless (and (exact-integer? flags) (= flags 0))
           (error 'socket-send "non-zero flags are not supported" flags))
         (let ((peer (and (udp-socket? sock) (dgram-peer-ref sock))))
           (if peer
               (udp-send-to sock bv (car peer) (cdr peer))
               (socket-write sock bv 0 (bytevector-length bv)))))))

    (define socket-recv
      (case-lambda
        ((sock size) (socket-recv sock size 0))
        ((sock size flags)
         (unless (and (exact-integer? flags) (= flags 0))
           (error 'socket-recv "non-zero flags are not supported" flags))
         (let ((peer (and (udp-socket? sock) (dgram-peer-ref sock))))
           (if peer
               (let-values (((bv _host _port) (udp-receive-from sock size)))
                 bv)
               (let ((res (socket-read sock size)))
                 (if (eof-object? res) #u8() res)))))))

    (define (socket-input-port sock)
      (make-custom-binary-input-port
        "socket-input-port"
        (lambda (bv start count)
          (let ((peer (and (udp-socket? sock) (dgram-peer-ref sock))))
            (if peer
                (let-values (((chunk _host _port) (udp-receive-from sock count)))
                  (let ((n (min count (bytevector-length chunk))))
                    (bytevector-copy! bv start chunk 0 n)
                    n))
                (let ((n (socket-read sock bv start count)))
                  (if (eof-object? n) 0 n)))))
        #f
        #f
        #f))

    (define (socket-output-port sock)
      (make-custom-binary-output-port
        "socket-output-port"
        (lambda (bv start count)
          (let ((peer (and (udp-socket? sock) (dgram-peer-ref sock))))
            (if peer
                (udp-send-to sock (bytevector-copy bv start (+ start count))
                             (car peer) (cdr peer))
                (socket-write sock bv start count))))
        #f
        #f
        #f
        #f))

    (define (call-with-socket sock proc)
      (dynamic-wind
        (lambda () #f)
        (lambda () (proc sock))
        (lambda ()
          (dgram-peer-delete! sock)
          (socket-close sock))))))
