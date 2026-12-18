;; (npl crypto) — Cryptographic primitives backed by Mbed TLS 3.6 +
;; RFC 8032 Ed25519 + RFC 9106 Argon2id.
;;
;; Base64/Base64URL and constant-time comparison delegate to (npl binary)
;; so both libraries share identical strict RFC 4648 semantics.
;;
;; Signature formats:
;; - 'rsa-pkcs1-sha256: PKCS#1 v1.5 RSASSA signature over SHA-256
;; - 'rsa-pss-sha256:   RSASSA-PSS (SHA-256, MGF1-SHA256)
;; - 'ecdsa-p256-sha256: ASN.1 DER encoded ECDSA signature over SHA-256
;; - 'ed25519:          64-byte raw RFC 8032 signature (RFC 8410 PEM keys)
(define-library (npl crypto)
  (export crypto-available? crypto-argon2id-available?
          crypto-error? crypto-error-kind crypto-error-message
          crypto-digest crypto-hmac crypto-hkdf crypto-pbkdf2-hmac
          crypto-argon2id
          crypto-random-bytes crypto-constant-time=?
          crypto-base64-encode crypto-base64-decode
          crypto-base64url-encode crypto-base64url-decode
          crypto-aead-encrypt crypto-aead-decrypt
          crypto-key-generate crypto-sign crypto-verify
          crypto-public-key-from-private
          crypto-certificate-info)
  (import (scheme base)
          (scheme case-lambda)
          (only (npl binary) bytevector-constant-time=? base64-encode base64-decode base64url-encode base64url-decode)
          (npl ffi)
          (npl native))
  (begin
    (native-package "npl_crypto"))
  (cond-expand
    (npl-native-linked
      (begin
        (define-c-primitive (%crypto-available (u any)) any "npl_crypto_available")
        (define-c-primitive (%crypto-argon2id-available (u any)) any "npl_crypto_argon2id_available")
        (define-c-primitive (%crypto-random-bytes (out any)) any "npl_crypto_random_bytes")
        (define-c-primitive (%crypto-digest (alg any) (in any) (out any)) any "npl_crypto_digest")
        (define-c-primitive (%crypto-hmac (alg any) (key any) (data any) (out any)) any "npl_crypto_hmac")
        (define-c-primitive (%crypto-hkdf (alg any) (salt any) (ikm any) (info any) (out any)) any "npl_crypto_hkdf")
        (define-c-primitive (%crypto-pbkdf2-hmac (alg any) (pwd any) (salt any) (iters any) (out any)) any "npl_crypto_pbkdf2_hmac")
        (define-c-primitive (%crypto-argon2id (pwd any) (salt any) (m any) (t any) (p any) (out any)) any "npl_crypto_argon2id")
        (define-c-primitive (%crypto-aead-encrypt (alg any) (key any) (nonce any) (pt any) (aad any) (out any)) any "npl_crypto_aead_encrypt")
        (define-c-primitive (%crypto-aead-decrypt (alg any) (key any) (nonce any) (ct any) (aad any) (out any)) any "npl_crypto_aead_decrypt")
        (define-c-primitive (%crypto-key-generate (kind any) (bits any) (priv any) (pub any)) any "npl_crypto_key_generate")
        (define-c-primitive (%crypto-pub-from-priv (priv any) (pub any)) any "npl_crypto_public_key_from_private")
        (define-c-primitive (%crypto-sign (alg any) (priv any) (data any) (sig any)) any "npl_crypto_sign")
        (define-c-primitive (%crypto-verify (alg any) (pub any) (data any) (sig any)) any "npl_crypto_verify")
        (define-c-primitive (%crypto-cert-info (pem any) (out any)) any "npl_crypto_cert_info")
        (define (ensure-crypto-loaded!) (= (%crypto-available 0) 1))))
    (else
      (begin
        (define %crypto-loaded? #f)
        (define %crypto-available #f)
        (define %crypto-argon2id-available #f)
        (define %crypto-random-bytes #f)
        (define %crypto-digest #f)
        (define %crypto-hmac #f)
        (define %crypto-hkdf #f)
        (define %crypto-pbkdf2-hmac #f)
        (define %crypto-argon2id #f)
        (define %crypto-aead-encrypt #f)
        (define %crypto-aead-decrypt #f)
        (define %crypto-key-generate #f)
        (define %crypto-pub-from-priv #f)
        (define %crypto-sign #f)
        (define %crypto-verify #f)
        (define %crypto-cert-info #f)
        (define (ensure-crypto-loaded!)
          (if %crypto-loaded?
              (= (%crypto-available 0) 1)
              (let ((path (native-library-path "npl_crypto")))
                (if (not path)
                    #f
                    (let ((res (ffi-load-library path)))
                      (if (string? res)
                          #f
                          (begin
                            (set! %crypto-available (ffi-procedure "npl_crypto_available" 1))
                            (set! %crypto-argon2id-available (ffi-procedure "npl_crypto_argon2id_available" 1))
                            (set! %crypto-random-bytes (ffi-procedure "npl_crypto_random_bytes" 1))
                            (set! %crypto-digest (ffi-procedure "npl_crypto_digest" 3))
                            (set! %crypto-hmac (ffi-procedure "npl_crypto_hmac" 4))
                            (set! %crypto-hkdf (ffi-procedure "npl_crypto_hkdf" 5))
                            (set! %crypto-pbkdf2-hmac (ffi-procedure "npl_crypto_pbkdf2_hmac" 5))
                            (set! %crypto-argon2id (ffi-procedure "npl_crypto_argon2id" 6))
                            (set! %crypto-aead-encrypt (ffi-procedure "npl_crypto_aead_encrypt" 6))
                            (set! %crypto-aead-decrypt (ffi-procedure "npl_crypto_aead_decrypt" 6))
                            (set! %crypto-key-generate (ffi-procedure "npl_crypto_key_generate" 4))
                            (set! %crypto-pub-from-priv (ffi-procedure "npl_crypto_public_key_from_private" 2))
                            (set! %crypto-sign (ffi-procedure "npl_crypto_sign" 4))
                            (set! %crypto-verify (ffi-procedure "npl_crypto_verify" 4))
                            (set! %crypto-cert-info (ffi-procedure "npl_crypto_cert_info" 2))
                            (set! %crypto-loaded? #t)
                            (= (%crypto-available 0) 1)))))))))))
  (begin
    (define-record-type <crypto-error>
      (make-crypto-error kind message)
      crypto-error?
      (kind crypto-error-kind)
      (message crypto-error-message))

    (define (raise-crypto kind msg)
      (raise (make-crypto-error kind msg)))

    (define (crypto-available?)
      (ensure-crypto-loaded!))

    (define (crypto-argon2id-available?)
      (and (ensure-crypto-loaded!) (= (%crypto-argon2id-available 0) 1)))

    (define (require-crypto who)
      (unless (crypto-available?)
        (raise-crypto 'unavailable (string-append who ": crypto backend unavailable"))))

    (define (to-bytes x who)
      (cond
        ((bytevector? x) x)
        ((string? x) (string->utf8 x))
        (else (error (string-append who ": expected bytevector or string") x))))

    (define (hash-alg->id alg who)
      (cond
        ((eq? alg 'sha1)   (values 1 20))
        ((eq? alg 'sha256) (values 2 32))
        ((eq? alg 'sha384) (values 3 48))
        ((eq? alg 'sha512) (values 4 64))
        (else (error (string-append who ": unsupported hash algorithm") alg))))

    (define (crypto-random-bytes n)
      (require-crypto "crypto-random-bytes")
      (unless (and (exact-integer? n) (>= n 0))
        (error "crypto-random-bytes: expected non-negative integer" n))
      (let ((out (make-bytevector n)))
        (when (> n 0)
          (let ((rc (%crypto-random-bytes out)))
            (unless (= rc 0)
              (raise-crypto 'rng "crypto-random-bytes: CSPRNG failure"))))
        out))

    ;; Delegate to (npl binary) for 100% consistent strict RFC 4648 behavior
    (define crypto-constant-time=? bytevector-constant-time=?)
    (define crypto-base64-encode base64-encode)
    (define crypto-base64-decode base64-decode)
    (define crypto-base64url-encode base64url-encode)
    (define crypto-base64url-decode base64url-decode)

    (define (crypto-digest alg data)
      (require-crypto "crypto-digest")
      (let-values (((id dlen) (hash-alg->id alg "crypto-digest")))
        (let* ((in (to-bytes data "crypto-digest"))
               (out (make-bytevector dlen))
               (rc (%crypto-digest id in out)))
          (when (< rc 0)
            (raise-crypto 'digest "crypto-digest: hash computation failed"))
          out)))

    (define (crypto-hmac alg key data)
      (require-crypto "crypto-hmac")
      (let-values (((id dlen) (hash-alg->id alg "crypto-hmac")))
        (let* ((kbv (to-bytes key "crypto-hmac"))
               (dbv (to-bytes data "crypto-hmac"))
               (out (make-bytevector dlen))
               (rc (%crypto-hmac id kbv dbv out)))
          (when (< rc 0)
            (raise-crypto 'hmac "crypto-hmac: HMAC computation failed"))
          out)))

    (define crypto-hkdf
      (case-lambda
        ((alg ikm length) (crypto-hkdf alg #f ikm #f length))
        ((alg salt ikm info length)
         (require-crypto "crypto-hkdf")
         (unless (and (exact-integer? length) (> length 0))
           (error "crypto-hkdf: positive output length required" length))
         (let-values (((id dlen) (hash-alg->id alg "crypto-hkdf")))
           (when (> length (* 255 dlen))
             (error "crypto-hkdf: requested length exceeds 255 * HashLen" length))
           (let* ((sbv (if salt (to-bytes salt "crypto-hkdf") #f))
                  (ibv (to-bytes ikm "crypto-hkdf"))
                  (infobv (if info (to-bytes info "crypto-hkdf") #f))
                  (out (make-bytevector length))
                  (rc (%crypto-hkdf id sbv ibv infobv out)))
             (when (< rc 0)
               (raise-crypto 'kdf "crypto-hkdf: key derivation failed"))
             out)))))

    (define (crypto-pbkdf2-hmac alg password salt iterations length)
      (require-crypto "crypto-pbkdf2-hmac")
      (unless (and (exact-integer? iterations) (> iterations 0))
        (error "crypto-pbkdf2-hmac: positive iterations required" iterations))
      (unless (and (exact-integer? length) (> length 0))
        (error "crypto-pbkdf2-hmac: positive output length required" length))
      (let-values (((id _dlen) (hash-alg->id alg "crypto-pbkdf2-hmac")))
        (let* ((pbv (to-bytes password "crypto-pbkdf2-hmac"))
               (sbv (to-bytes salt "crypto-pbkdf2-hmac"))
               (out (make-bytevector length))
               (rc (%crypto-pbkdf2-hmac id pbv sbv iterations out)))
          (when (< rc 0)
            (raise-crypto 'kdf "crypto-pbkdf2-hmac: derivation failed"))
          out)))

    (define (crypto-argon2id password salt m-cost t-cost parallelism length)
      (unless (crypto-argon2id-available?)
        (raise-crypto 'unavailable "crypto-argon2id: Argon2id unavailable"))
      (unless (and (exact-integer? m-cost) (<= 8 m-cost 4294967295))
        (error "crypto-argon2id: m-cost (KiB) must be in [8, 2^32-1]" m-cost))
      (unless (and (exact-integer? t-cost) (<= 1 t-cost 4294967295))
        (error "crypto-argon2id: t-cost must be in [1, 2^32-1]" t-cost))
      (unless (and (exact-integer? parallelism) (<= 1 parallelism 16777215))
        (error "crypto-argon2id: parallelism must be in [1, 16777215]" parallelism))
      (unless (>= m-cost (* 8 parallelism))
        (error "crypto-argon2id: m-cost must be >= 8 * parallelism" m-cost parallelism))
      (unless (and (exact-integer? length) (>= length 4))
        (error "crypto-argon2id: length must be >= 4" length))
      (let* ((pbv (to-bytes password "crypto-argon2id"))
             (sbv (to-bytes salt "crypto-argon2id"))
             (out (make-bytevector length))
             (rc (%crypto-argon2id pbv sbv m-cost t-cost parallelism out)))
        (when (< rc 0)
          (raise-crypto 'kdf "crypto-argon2id: derivation failed"))
        out))

    (define (aead-alg->id alg who)
      (cond
        ((eq? alg 'aes-256-gcm) 1)
        ((eq? alg 'chacha20-poly1305) 2)
        (else (error (string-append who ": unsupported AEAD algorithm") alg))))

    (define crypto-aead-encrypt
      (case-lambda
        ((alg key nonce plaintext) (crypto-aead-encrypt alg key nonce plaintext #f))
        ((alg key nonce plaintext aad)
         (require-crypto "crypto-aead-encrypt")
         (let* ((id (aead-alg->id alg "crypto-aead-encrypt"))
                (kbv (to-bytes key "crypto-aead-encrypt"))
                (nbv (to-bytes nonce "crypto-aead-encrypt"))
                (ptbv (to-bytes plaintext "crypto-aead-encrypt"))
                (aadbv (if aad (to-bytes aad "crypto-aead-encrypt") #f))
                (out (make-bytevector (+ (bytevector-length ptbv) 16)))
                (rc (%crypto-aead-encrypt id kbv nbv ptbv aadbv out)))
           (when (< rc 0)
             (raise-crypto 'aead "crypto-aead-encrypt: encryption failed (check key/nonce lengths)"))
           out))))

    (define crypto-aead-decrypt
      (case-lambda
        ((alg key nonce ciphertext) (crypto-aead-decrypt alg key nonce ciphertext #f))
        ((alg key nonce ciphertext aad)
         (require-crypto "crypto-aead-decrypt")
         (let* ((id (aead-alg->id alg "crypto-aead-decrypt"))
                (kbv (to-bytes key "crypto-aead-decrypt"))
                (nbv (to-bytes nonce "crypto-aead-decrypt"))
                (ctbv (to-bytes ciphertext "crypto-aead-decrypt"))
                (aadbv (if aad (to-bytes aad "crypto-aead-decrypt") #f)))
           (when (< (bytevector-length ctbv) 16)
             (raise-crypto 'auth-failed "crypto-aead-decrypt: ciphertext shorter than authentication tag"))
           (let* ((pt-len (- (bytevector-length ctbv) 16))
                  (out (make-bytevector pt-len))
                  (rc (%crypto-aead-decrypt id kbv nbv ctbv aadbv out)))
             (cond
               ((= rc -10)
                (raise-crypto 'auth-failed "crypto-aead-decrypt: authentication tag verification failed"))
               ((< rc 0)
                (raise-crypto 'aead "crypto-aead-decrypt: decryption failed (check key/nonce lengths)"))
               (else out)))))))

    (define crypto-key-generate
      (case-lambda
        ((kind)
         (cond
           ((eq? kind 'rsa) (crypto-key-generate 'rsa 2048))
           ((eq? kind 'ecdsa-p256) (crypto-key-generate 'ecdsa-p256 256))
           ((eq? kind 'ed25519) (crypto-key-generate 'ed25519 256))
           (else (error "crypto-key-generate: unsupported key kind" kind))))
        ((kind bits)
         (require-crypto "crypto-key-generate")
         (let* ((kid (cond
                       ((eq? kind 'rsa) 1)
                       ((eq? kind 'ecdsa-p256) 2)
                       ((eq? kind 'ed25519) 3)
                       (else (error "crypto-key-generate: unsupported key kind" kind))))
                (priv-buf (make-bytevector 8192))
                (pub-buf  (make-bytevector 4096))
                (rc (%crypto-key-generate kid bits priv-buf pub-buf)))
           (when (< rc 0)
             (raise-crypto 'keygen "crypto-key-generate: key generation failed"))
           (let* ((priv-len (quotient rc 1048576))
                  (pub-len  (remainder rc 1048576))
                  (priv-pem (utf8->string (bytevector-copy priv-buf 0 priv-len)))
                  (pub-pem  (utf8->string (bytevector-copy pub-buf 0 pub-len))))
             (list (cons 'private-key-pem priv-pem)
                   (cons 'public-key-pem pub-pem)))))))

    (define (crypto-public-key-from-private priv-pem)
      (require-crypto "crypto-public-key-from-private")
      (let* ((pbv (to-bytes priv-pem "crypto-public-key-from-private"))
             (out (make-bytevector 4096))
             (n (%crypto-pub-from-priv pbv out)))
        (when (< n 0)
          (raise-crypto 'key-parse "crypto-public-key-from-private: invalid private key PEM"))
        (utf8->string (bytevector-copy out 0 n))))

    (define (sig-alg->id alg who)
      (cond
        ((eq? alg 'rsa-pkcs1-sha256) 1)
        ((eq? alg 'rsa-pss-sha256)   2)
        ((eq? alg 'ecdsa-p256-sha256) 3)
        ((eq? alg 'ed25519)          4)
        (else (error (string-append who ": unsupported signature algorithm") alg))))

    (define (crypto-sign alg priv-pem data)
      (require-crypto "crypto-sign")
      (let* ((id (sig-alg->id alg "crypto-sign"))
             (pbv (to-bytes priv-pem "crypto-sign"))
             (dbv (to-bytes data "crypto-sign"))
             (sig (make-bytevector 1024))
             (n (%crypto-sign id pbv dbv sig)))
        (when (< n 0)
          (raise-crypto 'sign "crypto-sign: signing failed (invalid key or algorithm mismatch)"))
        (bytevector-copy sig 0 n)))

    (define (crypto-verify alg pub-pem data signature)
      (require-crypto "crypto-verify")
      (let* ((id (sig-alg->id alg "crypto-verify"))
             (pbv (to-bytes pub-pem "crypto-verify"))
             (dbv (to-bytes data "crypto-verify"))
             (sbv (to-bytes signature "crypto-verify"))
             (rc (%crypto-verify id pbv dbv sbv)))
        (cond
          ((= rc 1) #t)
          ((= rc 0) #f)
          (else (raise-crypto 'verify "crypto-verify: malformed public key or algorithm mismatch")))))

    (define (split-nul-fields bv total)
      (let loop ((i 0) (start 0) (acc '()))
        (if (>= i total)
            (reverse acc)
            (if (= (bytevector-u8-ref bv i) 0)
                (loop (+ i 1) (+ i 1)
                      (cons (utf8->string (bytevector-copy bv start i)) acc))
                (loop (+ i 1) start acc)))))

    (define (crypto-split-lines s)
      (if (= (string-length s) 0)
          '()
          (let ((len (string-length s)))
            (let loop ((i 0) (start 0) (acc '()))
              (cond
                ((= i len) (reverse (cons (substring s start i) acc)))
                ((char=? (string-ref s i) #\newline)
                 (loop (+ i 1) (+ i 1) (cons (substring s start i) acc)))
                (else (loop (+ i 1) start acc)))))))

    (define (crypto-certificate-info cert-pem)
      (require-crypto "crypto-certificate-info")
      (let* ((cbv (to-bytes cert-pem "crypto-certificate-info"))
             (out (make-bytevector 16384))
             (n (%crypto-cert-info cbv out)))
        (when (< n 0)
          (raise-crypto 'cert-parse "crypto-certificate-info: invalid X.509 certificate PEM"))
        (let ((fields (split-nul-fields out n)))
          (list (cons 'subject (list-ref fields 0))
                (cons 'issuer (list-ref fields 1))
                (cons 'not-before (list-ref fields 2))
                (cons 'not-after (list-ref fields 3))
                (cons 'san (crypto-split-lines (list-ref fields 4)))
                (cons 'key-type (string->symbol (list-ref fields 5)))
                (cons 'public-key-pem (list-ref fields 6))))))))
