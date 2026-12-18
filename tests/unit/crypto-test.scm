(import (scheme base)
        (npl binary)
        (npl crypto)
        (npl test))

(test-begin "npl-crypto")

(test-group "backend-independent"
  (test-assert (boolean? (crypto-available?)))
  (test-assert (boolean? (crypto-argon2id-available?)))
  (test-assert (crypto-constant-time=? #u8(1 2 3) #u8(1 2 3)))
  (test-assert (not (crypto-constant-time=? #u8(1 2 3) #u8(1 2 4))))
  ;; Cross-consistency with (npl binary)
  (test-equal (base64-encode #u8(1 2 3 4 5)) (crypto-base64-encode #u8(1 2 3 4 5)))
  (test-equal #u8(102 111 111) (crypto-base64-decode "Zm9v"))
  (test-equal (base64url-encode #u8(#xfb #xff #xfe)) (crypto-base64url-encode #u8(#xfb #xff #xfe)))
  (test-equal #u8(#xfb #xff #xfe) (crypto-base64url-decode (crypto-base64url-encode #u8(#xfb #xff #xfe)))))

(if (not (crypto-available?))
    ;; Stub build (-DNPL_ENABLE_TLS=OFF): verify clean unavailable errors.
    (test-group "crypto-disabled-raises"
      (test-equal 'unavailable
        (guard (e ((crypto-error? e) (crypto-error-kind e)))
          (crypto-random-bytes 16) #f))
      (test-equal 'unavailable
        (guard (e ((crypto-error? e) (crypto-error-kind e)))
          (crypto-digest 'sha256 "abc") #f))
      (test-equal 'unavailable
        (guard (e ((crypto-error? e) (crypto-error-kind e)))
          (crypto-key-generate 'ed25519) #f)))
    (begin
      (test-group "availability-and-random"
        (test-assert (crypto-available?))
        (test-assert (crypto-argon2id-available?))
        (let ((r1 (crypto-random-bytes 32))
              (r2 (crypto-random-bytes 32)))
          (test-equal 32 (bytevector-length r1))
          (test-assert (not (equal? r1 r2))))
        (test-equal 0 (bytevector-length (crypto-random-bytes 0)))
        ;; Chunked CTR-DRBG requests above 1024 bytes
        (test-equal 2048 (bytevector-length (crypto-random-bytes 2048))))

(test-group "digests-known-vectors"
  ;; FIPS 180-4 / RFC 3174 "abc"
  (test-equal "a9993e364706816aba3e25717850c26c9cd0d89d"
              (hex-encode (crypto-digest 'sha1 "abc")))
  (test-equal "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
              (hex-encode (crypto-digest 'sha256 "abc")))
  (test-equal "cb00753f45a35e8bb5a03d699ac65007272c32ab0eded1631a8b605a43ff5bed8086072ba1e7cc2358baeca134c825a7"
              (hex-encode (crypto-digest 'sha384 "abc")))
  (test-equal "ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f"
              (hex-encode (crypto-digest 'sha512 "abc"))))

(test-group "hmac-rfc4231"
  ;; RFC 4231 Test Case 2 (Jefe / what do ya want for nothing?)
  (test-equal "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843"
              (hex-encode (crypto-hmac 'sha256 "Jefe" "what do ya want for nothing?"))))

(test-group "hkdf-rfc5869"
  ;; RFC 5869 Test Case 1
  (let ((ikm  (hex-decode "0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b"))
        (salt (hex-decode "000102030405060708090a0b0c"))
        (info (hex-decode "f0f1f2f3f4f5f6f7f8f9")))
    (test-equal "3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865"
                (hex-encode (crypto-hkdf 'sha256 salt ikm info 42)))))

(test-group "pbkdf2-known-vector"
  ;; PBKDF2-HMAC-SHA256 ("password", "salt", c=1, dkLen=32)
  (test-equal "120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b"
              (hex-encode (crypto-pbkdf2-hmac 'sha256 "password" "salt" 1 32))))

(test-group "argon2id-rfc9106"
  ;; Standard Argon2id deterministic check (t=1, m=32 KiB, p=1, outlen=32)
  (let* ((h1 (crypto-argon2id "password" "somesalt" 32 1 1 32))
         (h2 (crypto-argon2id "password" "somesalt" 32 1 1 32))
         (h3 (crypto-argon2id "password" "otherslt" 32 1 1 32)))
    (test-equal 32 (bytevector-length h1))
    (test-equal h1 h2)
    (test-assert (not (equal? h1 h3)))
    ;; Known-answer check (m=64 KiB, t=2, p=1, outlen=32)
    (test-equal "16a1a498734609dd01456da406de9f3d9da93e6c86c300a12fc1465214ce4922"
                (hex-encode (crypto-argon2id "password" "somesalt" 64 2 1 32)))
    ;; Reject 32-bit overflow cost parameters before native cast
    (test-error (crypto-argon2id "password" "somesalt" (+ (expt 2 32) 64) 1 1 32))
    (test-error (crypto-argon2id "password" "somesalt" 64 (+ (expt 2 32) 1) 1 32))
    (test-error (crypto-argon2id "password" "somesalt" 64 1 (+ (expt 2 32) 1) 32))
    (test-error (crypto-argon2id "password" "somesalt" 8 1 2 32))))

(test-group "aead-aes256gcm-and-chacha20poly1305"
  (let ((key   (crypto-random-bytes 32))
        (nonce (crypto-random-bytes 12))
        (pt    (string->utf8 "secret wallet payload"))
        (aad   (string->utf8 "header-v1")))
    ;; AES-256-GCM roundtrip & tamper detection
    (let ((ct (crypto-aead-encrypt 'aes-256-gcm key nonce pt aad)))
      (test-equal (+ (bytevector-length pt) 16) (bytevector-length ct))
      (test-equal pt (crypto-aead-decrypt 'aes-256-gcm key nonce ct aad))
      ;; Tamper 1 bit -> distinguishable auth-failed error
      (let ((bad (bytevector-copy ct))
            (caught-kind #f))
        (bytevector-u8-set! bad 0 (if (= (bytevector-u8-ref bad 0) 0) 1 0))
        (guard (e ((crypto-error? e) (set! caught-kind (crypto-error-kind e))))
          (crypto-aead-decrypt 'aes-256-gcm key nonce bad aad))
        (test-equal 'auth-failed caught-kind)))
    ;; ChaCha20-Poly1305 RFC 8439 §2.8.2 test vector
    (let* ((k (hex-decode "808182838485868788898a8b8c8d8e8f909192939495969798999a9b9c9d9e9f"))
           (n (hex-decode "070000004041424344454647"))
           (a (hex-decode "50515253c0c1c2c3c4c5c6c7"))
           (p (string->utf8 "Ladies and Gentlemen of the class of '99: If I could offer you only one tip for the future, sunscreen would be it."))
           (c (crypto-aead-encrypt 'chacha20-poly1305 k n p a))
           (expected (hex-decode "d31a8d34648e60db7b86afbc53ef7ec2a4aded51296e08fea9e2b5a736ee62d63dbea45e8ca9671282fafb69da92728b1a71de0a9e060b2905d6a5b67ecd3b3692ddbd7f2d778b8c9803aee328091b58fab324e4fad675945585808b4831d7bc3ff4def08e4b7a9de576d26586cec64b61161ae10b594f09e26a7e902ecbd0600691")))
      (test-equal expected c)
      (test-equal p (crypto-aead-decrypt 'chacha20-poly1305 k n c a)))))

(test-group "asymmetric-ed25519-rfc8032-and-ecdsa-rsa"
  ;; RFC 8032 §7.1 Test Vector 1 (empty message)
  (let* ((seed (hex-decode "9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60"))
         (pkcs8-der (bytevector-append
                      #u8(#x30 #x2e #x02 #x01 #x00 #x30 #x05 #x06 #x03 #x2b #x65 #x70 #x04 #x22 #x04 #x20)
                      seed))
         (priv-pem (string-append "-----BEGIN PRIVATE KEY-----\n"
                                  (base64-encode pkcs8-der)
                                  "\n-----END PRIVATE KEY-----\n"))
         (pub-pem (crypto-public-key-from-private priv-pem))
         (sig (crypto-sign 'ed25519 priv-pem #u8())))
    (test-equal "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b"
                (hex-encode sig))
    (test-equal #t (crypto-verify 'ed25519 pub-pem #u8() sig))
    (test-assert (not (crypto-verify 'ed25519 pub-pem #u8(1) sig))))

  ;; Ed25519 keygen + sign/verify
  (let* ((kp (crypto-key-generate 'ed25519))
         (priv (cdr (assq 'private-key-pem kp)))
         (pub  (cdr (assq 'public-key-pem kp)))
         (sig  (crypto-sign 'ed25519 priv "hello ed25519")))
    (test-equal pub (crypto-public-key-from-private priv))
    (test-equal #t (crypto-verify 'ed25519 pub "hello ed25519" sig))
    (test-assert (not (crypto-verify 'ed25519 pub "tampered" sig))))

  ;; ECDSA P-256 keygen + sign/verify
  (let* ((kp (crypto-key-generate 'ecdsa-p256))
         (priv (cdr (assq 'private-key-pem kp)))
         (pub  (cdr (assq 'public-key-pem kp)))
         (sig  (crypto-sign 'ecdsa-p256-sha256 priv "hello ecdsa")))
    (test-equal pub (crypto-public-key-from-private priv))
    (test-equal #t (crypto-verify 'ecdsa-p256-sha256 pub "hello ecdsa" sig))
    (test-assert (not (crypto-verify 'ecdsa-p256-sha256 pub "bad" sig))))

  ;; RSA-2048 keygen + PKCS1 & PSS sign/verify
  (let* ((kp (crypto-key-generate 'rsa 2048))
         (priv (cdr (assq 'private-key-pem kp)))
         (pub  (cdr (assq 'public-key-pem kp)))
         (sig1 (crypto-sign 'rsa-pkcs1-sha256 priv "hello rsa pkcs1"))
         (sig2 (crypto-sign 'rsa-pss-sha256 priv "hello rsa pss")))
    (test-equal pub (crypto-public-key-from-private priv))
    (test-equal #t (crypto-verify 'rsa-pkcs1-sha256 pub "hello rsa pkcs1" sig1))
    (test-assert (not (crypto-verify 'rsa-pkcs1-sha256 pub "tampered" sig1)))
    (test-equal #t (crypto-verify 'rsa-pss-sha256 pub "hello rsa pss" sig2))
    (test-assert (not (crypto-verify 'rsa-pss-sha256 pub "tampered" sig2)))
    ;; Malformed key raises error
    (test-error (crypto-verify 'rsa-pkcs1-sha256 "NOT A KEY" "x" sig1))))


(test-group "aes256gcm-nist-kat-and-x509-cert-info"
  ;; NIST SP 800-38D Test Case 13 (AES-256-GCM, all-zero 32-byte key & 12-byte IV, empty PT/AAD)
  (test-equal "530f8afbc74536b9a963b4f1c4cb738b"
              (hex-encode (crypto-aead-encrypt 'aes-256-gcm
                                               (make-bytevector 32 0)
                                               (make-bytevector 12 0)
                                               #u8() #u8())))
  ;; X.509 certificate parsing
  (let* ((pem (string-append
                "-----BEGIN CERTIFICATE-----
"
                "MIIBpjCCAU2gAwIBAgIUXRGcNgJ4UQAp6TTj+5uz2+0J9tswCgYIKoZIzj0EAwIw
"
                "KTEZMBcGA1UEAwwQdGVzdC5ucGwuZXhhbXBsZTEMMAoGA1UECgwDTlBMMB4XDTI2
"
                "MTIxODAyNTYyMloXDTM2MTIxNTAyNTYyMlowKTEZMBcGA1UEAwwQdGVzdC5ucGwu
"
                "ZXhhbXBsZTEMMAoGA1UECgwDTlBMMFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAE
"
                "Vl2FOlOgrkGeOOEsFCJn0lD7avSIWKnsZkPGsIppGELrw/6IdNJR1EKLVUQSC3av
"
                "yDRCt91zxVhihIb3Ktmv1qNTMFEwHQYDVR0OBBYEFJwCgJ+02PVSHhOgQUDseacn
"
                "5e3HMB8GA1UdIwQYMBaAFJwCgJ+02PVSHhOgQUDseacn5e3HMA8GA1UdEwEB/wQF
"
                "MAMBAf8wCgYIKoZIzj0EAwIDRwAwRAIgLja9g72+urSHJxmFjB6lxX4uhmAg9nvz
"
                "fn5UVczVNd4CIGmFsPuXPDk+FtBf4eNTw8YjbwLVcONuiG9rDXJu+3Si
"
                "-----END CERTIFICATE-----
"))
         (info (crypto-certificate-info pem)))
    (test-equal "CN=test.npl.example, O=NPL" (cdr (assq 'subject info)))
    (test-equal "CN=test.npl.example, O=NPL" (cdr (assq 'issuer info)))
    (test-equal 'ecdsa (cdr (assq 'key-type info)))
    (test-assert (string? (cdr (assq 'public-key-pem info))))
    (test-error (crypto-certificate-info "NOT A CERT"))))

;; Direct symbol coverage for (npl crypto)
(test-equal #t (pair? (crypto-key-generate 'ed25519)))
(test-equal #t
  (let ((kp (crypto-key-generate 'ed25519)))
    (bytevector? (crypto-sign 'ed25519 (cdr (assq 'private-key-pem kp)) "msg"))))
(test-equal #t
  (guard (e ((crypto-error? e)
             (and (symbol? (crypto-error-kind e))
                  (string? (crypto-error-message e)))))
    (crypto-aead-decrypt 'aes-256-gcm (make-bytevector 32 0) (make-bytevector 12 0)
                         (make-bytevector 16 0) #u8())
    #f))))
(test-end "npl-crypto")
(finish-tests "npl-crypto")
