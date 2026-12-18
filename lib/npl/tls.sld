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
          tls-open-session-count
          ;; Structured TLS error condition
          tls-error? tls-error-code tls-error-message tls-error-fatal?
          ;; Client config async helpers
          tls-config-set-alpn! tls-config-set-min-version!
          tls-config-set-client-cert!
          ;; Server configuration
          make-tls-server-config tls-server-config?
          tls-server-config-reload! tls-server-config-free!
          ;; Async memory-BIO TLS session engine (client & server)
          make-tls-session tls-session?
          tls-session-feed! tls-session-handshake!
          tls-session-read! tls-session-write!
          tls-session-drain! tls-session-output-pending
          tls-session-close! tls-session-free!
          tls-session-state tls-session-peer-verified?
          tls-session-protocol-version tls-session-cipher-suite
          tls-session-sni tls-session-alpn
          tls-session-peer-certificate tls-session-channel-binding)
  (import (scheme base)
          (scheme case-lambda)
          (npl ffi)
          (npl fs)
          (npl keyword)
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
       (define-c-primitive (%tls-snap-new (cert bytevector) (key bytevector) (pwd any)) fixnum
         "npl_tls_snap_new")
       (define-c-primitive (%tls-snap-abort (h fixnum)) fixnum
         "npl_tls_snap_abort")
       (define-c-primitive (%tls-snap-add-sni (h fixnum) (host bytevector) (cert bytevector) (key bytevector)) fixnum
         "npl_tls_snap_add_sni")
       (define-c-primitive (%tls-snap-add-ca (h fixnum) (pem bytevector)) fixnum
         "npl_tls_snap_add_ca")
       (define-c-primitive (%tls-snap-set-opts (h fixnum) (verify fixnum) (minv fixnum)) fixnum
         "npl_tls_snap_set_opts")
       (define-c-primitive (%tls-snap-add-alpn (h fixnum) (proto bytevector)) fixnum
         "npl_tls_snap_add_alpn")
       (define-c-primitive (%tls-srv-config-commit (h fixnum)) fixnum
         "npl_tls_srv_config_commit")
       (define-c-primitive (%tls-srv-config-swap (cfg fixnum) (snap fixnum)) fixnum
         "npl_tls_srv_config_swap")
       (define-c-primitive (%tls-srv-config-free (cfg fixnum)) fixnum
         "npl_tls_srv_config_free")
       (define-c-primitive (%tls-async-new-server (cfg fixnum)) fixnum
         "npl_tls_async_new_server")
       (define-c-primitive (%tls-async-new-client (cfg fixnum) (host any) (minv fixnum) (alpn any) (cert any) (key any)) fixnum
         "npl_tls_async_new_client")
       (define-c-primitive (%tls-async-feed (s fixnum) (bv bytevector) (start fixnum) (len fixnum)) fixnum
         "npl_tls_async_feed")
       (define-c-primitive (%tls-async-out-pending (s fixnum)) fixnum
         "npl_tls_async_out_pending")
       (define-c-primitive (%tls-async-drain (s fixnum) (bv bytevector) (start fixnum) (len fixnum)) fixnum
         "npl_tls_async_drain")
       (define-c-primitive (%tls-async-handshake (s fixnum)) fixnum
         "npl_tls_async_handshake")
       (define-c-primitive (%tls-async-read (s fixnum) (bv bytevector) (start fixnum) (len fixnum)) fixnum
         "npl_tls_async_read")
       (define-c-primitive (%tls-async-write (s fixnum) (bv bytevector) (start fixnum) (len fixnum)) fixnum
         "npl_tls_async_write")
       (define-c-primitive (%tls-async-close (s fixnum)) fixnum
         "npl_tls_async_close")
       (define-c-primitive (%tls-async-free (s fixnum)) fixnum
         "npl_tls_async_free")
       (define-c-primitive (%tls-async-state (s fixnum)) fixnum
         "npl_tls_async_state")
       (define-c-primitive (%tls-async-peer-verified (s fixnum)) fixnum
         "npl_tls_async_peer_verified")
       (define-c-primitive (%tls-async-info (s fixnum) (kind fixnum) (buf bytevector)) fixnum
         "npl_tls_async_info")
       (define-c-primitive (%tls-async-peer-cert-pem (s fixnum) (buf bytevector)) fixnum
         "npl_tls_async_peer_cert_pem")
       (define-c-primitive (%tls-async-cb-server-ep (s fixnum) (out bytevector)) fixnum
         "npl_tls_async_cb_server_ep")
       (define-c-primitive (%tls-async-cb-exporter (s fixnum) (label bytevector) (ctx any) (out bytevector)) fixnum
         "npl_tls_async_cb_exporter")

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
       (define %tls-snap-new #f)
       (define %tls-snap-abort #f)
       (define %tls-snap-add-sni #f)
       (define %tls-snap-add-ca #f)
       (define %tls-snap-set-opts #f)
       (define %tls-snap-add-alpn #f)
       (define %tls-srv-config-commit #f)
       (define %tls-srv-config-swap #f)
       (define %tls-srv-config-free #f)
       (define %tls-async-new-server #f)
       (define %tls-async-new-client #f)
       (define %tls-async-feed #f)
       (define %tls-async-out-pending #f)
       (define %tls-async-drain #f)
       (define %tls-async-handshake #f)
       (define %tls-async-read #f)
       (define %tls-async-write #f)
       (define %tls-async-close #f)
       (define %tls-async-free #f)
       (define %tls-async-state #f)
       (define %tls-async-peer-verified #f)
       (define %tls-async-info #f)
       (define %tls-async-peer-cert-pem #f)
       (define %tls-async-cb-server-ep #f)
       (define %tls-async-cb-exporter #f)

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
                           (set! %tls-snap-new (ffi-procedure "npl_tls_snap_new" 3))
                           (set! %tls-snap-abort (ffi-procedure "npl_tls_snap_abort" 1))
                           (set! %tls-snap-add-sni (ffi-procedure "npl_tls_snap_add_sni" 4))
                           (set! %tls-snap-add-ca (ffi-procedure "npl_tls_snap_add_ca" 2))
                           (set! %tls-snap-set-opts (ffi-procedure "npl_tls_snap_set_opts" 3))
                           (set! %tls-snap-add-alpn (ffi-procedure "npl_tls_snap_add_alpn" 2))
                           (set! %tls-srv-config-commit (ffi-procedure "npl_tls_srv_config_commit" 1))
                           (set! %tls-srv-config-swap (ffi-procedure "npl_tls_srv_config_swap" 2))
                           (set! %tls-srv-config-free (ffi-procedure "npl_tls_srv_config_free" 1))
                           (set! %tls-async-new-server (ffi-procedure "npl_tls_async_new_server" 1))
                           (set! %tls-async-new-client (ffi-procedure "npl_tls_async_new_client" 6))
                           (set! %tls-async-feed (ffi-procedure "npl_tls_async_feed" 4))
                           (set! %tls-async-out-pending (ffi-procedure "npl_tls_async_out_pending" 1))
                           (set! %tls-async-drain (ffi-procedure "npl_tls_async_drain" 4))
                           (set! %tls-async-handshake (ffi-procedure "npl_tls_async_handshake" 1))
                           (set! %tls-async-read (ffi-procedure "npl_tls_async_read" 4))
                           (set! %tls-async-write (ffi-procedure "npl_tls_async_write" 4))
                           (set! %tls-async-close (ffi-procedure "npl_tls_async_close" 1))
                           (set! %tls-async-free (ffi-procedure "npl_tls_async_free" 1))
                           (set! %tls-async-state (ffi-procedure "npl_tls_async_state" 1))
                           (set! %tls-async-peer-verified (ffi-procedure "npl_tls_async_peer_verified" 1))
                           (set! %tls-async-info (ffi-procedure "npl_tls_async_info" 3))
                           (set! %tls-async-peer-cert-pem (ffi-procedure "npl_tls_async_peer_cert_pem" 2))
                           (set! %tls-async-cb-server-ep (ffi-procedure "npl_tls_async_cb_server_ep" 2))
                           (set! %tls-async-cb-exporter (ffi-procedure "npl_tls_async_cb_exporter" 4))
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

    (define (%tls-code->message code)
      (let* ((buf (make-bytevector 256))
             (n (%tls-error-string code buf)))
        (if (> n 0)
            (utf8->string (bytevector-copy buf 0 n))
            (string-append "TLS error " (number->string code)))))

    (define (raise-tls-error who code)
      (error (string-append who ": " (%tls-code->message code)) code))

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
      (%make-tls-config id closed? min-ver alpn client-cert client-key)
      tls-config?
      (id tls-config-id)
      (closed? tls-config-closed? tls-config-closed-set!)
      (min-ver tls-config-min-ver tls-config-min-ver-set!)
      (alpn tls-config-alpn tls-config-alpn-set!)
      (client-cert tls-config-client-cert tls-config-client-cert-set!)
      (client-key tls-config-client-key tls-config-client-key-set!))

    (define (require-open-config cfg who)
      (unless (tls-config? cfg)
        (error (string-append who ": expected a tls-config") cfg))
      (when (tls-config-closed? cfg)
        (error (string-append who ": tls-config has been freed"))))

    (define (make-tls-config)
      (require-tls "make-tls-config")
      (let ((id (%tls-config-new 0)))
        (when (<= id 0) (raise-tls-error "make-tls-config" id))
        (%make-tls-config id #f 2 #f #f #f)))

    (define cached-default-config #f)

    (define-record-type <tls-server-config>
      (%make-tls-server-config id closed? opts)
      tls-server-config?
      (id tls-srv-id)
      (closed? tls-srv-closed? tls-srv-closed-set!)
      (opts tls-srv-opts))

    (define (tls-config-free! cfg)
      (cond
        ((tls-server-config? cfg) (tls-server-config-free! cfg))
        ((tls-config? cfg)
         (when (eq? cfg cached-default-config)
           (set! cached-default-config #f))
         (unless (tls-config-closed? cfg)
           (tls-config-closed-set! cfg #t)
           (%tls-config-free (tls-config-id cfg)))
         (values))
        (else (error "tls-config-free!: expected a tls-config or tls-server-config" cfg))))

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
      (tls-info-string sock 1 "tls-cipher-suite"))

    ;; ---- Structured TLS Error Condition ----

    (define-record-type <tls-error>
      (make-tls-error code message fatal?)
      tls-error?
      (code tls-error-code)
      (message tls-error-message-field)
      (fatal? tls-error-fatal?))

    ;; Note: tls-error-message above is internal helper for code->string;
    ;; export accessor under the same name that accepts either <tls-error> or fixnum.
    (define (tls-error-message x)
      (if (tls-error? x)
          (tls-error-message-field x)
          (%tls-code->message x)))

    (define (raise-structured-tls-error who code)
      (let ((msg (if (= code -7)
                     "TLS 1.3 tls-exporter is unsupported by Mbed TLS 3.6 (exporter_master_secret not exposed)"
                     (%tls-code->message code))))
        (raise (make-tls-error code
                               (string-append who ": " msg)
                               #t))))

    ;; ---- Client Config Async Extensions ----

    (define (version-sym->int v who)
      (cond
        ((eq? v 'tls1.2) 2)
        ((eq? v 'tls1.3) 3)
        (else (error (string-append who ": expected 'tls1.2 or 'tls1.3") v))))

    (define (tls-config-set-min-version! cfg ver)
      (require-open-config cfg "tls-config-set-min-version!")
      (tls-config-min-ver-set! cfg (version-sym->int ver "tls-config-set-min-version!"))
      (values))

    (define (tls-config-set-alpn! cfg protos)
      (require-open-config cfg "tls-config-set-alpn!")
      (unless (list? protos)
        (error "tls-config-set-alpn!: expected list of strings" protos))
      (tls-config-alpn-set! cfg protos)
      (values))

    (define (load-pem-bytes src who)
      (cond
        ((bytevector? src) src)
        ((string? src)
         (if (let ((n (string-length src)))
               (and (>= n 10)
                    (string=? (substring src 0 5) "-----")))
             (string->utf8 src)
             (read-file-bytevector src)))
        (else (error (string-append who ": expected PEM string, bytevector, or file path") src))))

    (define (tls-config-set-client-cert! cfg cert-src key-src)
      (require-open-config cfg "tls-config-set-client-cert!")
      (tls-config-client-cert-set! cfg (load-pem-bytes cert-src "tls-config-set-client-cert!"))
      (tls-config-client-key-set! cfg (load-pem-bytes key-src "tls-config-set-client-cert!"))
      (values))

    ;; ---- Server Configuration ----


    (define (kw-name k)
      (cond
        ((keyword? k) (keyword->string k))
        ((symbol? k) (symbol->string k))
        (else #f)))

    (define *server-opt-names*
      '("certificate-chain" "private-key" "private-key-password"
        "sni-certificates" "ca-certificates" "verify-client"
        "min-version" "alpn"))

    (define (parse-server-opts args)
      (let loop ((rest args) (acc '()))
        (cond
          ((null? rest) acc)
          ((null? (cdr rest))
           (error "make-tls-server-config: missing value for keyword" (car rest)))
          (else
           (let ((name (kw-name (car rest))))
             (unless name
               (error "make-tls-server-config: expected keyword argument" (car rest)))
             (unless (member name *server-opt-names*)
               (error "make-tls-server-config: unknown keyword argument" (car rest)))
             (loop (cddr rest) (cons (cons name (cadr rest)) acc)))))))

    (define (opt-get opts name default)
      (let ((p (assoc name opts)))
        (if p (cdr p) default)))

    (define (verify-client->int v)
      (cond
        ((eq? v 'none) 0)
        ((eq? v 'optional) 1)
        ((eq? v 'required) 2)
        (else (error "make-tls-server-config: invalid #:verify-client" v))))

    (define (build-server-snapshot opts who)
      (let ((cert-src (opt-get opts "certificate-chain" #f))
            (key-src (opt-get opts "private-key" #f))
            (pwd (opt-get opts "private-key-password" #f))
            (sni-list (opt-get opts "sni-certificates" '()))
            (ca-src (opt-get opts "ca-certificates" #f))
            (verify (opt-get opts "verify-client" 'none))
            (min-ver (opt-get opts "min-version" 'tls1.2))
            (alpn (opt-get opts "alpn" '())))
        (unless cert-src (error (string-append who ": #:certificate-chain is required")))
        (unless key-src (error (string-append who ": #:private-key is required")))
        (let* ((cert-bv (load-pem-bytes cert-src who))
               (key-bv (load-pem-bytes key-src who))
               (pwd-bv (if (string? pwd) (string->utf8 pwd) #f))
               (snap (%tls-snap-new cert-bv key-bv pwd-bv)))
          (when (<= snap 0)
            (raise-structured-tls-error who snap))
          (guard (exn (else (%tls-snap-abort snap) (raise exn)))
            (let ((rc (%tls-snap-set-opts snap
                                          (verify-client->int verify)
                                          (version-sym->int min-ver who))))
              (when (< rc 0) (raise-structured-tls-error who rc)))
            (when ca-src
              (let ((items (if (list? ca-src) ca-src (list ca-src))))
                (for-each
                  (lambda (c)
                    (let ((rc (%tls-snap-add-ca snap (load-pem-bytes c who))))
                      (when (< rc 0) (raise-structured-tls-error who rc))))
                  items)))
            (for-each
              (lambda (entry)
                (let* ((host (car entry))
                       (src (cdr entry))
                       (c-src (if (pair? src) (car src) src))
                       (k-src (if (pair? src) (if (pair? (cdr src)) (cadr src) (cdr src)) src))
                       (rc (%tls-snap-add-sni snap
                                              (string->utf8 host)
                                              (load-pem-bytes c-src who)
                                              (load-pem-bytes k-src who))))
                  (when (< rc 0) (raise-structured-tls-error who rc))))
              sni-list)
            (for-each
              (lambda (proto)
                (let ((rc (%tls-snap-add-alpn snap (string->utf8 proto))))
                  (when (< rc 0) (raise-structured-tls-error who rc))))
              alpn)
            snap))))

    (define (make-tls-server-config . args)
      (require-tls "make-tls-server-config")
      (let* ((opts (parse-server-opts args))
             (snap (build-server-snapshot opts "make-tls-server-config"))
             (cfg-id (%tls-srv-config-commit snap)))
        (when (<= cfg-id 0)
          (%tls-snap-abort snap)
          (raise-structured-tls-error "make-tls-server-config" cfg-id))
        (%make-tls-server-config cfg-id #f opts)))

    (define (tls-server-config-reload! cfg)
      (unless (tls-server-config? cfg)
        (error "tls-server-config-reload!: expected a tls-server-config" cfg))
      (when (tls-srv-closed? cfg)
        (error "tls-server-config-reload!: config has been freed"))
      (let* ((snap (build-server-snapshot (tls-srv-opts cfg) "tls-server-config-reload!"))
             (rc (%tls-srv-config-swap (tls-srv-id cfg) snap)))
        (when (< rc 0)
          (%tls-snap-abort snap)
          (raise-structured-tls-error "tls-server-config-reload!" rc))
        (values)))

    (define (tls-server-config-free! cfg)
      (unless (tls-server-config? cfg)
        (error "tls-server-config-free!: expected a tls-server-config" cfg))
      (unless (tls-srv-closed? cfg)
        (tls-srv-closed-set! cfg #t)
        (%tls-srv-config-free (tls-srv-id cfg)))
      (values))

    ;; ---- Async Memory-BIO TLS Session Engine ----

    (define TLS-BUSY -5)
    (define TLS-EOF -6)

    (define-record-type <tls-session>
      (%make-tls-session id freed?)
      tls-session?
      (id tls-sess-id)
      (freed? tls-sess-freed? tls-sess-freed-set!))

    (define (encode-alpn-nul protos)
      (if (or (not protos) (null? protos))
          #f
          (let ((out (open-output-bytevector)))
            (for-each
              (lambda (p)
                (write-bytevector (string->utf8 p) out)
                (write-u8 0 out))
              protos)
            (get-output-bytevector out))))

    (define make-tls-session
      (case-lambda
        ((cfg) (make-tls-session cfg #f))
        ((cfg k host)
         (if (and (keyword? k) (string=? (keyword->string k) "hostname"))
             (make-tls-session cfg host)
             (error "make-tls-session: unknown keyword argument" k)))
        ((cfg host)
         (require-tls "make-tls-session")
         (cond
           ((tls-server-config? cfg)
            (when (tls-srv-closed? cfg)
              (error "make-tls-session: tls-server-config has been freed"))
            (let ((sid (%tls-async-new-server (tls-srv-id cfg))))
              (when (<= sid 0) (raise-structured-tls-error "make-tls-session" sid))
              (%make-tls-session sid #f)))
           ((tls-config? cfg)
            (require-open-config cfg "make-tls-session")
            (let* ((host-bv (if (string? host) (string->utf8 host) #f))
                   (alpn-bv (encode-alpn-nul (tls-config-alpn cfg)))
                   (sid (%tls-async-new-client (tls-config-id cfg)
                                               host-bv
                                               (tls-config-min-ver cfg)
                                               alpn-bv
                                               (tls-config-client-cert cfg)
                                               (tls-config-client-key cfg))))
              (when (<= sid 0) (raise-structured-tls-error "make-tls-session" sid))
              (%make-tls-session sid #f)))
           (else (error "make-tls-session: expected tls-config or tls-server-config" cfg))))))

    (define (require-live-session sess who)
      (unless (tls-session? sess)
        (error (string-append who ": expected a tls-session") sess))
      (when (tls-sess-freed? sess)
        (error (string-append who ": tls-session has been freed"))))

    (define (tls-check-slice bv start end who)
      (unless (bytevector? bv)
        (error (string-append who ": expected a bytevector") bv))
      (let ((n (bytevector-length bv)))
        (when (or (< start 0) (< end start) (> end n))
          (error (string-append who ": slice out of bounds") start end n))))

    (define tls-session-feed!
      (case-lambda
        ((sess bv) (tls-session-feed! sess bv 0 (bytevector-length bv)))
        ((sess bv start) (tls-session-feed! sess bv start (bytevector-length bv)))
        ((sess bv start end)
         (require-live-session sess "tls-session-feed!")
         (tls-check-slice bv start end "tls-session-feed!")
         (let ((rc (%tls-async-feed (tls-sess-id sess) bv start (- end start))))
           (when (< rc 0) (raise-structured-tls-error "tls-session-feed!" rc))
           rc))))

    (define (tls-session-handshake! sess)
      (require-live-session sess "tls-session-handshake!")
      (let ((rc (%tls-async-handshake (tls-sess-id sess))))
        (cond
          ((= rc 0) 'ok)
          ((= rc TLS-WANT-READ) 'want-read)
          ((= rc TLS-WANT-WRITE) 'want-write)
          (else (raise-structured-tls-error "tls-session-handshake!" rc)))))

    (define tls-session-read!
      (case-lambda
        ((sess bv) (tls-session-read! sess bv 0 (bytevector-length bv)))
        ((sess bv start) (tls-session-read! sess bv start (bytevector-length bv)))
        ((sess bv start end)
         (require-live-session sess "tls-session-read!")
         (tls-check-slice bv start end "tls-session-read!")
         (let ((rc (%tls-async-read (tls-sess-id sess) bv start (- end start))))
           (cond
             ((>= rc 0) rc)
             ((= rc TLS-WANT-READ) 'want-read)
             ((= rc TLS-WANT-WRITE) 'want-write)
             ((= rc TLS-EOF) 'eof)
             (else (raise-structured-tls-error "tls-session-read!" rc)))))))

    (define tls-session-write!
      (case-lambda
        ((sess bv) (tls-session-write! sess bv 0 (bytevector-length bv)))
        ((sess bv start) (tls-session-write! sess bv start (bytevector-length bv)))
        ((sess bv start end)
         (require-live-session sess "tls-session-write!")
         (tls-check-slice bv start end "tls-session-write!")
         (let ((rc (%tls-async-write (tls-sess-id sess) bv start (- end start))))
           (cond
             ((>= rc 0) rc)
             ((= rc TLS-BUSY) 'busy)
             ((= rc TLS-WANT-WRITE) 'busy)
             ((= rc TLS-WANT-READ) 'want-read)
             (else (raise-structured-tls-error "tls-session-write!" rc)))))))

    (define tls-session-drain!
      (case-lambda
        ((sess bv) (tls-session-drain! sess bv 0 (bytevector-length bv)))
        ((sess bv start) (tls-session-drain! sess bv start (bytevector-length bv)))
        ((sess bv start end)
         (require-live-session sess "tls-session-drain!")
         (tls-check-slice bv start end "tls-session-drain!")
         (let ((rc (%tls-async-drain (tls-sess-id sess) bv start (- end start))))
           (when (< rc 0) (raise-structured-tls-error "tls-session-drain!" rc))
           rc))))

    (define (tls-session-output-pending sess)
      (unless (tls-session? sess)
        (error "tls-session-output-pending: expected a tls-session" sess))
      (if (tls-sess-freed? sess)
          0
          (%tls-async-out-pending (tls-sess-id sess))))

    (define (tls-session-close! sess)
      (unless (tls-session? sess)
        (error "tls-session-close!: expected a tls-session" sess))
      (unless (tls-sess-freed? sess)
        (%tls-async-close (tls-sess-id sess)))
      (values))

    (define (tls-session-free! sess)
      (unless (tls-session? sess)
        (error "tls-session-free!: expected a tls-session" sess))
      (unless (tls-sess-freed? sess)
        (tls-sess-freed-set! sess #t)
        (%tls-async-free (tls-sess-id sess)))
      (values))

    (define (tls-session-state sess)
      (unless (tls-session? sess)
        (error "tls-session-state: expected a tls-session" sess))
      (if (tls-sess-freed? sess)
          'closed
          (let ((st (%tls-async-state (tls-sess-id sess))))
            (cond
              ((= st 0) 'handshake)
              ((= st 1) 'open)
              ((= st 2) 'closing)
              (else 'closed)))))

    (define (tls-session-peer-verified? sess)
      (require-live-session sess "tls-session-peer-verified?")
      (= (%tls-async-peer-verified (tls-sess-id sess)) 1))

    (define (async-info-str sess kind who)
      (require-live-session sess who)
      (let* ((buf (make-bytevector 256))
             (n (%tls-async-info (tls-sess-id sess) kind buf)))
        (if (< n 0) #f (utf8->string (bytevector-copy buf 0 n)))))

    (define (tls-session-protocol-version sess)
      (async-info-str sess 0 "tls-session-protocol-version"))

    (define (tls-session-cipher-suite sess)
      (async-info-str sess 1 "tls-session-cipher-suite"))

    (define (tls-session-sni sess)
      (async-info-str sess 2 "tls-session-sni"))

    (define (tls-session-alpn sess)
      (async-info-str sess 3 "tls-session-alpn"))

    (define (tls-session-peer-certificate sess)
      (require-live-session sess "tls-session-peer-certificate")
      (let* ((buf (make-bytevector 16384))
             (n (%tls-async-peer-cert-pem (tls-sess-id sess) buf)))
        (if (< n 0) #f (bytevector-copy buf 0 n))))

    (define tls-session-channel-binding
      (case-lambda
        ((sess kind)
         (require-live-session sess "tls-session-channel-binding")
         (cond
           ((eq? kind 'tls-server-end-point)
            (let* ((buf (make-bytevector 64))
                   (n (%tls-async-cb-server-ep (tls-sess-id sess) buf)))
              (when (< n 0)
                (raise-structured-tls-error "tls-session-channel-binding" n))
              (bytevector-copy buf 0 n)))
           ((eq? kind 'tls-exporter)
            (tls-session-channel-binding sess 'tls-exporter "EXPORTER-Channel-Binding" #f 32))
           (else
            (error "tls-session-channel-binding: invalid kind or missing arguments" kind))))
        ((sess kind label context length)
         (require-live-session sess "tls-session-channel-binding")
         (unless (eq? kind 'tls-exporter)
           (error "tls-session-channel-binding: expected 'tls-exporter" kind))
         (unless (and (integer? length) (> length 0))
           (error "tls-session-channel-binding: positive length required" length))
         (let* ((lbv (if (string? label) (string->utf8 label) label))
                (cbv (cond
                       ((not context) #f)
                       ((string? context) (string->utf8 context))
                       ((bytevector? context) context)
                       (else (error "tls-session-channel-binding: invalid context" context))))
                (out (make-bytevector length))
                (n (%tls-async-cb-exporter (tls-sess-id sess) lbv cbv out)))
           (when (< n 0)
             (raise-structured-tls-error "tls-session-channel-binding" n))
           out))))))
