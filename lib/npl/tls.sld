;; (npl tls) — Nonblocking TLS 1.2/1.3 client over Mbed TLS 3.6 + (npl net).
;;
;; All socket I/O goes through (npl net)'s nonblocking <tcp-socket> (parking
;; virtual threads on io-poller and honoring socket-timeout), while libnpl_tls
;; runs Mbed TLS over an in-memory BIO with zero blocking syscalls.
(define-library (npl tls)
  (export tls-available? tls-version
          tls-config? make-tls-config default-tls-config
          tls-config-free! tls-config-verify-set!
          tls-config-add-ca-pem! tls-config-add-ca-file!
          tls-config-load-system-ca!
          tls-socket? tls-connect tls-wrap-client
          tls-read tls-read-exact tls-read-line
          tls-write tls-write-all
          tls-timeout tls-timeout-set!
          tls-close
          tls-peer-verified? tls-protocol-version tls-cipher-suite
          tls-open-session-count)
  (import (scheme base)
          (scheme case-lambda)
          (npl ffi)
          (npl fs)
          (npl native)
          (npl net)
          (npl thread virtual))
  (begin
    (native-package "npl_tls"))
  (cond-expand
    (npl-native-linked
     (begin
       (define-c-primitive (%tls-available (ignored any)) any
         "npl_tls_available")
       (define-c-primitive (%tls-version (buf bytevector)) fixnum
         "npl_tls_version")
       (define-c-primitive (%tls-config-new (ignored any)) fixnum
         "npl_tls_config_new")
       (define-c-primitive (%tls-config-free (cfg fixnum)) fixnum
         "npl_tls_config_free")
       (define-c-primitive (%tls-config-set-verify (cfg fixnum) (v any)) fixnum
         "npl_tls_config_set_verify")
       (define-c-primitive (%tls-config-add-ca-pem (cfg fixnum)
                                                   (pem bytevector)) fixnum
         "npl_tls_config_add_ca_pem")
       (define-c-primitive (%tls-config-load-system-ca (cfg fixnum)) fixnum
         "npl_tls_config_load_system_ca")
       (define-c-primitive (%tls-session-new (cfg fixnum)
                                             (host bytevector)) fixnum
         "npl_tls_session_new")
       (define-c-primitive (%tls-session-free (s fixnum)) fixnum
         "npl_tls_session_free")
       (define-c-primitive (%tls-session-guard-push (s fixnum)) fixnum
         "npl_tls_session_guard_push")
       (define-c-primitive (%tls-session-guard-pop (ignored any)) fixnum
         "npl_tls_session_guard_pop")
       (define-c-primitive (%tls-feed (s fixnum) (bv bytevector)
                                      (start fixnum) (len fixnum)) fixnum
         "npl_tls_feed")
       (define-c-primitive (%tls-out-pending (s fixnum)) fixnum
         "npl_tls_out_pending")
       (define-c-primitive (%tls-drain (s fixnum) (bv bytevector)
                                       (max-len fixnum)) fixnum
         "npl_tls_drain")
       (define-c-primitive (%tls-handshake (s fixnum)) fixnum
         "npl_tls_handshake")
       (define-c-primitive (%tls-read (s fixnum) (bv bytevector)
                                      (start fixnum) (len fixnum)) fixnum
         "npl_tls_read")
       (define-c-primitive (%tls-write (s fixnum) (bv bytevector)
                                       (start fixnum) (len fixnum)) fixnum
         "npl_tls_write")
       (define-c-primitive (%tls-close-notify (s fixnum)) fixnum
         "npl_tls_close_notify")
       (define-c-primitive (%tls-peer-verified (s fixnum)) fixnum
         "npl_tls_peer_verified")
       (define-c-primitive (%tls-info (s fixnum) (kind fixnum)
                                      (buf bytevector)) fixnum
         "npl_tls_info")
       (define-c-primitive (%tls-error-string (code fixnum)
                                              (buf bytevector)) fixnum
         "npl_tls_error_string")
       (define-c-primitive (%tls-open-count (ignored any)) fixnum
         "npl_tls_open_count")

       (define (ensure-loaded!)
         (if (%tls-available 0) #t #f))))
    (else
     (begin
       (define tls-lib-loaded? #f)
       (define %tls-available #f)
       (define %tls-version #f)
       (define %tls-config-new #f)
       (define %tls-config-free #f)
       (define %tls-config-set-verify #f)
       (define %tls-config-add-ca-pem #f)
       (define %tls-config-load-system-ca #f)
       (define %tls-session-new #f)
       (define %tls-session-free #f)
       (define %tls-session-guard-push #f)
       (define %tls-session-guard-pop #f)
       (define %tls-feed #f)
       (define %tls-out-pending #f)
       (define %tls-drain #f)
       (define %tls-handshake #f)
       (define %tls-read #f)
       (define %tls-write #f)
       (define %tls-close-notify #f)
       (define %tls-peer-verified #f)
       (define %tls-info #f)
       (define %tls-error-string #f)
       (define %tls-open-count #f)

       (define (ensure-loaded!)
         (if tls-lib-loaded?
             (if (%tls-available 0) #t #f)
             (let ((path (native-library-path "npl_tls")))
               (if (not path)
                   #f
                   (let ((loaded (ffi-load-library path)))
                     (if (string? loaded)
                         #f
                         (begin
                           (set! %tls-available
                                 (ffi-procedure "npl_tls_available" 1))
                           (set! %tls-version
                                 (ffi-procedure "npl_tls_version" 1))
                           (set! %tls-config-new
                                 (ffi-procedure "npl_tls_config_new" 1))
                           (set! %tls-config-free
                                 (ffi-procedure "npl_tls_config_free" 1))
                           (set! %tls-config-set-verify
                                 (ffi-procedure "npl_tls_config_set_verify" 2))
                           (set! %tls-config-add-ca-pem
                                 (ffi-procedure "npl_tls_config_add_ca_pem" 2))
                           (set! %tls-config-load-system-ca
                                 (ffi-procedure "npl_tls_config_load_system_ca" 1))
                           (set! %tls-session-new
                                 (ffi-procedure "npl_tls_session_new" 2))
                           (set! %tls-session-free
                                 (ffi-procedure "npl_tls_session_free" 1))
                           (set! %tls-session-guard-push
                                 (ffi-procedure "npl_tls_session_guard_push" 1))
                           (set! %tls-session-guard-pop
                                 (ffi-procedure "npl_tls_session_guard_pop" 1))
                           (set! %tls-feed
                                 (ffi-procedure "npl_tls_feed" 4))
                           (set! %tls-out-pending
                                 (ffi-procedure "npl_tls_out_pending" 1))
                           (set! %tls-drain
                                 (ffi-procedure "npl_tls_drain" 3))
                           (set! %tls-handshake
                                 (ffi-procedure "npl_tls_handshake" 1))
                           (set! %tls-read
                                 (ffi-procedure "npl_tls_read" 4))
                           (set! %tls-write
                                 (ffi-procedure "npl_tls_write" 4))
                           (set! %tls-close-notify
                                 (ffi-procedure "npl_tls_close_notify" 1))
                           (set! %tls-peer-verified
                                 (ffi-procedure "npl_tls_peer_verified" 1))
                           (set! %tls-info
                                 (ffi-procedure "npl_tls_info" 3))
                           (set! %tls-error-string
                                 (ffi-procedure "npl_tls_error_string" 2))
                           (set! %tls-open-count
                                 (ffi-procedure "npl_tls_open_count" 1))
                           (set! tls-lib-loaded?
                                 (and %tls-available %tls-version
                                      %tls-config-new %tls-session-new
                                      %tls-handshake %tls-read %tls-write
                                      #t))
                           (and tls-lib-loaded?
                                (if (%tls-available 0) #t #f))))))))))))
  (begin
    (define TLS-WANT-READ -1)
    (define TLS-WANT-WRITE -2)
    (define TLS-IO-CHUNK 8192)
    (define TLS-RBUF-SIZE 8192)
    (define TLS-CLOSE-TIMEOUT-MS 2000)

    (define (tls-available?)
      (ensure-loaded!))

    (define (require-tls who)
      (unless (tls-available?)
        (error (string-append who ": TLS support not enabled (rebuild with -DNPL_ENABLE_TLS=ON)"))))

    (define (tls-error-message code)
      (let* ((buf (make-bytevector 256))
             (n (%tls-error-string code buf)))
        (if (> n 0)
            (utf8->string (bytevector-copy buf 0 n))
            (string-append "TLS error " (number->string code)))))

    (define (raise-tls-error who code)
      (error (string-append who ": " (tls-error-message code)) code))

    (define (tls-version)
      (if (not (tls-available?))
          ""
          (let* ((buf (make-bytevector 32))
                 (n (%tls-version buf)))
            (when (< n 0) (raise-tls-error "tls-version" n))
            (utf8->string (bytevector-copy buf 0 n)))))

    (define (tls-open-session-count)
      (if (tls-available?)
          (%tls-open-count 0)
          0))

    ;; ---- Configuration ----

    (define-record-type <tls-config>
      (%make-tls-config id closed?)
      tls-config?
      (id tls-config-id)
      (closed? tls-config-closed? tls-config-closed-set!))

    (define (require-open-config cfg who)
      (unless (tls-config? cfg)
        (error (string-append who ": expected a tls-config") cfg))
      (when (tls-config-closed? cfg)
        (error (string-append who ": tls-config has been freed"))))

    (define (make-tls-config)
      (require-tls "make-tls-config")
      (let ((id (%tls-config-new 0)))
        (when (<= id 0) (raise-tls-error "make-tls-config" id))
        (%make-tls-config id #f)))

    (define cached-default-config #f)

    (define (tls-config-free! cfg)
      (unless (tls-config? cfg)
        (error "tls-config-free!: expected a tls-config" cfg))
      (when (eq? cfg cached-default-config)
        (set! cached-default-config #f))
      (unless (tls-config-closed? cfg)
        (tls-config-closed-set! cfg #t)
        (%tls-config-free (tls-config-id cfg)))
      (values))

    (define (tls-config-verify-set! cfg verify?)
      (require-open-config cfg "tls-config-verify-set!")
      (let ((rc (%tls-config-set-verify (tls-config-id cfg) (if verify? #t #f))))
        (when (< rc 0) (raise-tls-error "tls-config-verify-set!" rc)))
      (values))

    (define (tls-config-add-ca-pem! cfg pem)
      (require-open-config cfg "tls-config-add-ca-pem!")
      (let ((bv (cond
                  ((bytevector? pem) pem)
                  ((string? pem) (string->utf8 pem))
                  (else (error "tls-config-add-ca-pem!: expected string or bytevector"
                               pem)))))
        (let ((rc (%tls-config-add-ca-pem (tls-config-id cfg) bv)))
          (when (< rc 0) (raise-tls-error "tls-config-add-ca-pem!" rc))))
      (values))

    (define (tls-config-add-ca-file! cfg path)
      (require-open-config cfg "tls-config-add-ca-file!")
      (unless (string? path)
        (error "tls-config-add-ca-file!: expected a path string" path))
      (tls-config-add-ca-pem! cfg (read-file-bytevector path)))

    (define (tls-config-load-system-ca! cfg)
      (require-open-config cfg "tls-config-load-system-ca!")
      (let ((rc (%tls-config-load-system-ca (tls-config-id cfg))))
        (when (< rc 0) (raise-tls-error "tls-config-load-system-ca!" rc)))
      (values))

    (define (default-tls-config)
      (require-tls "default-tls-config")
      (if (and cached-default-config
               (not (tls-config-closed? cached-default-config)))
          cached-default-config
          (let ((cfg (make-tls-config)))
            (guard (exn
                     (else
                      (tls-config-free! cfg)
                      (raise exn)))
              (tls-config-load-system-ca! cfg))
            (set! cached-default-config cfg)
            cfg)))

    ;; ---- TLS socket and memory-BIO pump ----

    (define-record-type <tls-socket>
      (%make-tls-socket tcp session rbuf rpos rlen iobuf closed?)
      tls-socket?
      (tcp tls-sock-tcp)
      (session tls-sock-session)
      (rbuf tls-sock-rbuf tls-sock-rbuf-set!)
      (rpos tls-sock-rpos tls-sock-rpos-set!)
      (rlen tls-sock-rlen tls-sock-rlen-set!)
      (iobuf tls-sock-iobuf)
      (closed? tls-sock-closed? tls-sock-closed-set!))

    (define (require-open-tls sock who)
      (unless (tls-socket? sock)
        (error (string-append who ": expected a tls-socket") sock))
      (when (tls-sock-closed? sock)
        (error (string-append who ": TLS socket is closed"))))

    (define (invalidate-tls-socket! sock)
      (unless (tls-sock-closed? sock)
        (let ((sid (tls-sock-session sock))
              (tcp (tls-sock-tcp sock)))
          (tls-sock-closed-set! sock #t)
          (%tls-session-free sid)
          (guard (exn (else #f)) (socket-close tcp)))))

    (define (flush-outgoing! sock)
      (let ((sid (tls-sock-session sock))
            (tcp (tls-sock-tcp sock))
            (buf (tls-sock-iobuf sock)))
        (let loop ()
          (let ((pending (%tls-out-pending sid)))
            (when (> pending 0)
              (let* ((want (min pending (bytevector-length buf)))
                     (n (%tls-drain sid buf want)))
                (when (> n 0)
                  (guard (exn
                           (else
                            (invalidate-tls-socket! sock)
                            (raise exn)))
                    (socket-write-all tcp (bytevector-copy buf 0 n)))
                  (loop))))))))

    (define (fill-incoming! sock)
      (let* ((sid (tls-sock-session sock))
             (tcp (tls-sock-tcp sock))
             (buf (tls-sock-iobuf sock))
             (n (socket-read tcp buf 0 (bytevector-length buf))))
        (if (= n 0)
            #f
            (let ((rc (%tls-feed sid buf 0 n)))
              (when (< rc 0) (raise-tls-error "tls-feed" rc))
              #t))))

    (define (run-handshake! sock)
      (let ((sid (tls-sock-session sock)))
        (let loop ()
          (let ((rc (%tls-handshake sid)))
            (flush-outgoing! sock)
            (cond
              ((= rc 0) (values))
              ((= rc TLS-WANT-WRITE) (loop))
              ((= rc TLS-WANT-READ)
               (unless (fill-incoming! sock)
                 (error "tls-connect: peer closed connection during handshake"))
               (loop))
              (else (raise-tls-error "tls-connect" rc)))))))

    (define tls-wrap-client
      (case-lambda
        ((tcp hostname)
         (tls-wrap-client tcp hostname (default-tls-config)))
        ((tcp hostname cfg)
         (require-tls "tls-wrap-client")
         (unless (tcp-socket? tcp)
           (error "tls-wrap-client: expected a tcp-socket" tcp))
         (unless (and (string? hostname) (> (string-length hostname) 0))
           (error "tls-wrap-client: expected a non-empty hostname" hostname))
         (require-open-config cfg "tls-wrap-client")
         (let ((sid (%tls-session-new (tls-config-id cfg)
                                      (string->utf8 hostname))))
           (when (<= sid 0) (raise-tls-error "tls-wrap-client" sid))
           (let ((sock (%make-tls-socket tcp sid #f 0 0
                                         (make-bytevector TLS-IO-CHUNK) #f))
                 (guarded? (not (current-virtual-thread))))
             (when guarded? (%tls-session-guard-push sid))
             (guard (exn
                      (else
                       (when guarded? (%tls-session-guard-pop 0))
                       (unless (tls-sock-closed? sock)
                         (tls-sock-closed-set! sock #t)
                         (%tls-session-free sid))
                       (raise exn)))
               (run-handshake! sock)
               (when guarded? (%tls-session-guard-pop 0)))
             sock)))))

    (define tls-connect
      (case-lambda
        ((host port)
         (tls-connect host port (default-tls-config)))
        ((host port cfg)
         (require-tls "tls-connect")
         (let ((tcp (tcp-connect host port)))
           (guard (exn
                    (else
                     (guard (close-exn (else #f)) (socket-close tcp))
                     (raise exn)))
             (tls-wrap-client tcp host cfg))))))

    (define (tls-ensure-rbuf! sock)
      (or (tls-sock-rbuf sock)
          (let ((bv (make-bytevector TLS-RBUF-SIZE)))
            (tls-sock-rbuf-set! sock bv)
            bv)))

    (define (raw-tls-read! sock bv start len)
      (let ((sid (tls-sock-session sock)))
        (let loop ()
          (let ((rc (%tls-read sid bv start len)))
            (flush-outgoing! sock)
            (cond
              ((>= rc 0) rc)
              ((= rc TLS-WANT-WRITE) (loop))
              ((= rc TLS-WANT-READ)
               (unless (fill-incoming! sock)
                 (error "tls-read: peer closed connection without TLS close_notify"))
               (loop))
              (else (raise-tls-error "tls-read" rc)))))))

    (define (tls-fill-buf! sock)
      (let* ((buf (tls-ensure-rbuf! sock))
             (n (raw-tls-read! sock buf 0 TLS-RBUF-SIZE)))
        (tls-sock-rpos-set! sock 0)
        (tls-sock-rlen-set! sock n)
        n))

    (define tls-read
      (case-lambda
        ((sock max-bytes)
         (require-open-tls sock "tls-read")
         (if (= max-bytes 0)
             #u8()
             (let* ((bv (make-bytevector max-bytes))
                    (n (tls-read sock bv 0 max-bytes)))
               (cond
                 ((= n 0) (eof-object))
                 ((= n max-bytes) bv)
                 (else (bytevector-copy bv 0 n))))))
        ((sock bv start len)
         (require-open-tls sock "tls-read")
         (let ((rpos (tls-sock-rpos sock))
               (rlen (tls-sock-rlen sock)))
           (cond
             ((< rpos rlen)
              (let ((take (min len (- rlen rpos))))
                (bytevector-copy! bv start (tls-sock-rbuf sock)
                                  rpos (+ rpos take))
                (tls-sock-rpos-set! sock (+ rpos take))
                take))
             (else
              (raw-tls-read! sock bv start len)))))))

    (define (tls-read-exact sock n)
      (require-open-tls sock "tls-read-exact")
      (if (= n 0)
          #u8()
          (let ((out (make-bytevector n)))
            (let loop ((got 0))
              (if (= got n)
                  out
                  (let ((k (tls-read sock out got (- n got))))
                    (if (= k 0)
                        (eof-object)
                        (loop (+ got k)))))))))

    (define tls-read-line
      (case-lambda
        ((sock) (tls-read-line sock 65536))
        ((sock max-len)
         (require-open-tls sock "tls-read-line")
         (let ((out (open-output-bytevector)))
           (let loop ((total 0))
             (let ((rpos (tls-sock-rpos sock))
                   (rlen (tls-sock-rlen sock)))
               (if (< rpos rlen)
                   (let* ((buf (tls-sock-rbuf sock))
                          (nl (let scan ((i rpos))
                                (cond
                                  ((= i rlen) #f)
                                  ((= (bytevector-u8-ref buf i) 10) i)
                                  (else (scan (+ i 1)))))))
                     (if nl
                         (let ((chunk-len (- nl rpos)))
                           (when (> (+ total chunk-len) max-len)
                             (error "tls-read-line: line exceeds maximum length"
                                    max-len))
                           (write-bytevector buf out rpos nl)
                           (tls-sock-rpos-set! sock (+ nl 1))
                           (let* ((bv (get-output-bytevector out))
                                  (blen (bytevector-length bv))
                                  (trimmed
                                    (if (and (> blen 0)
                                             (= (bytevector-u8-ref bv (- blen 1)) 13))
                                        (bytevector-copy bv 0 (- blen 1))
                                        bv)))
                             (utf8->string trimmed)))
                         (let ((chunk-len (- rlen rpos)))
                           (when (> (+ total chunk-len) max-len)
                             (error "tls-read-line: line exceeds maximum length"
                                    max-len))
                           (write-bytevector buf out rpos rlen)
                           (tls-sock-rpos-set! sock rlen)
                           (loop (+ total chunk-len)))))
                   (let ((n (tls-fill-buf! sock)))
                     (if (= n 0)
                         (if (= total 0)
                             (eof-object)
                             (let* ((bv (get-output-bytevector out))
                                    (blen (bytevector-length bv))
                                    (trimmed
                                      (if (and (> blen 0)
                                               (= (bytevector-u8-ref bv (- blen 1)) 13))
                                          (bytevector-copy bv 0 (- blen 1))
                                          bv)))
                               (utf8->string trimmed)))
                         (loop total))))))))))

    (define tls-write
      (case-lambda
        ((sock data)
         (let ((bv (if (string? data) (string->utf8 data) data)))
           (tls-write sock bv 0 (bytevector-length bv))))
        ((sock bv start len)
         (require-open-tls sock "tls-write")
         (if (= len 0)
             0
             (let ((sid (tls-sock-session sock)))
               (let loop ()
                 (let ((rc (%tls-write sid bv start len)))
                   (flush-outgoing! sock)
                   (cond
                     ((>= rc 0) rc)
                     ((= rc TLS-WANT-WRITE) (loop))
                     ((= rc TLS-WANT-READ)
                      (unless (fill-incoming! sock)
                        (error "tls-write: peer closed connection"))
                      (loop))
                     (else (raise-tls-error "tls-write" rc))))))))))

    (define (tls-write-all sock data)
      (let* ((bv (if (string? data) (string->utf8 data) data))
             (total (bytevector-length bv)))
        (let loop ((sent 0))
          (when (< sent total)
            (let ((n (tls-write sock bv sent (- total sent))))
              (when (= n 0)
                (error "tls-write-all: connection closed during write"))
              (loop (+ sent n)))))))

    (define (tls-timeout sock)
      (unless (tls-socket? sock)
        (error "tls-timeout: expected a tls-socket" sock))
      (socket-timeout (tls-sock-tcp sock)))

    (define (tls-timeout-set! sock ms)
      (unless (tls-socket? sock)
        (error "tls-timeout-set!: expected a tls-socket" sock))
      (socket-timeout-set! (tls-sock-tcp sock) ms))

    (define (tls-close sock)
      (unless (tls-socket? sock)
        (error "tls-close: expected a tls-socket" sock))
      (unless (tls-sock-closed? sock)
        (let ((sid (tls-sock-session sock))
              (tcp (tls-sock-tcp sock)))
          (guard (exn (else #f))
            (let ((cur (socket-timeout tcp)))
              (when (or (not cur) (> cur TLS-CLOSE-TIMEOUT-MS))
                (socket-timeout-set! tcp TLS-CLOSE-TIMEOUT-MS)))
            (%tls-close-notify sid)
            (flush-outgoing! sock))
          (invalidate-tls-socket! sock)))
      (values))

    (define (tls-peer-verified? sock)
      (require-open-tls sock "tls-peer-verified?")
      (= (%tls-peer-verified (tls-sock-session sock)) 1))

    (define (tls-info-string sock kind who)
      (require-open-tls sock who)
      (let* ((buf (make-bytevector 128))
             (n (%tls-info (tls-sock-session sock) kind buf)))
        (when (< n 0) (raise-tls-error who n))
        (utf8->string (bytevector-copy buf 0 n))))

    (define (tls-protocol-version sock)
      (tls-info-string sock 0 "tls-protocol-version"))

    (define (tls-cipher-suite sock)
      (tls-info-string sock 1 "tls-cipher-suite"))))
