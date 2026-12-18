(import (scheme base)
        (scheme write)
        (npl net)
        (npl tls)
        (npl test))

(define ca-cert-pem "-----BEGIN CERTIFICATE-----
MIIBgjCCASmgAwIBAgIUSNtgmgEyQVipmuYrpDL2NJbLuFUwCgYIKoZIzj0EAwIw
FjEUMBIGA1UEAwwLTlBMIFRlc3QgQ0EwIBcNMjYxMjE3MjEyMzUxWhgPMjA1NjEy
MDkyMTIzNTFaMBYxFDASBgNVBAMMC05QTCBUZXN0IENBMFkwEwYHKoZIzj0CAQYI
KoZIzj0DAQcDQgAE/VhsW+EfnSWv5ToRsKYiQcGwo/CY3sxx0nfzep+Zvv/1QQ4W
bPCsk3AKr8BIzDrcCH6qHDCaZGIJI5MhJCihVaNTMFEwHQYDVR0OBBYEFPEm8yQf
WhkXqKVvx0z3/CUOkpytMB8GA1UdIwQYMBaAFPEm8yQfWhkXqKVvx0z3/CUOkpyt
MA8GA1UdEwEB/wQFMAMBAf8wCgYIKoZIzj0EAwIDRwAwRAIgZeB3ErC7N1FNl7mf
lw2EHAtqoD6s/dY+r7e+5CY+w88CIC1Z36ohJH+HpT1d0nv9sQVawHO/25iTCeOV
1ch4AGSo
-----END CERTIFICATE-----
")
(define srv1-cert-pem "-----BEGIN CERTIFICATE-----
MIIBuzCCAWGgAwIBAgIUTUffWNmK1A2OU8Lyn/i6v0S6ftYwCgYIKoZIzj0EAwIw
FjEUMBIGA1UEAwwLTlBMIFRlc3QgQ0EwIBcNMjYxMjE3MjEyMzUxWhgPMjA1NjEy
MDkyMTIzNTFaMBQxEjAQBgNVBAMMCWxvY2FsaG9zdDBZMBMGByqGSM49AgEGCCqG
SM49AwEHA0IABK9QlS5MNGmNiWVI7ZivxKY5DYwR6bYKF7fqBRy8JOk1FPGPvFS5
2qqa/ZRT84pPrIDtbRo5KirAbRWbszM5Tl2jgYwwgYkwCQYDVR0TBAIwADALBgNV
HQ8EBAMCBaAwEwYDVR0lBAwwCgYIKwYBBQUHAwEwGgYDVR0RBBMwEYIJbG9jYWxo
b3N0hwR/AAABMB0GA1UdDgQWBBQv8JBrH5qH98ki1rG0ZDOvJ4hVkzAfBgNVHSME
GDAWgBTxJvMkH1oZF6ilb8dM9/wlDpKcrTAKBggqhkjOPQQDAgNIADBFAiAb5qck
109tkIVQheH7jOiIJZvCjsJ477simYvkQdbzuAIhAPiitk7O3MncnPGbDJ3/igZx
cqG3XxC8EKpj0gH2PWTM
-----END CERTIFICATE-----
")
(define srv1-key-pem "-----BEGIN EC PRIVATE KEY-----
MHcCAQEEIA/JLCLFc1NyNCnIoTUaHDuJX002ox32qA+sRsHu71Z6oAoGCCqGSM49
AwEHoUQDQgAEr1CVLkw0aY2JZUjtmK/EpjkNjBHptgoXt+oFHLwk6TUU8Y+8VLna
qpr9lFPzik+sgO1tGjkqKsBtFZuzMzlOXQ==
-----END EC PRIVATE KEY-----
")
(define srv2-cert-pem "-----BEGIN CERTIFICATE-----
MIIBxDCCAWmgAwIBAgIUTUffWNmK1A2OU8Lyn/i6v0S6ftcwCgYIKoZIzj0EAwIw
FjEUMBIGA1UEAwwLTlBMIFRlc3QgQ0EwIBcNMjYxMjE3MjEyMzUxWhgPMjA1NjEy
MDkyMTIzNTFaMBsxGTAXBgNVBAMMEGFwaS5leGFtcGxlLnRlc3QwWTATBgcqhkjO
PQIBBggqhkjOPQMBBwNCAASga7klnsnzeOirv81M22A9mT759Gbym6AJV1uTJSVZ
CMcyhKZE9ZYCflOdOaDjK9K3B9BGSEdGMJB/dD5H7Gcko4GNMIGKMAkGA1UdEwQC
MAAwCwYDVR0PBAQDAgWgMBMGA1UdJQQMMAoGCCsGAQUFBwMBMBsGA1UdEQQUMBKC
EGFwaS5leGFtcGxlLnRlc3QwHQYDVR0OBBYEFGaFEee1eqfpD3fbJ4F+kh5gg+9Q
MB8GA1UdIwQYMBaAFPEm8yQfWhkXqKVvx0z3/CUOkpytMAoGCCqGSM49BAMCA0kA
MEYCIQC+FiDsnMsBB7BE7IEjjRZrlLQGoqfWsPmq9nMx3U/HuAIhAMAYEeznr4F4
bAmEeqotDEImR5L/1JftgHrAGem1Mm4F
-----END CERTIFICATE-----
")
(define srv2-key-pem "-----BEGIN EC PRIVATE KEY-----
MHcCAQEEIP83jTqK0I7BVhjaeAQVJdvwb0VzfxgSyov4pidCgSfeoAoGCCqGSM49
AwEHoUQDQgAEoGu5JZ7J83joq7/NTNtgPZk++fRm8pugCVdbkyUlWQjHMoSmRPWW
An5TnTmg4yvStwfQRkhHRjCQf3Q+R+xnJA==
-----END EC PRIVATE KEY-----
")
(define cli-cert-pem "-----BEGIN CERTIFICATE-----
MIIBtzCCAV2gAwIBAgIUTUffWNmK1A2OU8Lyn/i6v0S6ftgwCgYIKoZIzj0EAwIw
FjEUMBIGA1UEAwwLTlBMIFRlc3QgQ0EwIBcNMjYxMjE3MjEyMzUyWhgPMjA1NjEy
MDkyMTIzNTJaMBUxEzARBgNVBAMMCm5wbC1jbGllbnQwWTATBgcqhkjOPQIBBggq
hkjOPQMBBwNCAARRutdzOYObt1xYK2L7vg0WdTEEefjrQkp+FdamaHDD+nBySWm6
tL+ogh3yE7Eqhm8c1cfAeEjQuwX6K04xxwjao4GHMIGEMAkGA1UdEwQCMAAwCwYD
VR0PBAQDAgWgMBMGA1UdJQQMMAoGCCsGAQUFBwMCMBUGA1UdEQQOMAyCCm5wbC1j
bGllbnQwHQYDVR0OBBYEFGP4mwkiyktcKTZqvSvw2LQI8oAHMB8GA1UdIwQYMBaA
FPEm8yQfWhkXqKVvx0z3/CUOkpytMAoGCCqGSM49BAMCA0gAMEUCIQCQxBULM5oH
PKbD5LxbVEJsQ3ZITtu/a0EC270x2959cQIgcljV6Zs9h87DLRouCHXGpdSBI3uA
lHBvG9q5RufTHlo=
-----END CERTIFICATE-----
")
(define cli-key-pem "-----BEGIN EC PRIVATE KEY-----
MHcCAQEEIF8dftSpWtXFQGLLkS2nZ+8+K91KRBkctcdGRefRVKhyoAoGCCqGSM49
AwEHoUQDQgAEUbrXczmDm7dcWCti+74NFnUxBHn460JKfhXWpmhww/pwcklpurS/
qIId8hOxKoZvHNXHwHhI0LsF+itOMccI2g==
-----END EC PRIVATE KEY-----
")

;; In-memory pump between two async TLS sessions (client & server)
(test-begin "npl-tls-engine")

(define (pump-once from to chunk-size)
  (let ((buf (make-bytevector chunk-size)))
    (let loop ((moved 0))
      (if (= (tls-session-output-pending from) 0)
          moved
          (let ((n (tls-session-drain! from buf)))
            (if (= n 0)
                moved
                (begin
                  (tls-session-feed! to buf 0 n)
                  (loop (+ moved n)))))))))

(define (drive-handshake! cli srv chunk-size)
  (let loop ((iters 0))
    (when (> iters 500)
      (error "handshake did not converge"))
    (let ((cs (tls-session-handshake! cli)))
      (pump-once cli srv chunk-size)
      (let ((ss (tls-session-handshake! srv)))
        (pump-once srv cli chunk-size)
        (if (and (eq? cs 'ok) (eq? ss 'ok))
            #t
            (loop (+ iters 1)))))))

;; Helper: loopback TCP + poll-set async TLS echo
(define (make-client-cfg . opts)
  (let ((cfg (make-tls-config)))
    (tls-config-add-ca-pem! cfg ca-cert-pem)
    (tls-config-verify-set! cfg 'required)
    cfg))

(if (not (tls-available?))
    ;; Stub build (-DNPL_ENABLE_TLS=OFF): verify clean failure on async TLS APIs.
    (test-group "tls-engine-disabled-raises"
      (test-error (make-tls-server-config #:certificate-chain srv1-cert-pem #:private-key srv1-key-pem))
      (test-error (make-tls-config)))
    (begin
(test-group "tls-async-basic-and-channel-binding"
  (let* ((scfg (make-tls-server-config
                 #:certificate-chain srv1-cert-pem
                 #:private-key srv1-key-pem
                 #:alpn '("h2" "http/1.1")))
         (ccfg (make-client-cfg)))
    (test-assert (tls-server-config? scfg))
    (tls-config-set-alpn! ccfg '("h2" "http/1.1"))
    (let ((cli (make-tls-session ccfg #:hostname "localhost"))
          (srv (make-tls-session scfg)))
      (test-assert (tls-session? cli))
      (test-assert (tls-session? srv))
      (test-equal 'handshake (tls-session-state cli))
      (test-equal 'handshake (tls-session-state srv))
      ;; Fragmented 17-byte chunk handshake
      (drive-handshake! cli srv 17)
      (test-equal 'open (tls-session-state cli))
      (test-equal 'open (tls-session-state srv))
      (test-assert (tls-session-peer-verified? cli))
      (test-equal "localhost" (tls-session-sni srv))
      (test-equal "h2" (tls-session-alpn cli))
      (test-equal "h2" (tls-session-alpn srv))
      (test-assert (or (equal? (tls-session-protocol-version cli) "TLSv1.3")
                       (equal? (tls-session-protocol-version cli) "TLSv1.2")))
      (test-assert (string? (tls-session-cipher-suite cli)))
      (test-assert (> (string-length (tls-session-cipher-suite cli)) 0))
      (test-assert (bytevector? (tls-session-peer-certificate cli)))
      ;; Channel bindings: tls-server-end-point (TLS 1.2/1.3) & tls-exporter (TLS 1.2; unsupported on TLS 1.3)
      (let ((cb-c (tls-session-channel-binding cli 'tls-server-end-point))
            (cb-s (tls-session-channel-binding srv 'tls-server-end-point)))
        (test-assert (bytevector? cb-c))
        (test-equal 32 (bytevector-length cb-c))
        (test-equal cb-c cb-s))
      (if (equal? (tls-session-protocol-version cli) "TLSv1.3")
          (let ((caught #f))
            (guard (e ((tls-error? e) (set! caught #t)))
              (tls-session-channel-binding cli 'tls-exporter))
            (test-equal #t caught))
          (let ((ex-c (tls-session-channel-binding cli 'tls-exporter))
                (ex-s (tls-session-channel-binding srv 'tls-exporter)))
            (test-assert (bytevector? ex-c))
            (test-equal 32 (bytevector-length ex-c))
            (test-equal ex-c ex-s)))
      ;; Full-duplex application data
      (let ((msg (string->utf8 "hello async tls world!"))
            (rbuf (make-bytevector 64)))
        (test-equal (bytevector-length msg) (tls-session-write! cli msg))
        (pump-once cli srv 13)
        (let ((n (tls-session-read! srv rbuf)))
          (test-equal (bytevector-length msg) n)
          (test-equal msg (bytevector-copy rbuf 0 n)))
        ;; Server -> Client
        (let ((reply (string->utf8 "ack from server")))
          (test-equal (bytevector-length reply) (tls-session-write! srv reply))
          (pump-once srv cli 7)
          (let ((n2 (tls-session-read! cli rbuf)))
            (test-equal (bytevector-length reply) n2)
            (test-equal reply (bytevector-copy rbuf 0 n2)))))
      ;; Clean close_notify
      (tls-session-close! cli)
      (test-equal 'closing (tls-session-state cli))
      (pump-once cli srv 64)
      (let ((rbuf (make-bytevector 16)))
        (test-equal 'eof (tls-session-read! srv rbuf)))
      ;; Idempotent close & free
      (tls-session-close! cli)
      (tls-session-free! cli)
      (tls-session-free! cli)
      (tls-session-free! srv)
      (tls-config-free! scfg)
      (tls-config-free! scfg)
      (tls-config-free! ccfg))))

(test-group "tls-async-sni-and-reload"
  (let* ((scfg (make-tls-server-config
                 #:certificate-chain srv1-cert-pem
                 #:private-key srv1-key-pem
                 #:sni-certificates (list (list "api.example.test" srv2-cert-pem srv2-key-pem))))
         (ccfg (make-client-cfg)))
    ;; Case-insensitive SNI match: API.EXAMPLE.TEST -> srv2 cert
    (let ((cli (make-tls-session ccfg #:hostname "API.EXAMPLE.TEST"))
          (srv (make-tls-session scfg)))
      (drive-handshake! cli srv 1024)
      (test-equal 'open (tls-session-state cli))
      (test-assert (tls-session-peer-verified? cli))
      (test-equal "API.EXAMPLE.TEST" (tls-session-sni srv))
      (tls-session-free! cli)
      (tls-session-free! srv))
    ;; Atomic reload with invalid PEM must fail and preserve existing config
    (let ((caught #f))
      (guard (e (else (set! caught #t)))
        (let ((bad-cfg (make-tls-server-config
                         #:certificate-chain "NOT A CERT"
                         #:private-key srv1-key-pem)))
          (tls-server-config-free! bad-cfg)))
      (test-equal #t caught))
    ;; Mismatched cert/key must fail fast at config creation
    (let ((caught-mismatch #f))
      (guard (e (else (set! caught-mismatch #t)))
        (let ((bad-cfg (make-tls-server-config
                         #:certificate-chain srv1-cert-pem
                         #:private-key srv2-key-pem)))
          (tls-server-config-free! bad-cfg)))
      (test-equal #t caught-mismatch))
    ;; Verified async client session without hostname must be rejected
    (test-error (make-tls-session ccfg))
    ;; Valid reload succeeds
    (tls-server-config-reload! scfg)
    (let ((cli (make-tls-session ccfg #:hostname "localhost"))
          (srv (make-tls-session scfg)))
      (drive-handshake! cli srv 1024)
      (test-equal 'open (tls-session-state cli))
      (tls-session-free! cli)
      (tls-session-free! srv))
    (tls-server-config-free! scfg)
    (tls-config-free! ccfg)))

(test-group "tls-async-mtls"
  (let* ((scfg (make-tls-server-config
                 #:certificate-chain srv1-cert-pem
                 #:private-key srv1-key-pem
                 #:ca-certificates ca-cert-pem
                 #:verify-client 'required))
         (ccfg-ok (make-client-cfg))
         (ccfg-no (make-client-cfg)))
    (tls-config-set-client-cert! ccfg-ok cli-cert-pem cli-key-pem)
    ;; With client cert -> succeeds and server sees peer cert
    (let ((cli (make-tls-session ccfg-ok #:hostname "localhost"))
          (srv (make-tls-session scfg)))
      (drive-handshake! cli srv 1024)
      (test-equal 'open (tls-session-state srv))
      (test-assert (tls-session-peer-verified? srv))
      (test-assert (bytevector? (tls-session-peer-certificate srv)))
      (tls-session-free! cli)
      (tls-session-free! srv))
    ;; Without client cert -> handshake fails with tls-error
    (let ((cli (make-tls-session ccfg-no #:hostname "localhost"))
          (srv (make-tls-session scfg))
          (failed #f))
      (guard (e ((tls-error? e)
                 (test-assert (integer? (tls-error-code e)))
                 (test-assert (string? (tls-error-message e)))
                 (test-assert (tls-error-fatal? e))
                 (set! failed #t)))
        (drive-handshake! cli srv 1024))
      (test-equal #t failed)
      (tls-session-free! cli)
      (tls-session-free! srv))
    (tls-server-config-free! scfg)
    (tls-config-free! ccfg-ok)
    (tls-config-free! ccfg-no)))

(test-group "tls-async-backpressure-and-poll-set-loopback"
  (let* ((scfg (make-tls-server-config
                 #:certificate-chain srv1-cert-pem
                 #:private-key srv1-key-pem))
         (ccfg (make-client-cfg))
         (listener (tcp-listen "127.0.0.1" 0))
         (port (tcp-local-port listener))
         (c-sock (tcp-connect "127.0.0.1" port))
         (s-sock (tcp-accept listener))
         (cli (make-tls-session ccfg #:hostname "localhost"))
         (srv (make-tls-session scfg))
         (ps (make-poll-set))
         (payload (make-bytevector 16384 65))
         (received (make-bytevector 16384 0))
         (recv-pos 0)
         (sent-pos 0)
         (c-out (vector (make-bytevector 4096) 0 0))
         (s-out (vector (make-bytevector 4096) 0 0))
         (tmp (make-bytevector 4096)))
    (define (flush-out! sess sock st)
      (let ((buf (vector-ref st 0)))
        (let fl ()
          (let ((off (vector-ref st 1))
                (len (vector-ref st 2)))
            (cond
              ((< off len)
               (let ((wn (socket-write-available sock buf off len)))
                 (when (and (integer? wn) (> wn 0))
                   (let ((next (+ off wn)))
                     (if (= next len)
                         (begin (vector-set! st 1 0)
                                (vector-set! st 2 0)
                                (fl))
                         (vector-set! st 1 next))))))
              ((> (tls-session-output-pending sess) 0)
               (let ((n (tls-session-drain! sess buf 0 (bytevector-length buf))))
                 (when (> n 0)
                   (vector-set! st 1 0)
                   (vector-set! st 2 n)
                   (fl)))))))))
    (define (out-pending? sess st)
      (or (< (vector-ref st 1) (vector-ref st 2))
          (> (tls-session-output-pending sess) 0)))
    ;; Drive handshake + 16 KiB transfer over real loopback sockets + poll-set
    (let loop ((iters 0))
      (when (> iters 2000)
        (error "poll-set loopback TLS timed out"))
      ;; Advance handshakes
      (when (eq? (tls-session-state cli) 'handshake)
        (tls-session-handshake! cli))
      (when (eq? (tls-session-state srv) 'handshake)
        (tls-session-handshake! srv))
      ;; Write application data once open
      (when (and (eq? (tls-session-state cli) 'open)
                 (< sent-pos (bytevector-length payload)))
        (let ((w (tls-session-write! cli payload sent-pos (bytevector-length payload))))
          (when (integer? w)
            (set! sent-pos (+ sent-pos w)))))
      ;; Drain encrypted output to sockets, retaining unsent bytes on 'would-block or short writes
      (flush-out! cli c-sock c-out)
      (flush-out! srv s-sock s-out)
      ;; Read encrypted input from sockets
      (let ((rn (socket-read-available c-sock tmp 0 4096)))
        (when (and (integer? rn) (> rn 0))
          (tls-session-feed! cli tmp 0 rn)))
      (let ((rn (socket-read-available s-sock tmp 0 4096)))
        (when (and (integer? rn) (> rn 0))
          (tls-session-feed! srv tmp 0 rn)))
      ;; Read decrypted data on server
      (when (and (eq? (tls-session-state srv) 'open)
                 (< recv-pos (bytevector-length received)))
        (let ((dn (tls-session-read! srv received recv-pos (bytevector-length received))))
          (when (integer? dn)
            (set! recv-pos (+ recv-pos dn)))))
      (unless (= recv-pos (bytevector-length payload))
        (poll-set-add! ps c-sock (if (out-pending? cli c-out) '(read write) '(read)))
        (poll-set-add! ps s-sock (if (out-pending? srv s-out) '(read write) '(read)))
        (poll-set-wait! ps 0.05)
        (loop (+ iters 1))))
    (test-equal payload received)
    ;; Test output backpressure ('busy) when not draining
    (let ((big (make-bytevector 16384 66))
          (saw-busy #f))
      (let bloop ((k 0))
        (when (and (< k 32) (not saw-busy))
          (let ((r (tls-session-write! cli big)))
            (if (eq? r 'busy)
                (set! saw-busy #t)
                (bloop (+ k 1))))))
      (test-equal #t saw-busy))
    ;; Clean up
    (poll-set-close! ps)
    (tls-session-free! cli)
    (tls-session-free! srv)
    (tcp-close c-sock)
    (tcp-close s-sock)
    (tcp-close listener)
    (tls-server-config-free! scfg)
    (tls-config-free! ccfg)))

(test-group "tls-async-garbage-input"
  (let* ((scfg (make-tls-server-config
                 #:certificate-chain srv1-cert-pem
                 #:private-key srv1-key-pem))
         (srv (make-tls-session scfg))
         (caught #f))
    (tls-session-feed! srv (string->utf8 "GET / HTTP/1.1\r\nHost: localhost\r\n\r\n"))
    (guard (e ((tls-error? e) (set! caught #t)))
      (tls-session-handshake! srv))
    (test-equal #t caught)
    (tls-session-free! srv)
    (tls-server-config-free! scfg)))


(test-group "unknown-keyword-rejected"
  (test-error (make-tls-server-config #:certificate-chain "x" #:private-key "y" #:unknown-opt 1)))

;; Direct symbol coverage for (npl tls)
(test-equal #t
  (let ((c (make-tls-config)))
    (tls-config-verify-set! c #f)
    (tls-config-set-alpn! c '("http/1.1"))
    (tls-config-set-min-version! c 'tls1.2)
    (tls-config-free! c)
    #t))
(test-equal #t
  (guard (e (else (or (tls-error? e) (error-object? e))))
    (let ((c (make-tls-config)))
      (dynamic-wind
        (lambda () (values))
        (lambda () (tls-config-add-ca-pem! c "not-a-pem"))
        (lambda () (tls-config-free! c))))
    #f))
(test-equal #t
  (guard (e (else (or (tls-error? e) (error-object? e))))
    (let ((c (make-tls-config)))
      (dynamic-wind
        (lambda () (values))
        (lambda () (tls-config-add-ca-file! c "/nonexistent/ca.pem"))
        (lambda () (tls-config-free! c))))
    #f))
(test-equal #t
  (guard (e (else (or (tls-error? e) (error-object? e))))
    (let ((c (make-tls-config)))
      (dynamic-wind
        (lambda () (values))
        (lambda () (tls-config-set-client-cert! c "/nonexistent/c.pem" "/nonexistent/k.pem"))
        (lambda () (tls-config-free! c))))
    #f))
(test-equal #t
  (let* ((c (make-tls-config))
         (s (make-tls-session c "localhost")))
    (tls-session-handshake! s)
    (let ((pend (tls-session-output-pending s))
          (out (tls-session-drain! s (make-bytevector 16384 0))))
      (tls-session-feed! s #u8())
      (tls-session-close! s)
      (tls-session-free! s)
      (tls-config-free! c)
      (and (> pend 0) (integer? out) (> out 0)))))
(test-equal #t
  (guard (e (else (or (tls-error? e) (error-object? e))))
    (let* ((c (make-tls-config))
           (s (make-tls-session c "localhost")))
      (dynamic-wind
        (lambda () (values))
        (lambda () (tls-session-channel-binding s 'tls-unique))
        (lambda ()
          (tls-session-free! s)
          (tls-config-free! c))))
    #f))))
(test-end "npl-tls-engine")
(finish-tests "npl-tls-engine")
