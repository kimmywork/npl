;; (npl binary) — Strict binary encodings (Base64/Base64URL/Hex),
;; explicit-endian integer codecs, bytevector utilities, growable
;; bytevector-builder, and strict RFC 3629 UTF-8 validation/decoding.
;;
;; Thread safety:
;; - All pure encode/decode/codec/UTF-8 procedures are re-entrant and
;;   thread-safe on immutable/unshared inputs.
;; - <bytevector-builder> is mutable and single-owner (external
;;   synchronization is required for concurrent mutation).
(define-library (npl binary)
  (export base64-encode base64-decode
          base64url-encode base64url-decode
          hex-encode hex-decode
          bytevector-u16-ref bytevector-u16-set!
          bytevector-s16-ref bytevector-s16-set!
          bytevector-u32-ref bytevector-u32-set!
          bytevector-s32-ref bytevector-s32-set!
          bytevector-u32-ref/le bytevector-u32-set!/le
          bytevector-s32-ref/le bytevector-s32-set!/le
          bytevector-f32-ref/le bytevector-f32-set!/le
          bytevector-u64-ref bytevector-u64-set!
          bytevector-s64-ref bytevector-s64-set!
          integer->bytevector bytevector->integer
          bytevector-xor bytevector-constant-time=?
          bytevector-index bytevector-search
          make-bytevector-builder bytevector-builder?
          write-u8 write-u16 write-u32 write-u64
          write-bytes write-string-utf8
          bytevector-builder-length bytevector-builder->bytevector
          bytevector-builder-reset!
          utf8-valid? utf8->string/strict utf8->string/replace)
  (import (rename (scheme base) (write-u8 r7rs-write-u8))
          (scheme case-lambda))
  (begin
    ;; ---- Bitwise helpers (exact integer, bignum-safe) ----
    (define (u8-and a b)
      (let loop ((x a) (y b) (bit 1) (acc 0))
        (if (or (= x 0) (= y 0))
            acc
            (let ((rx (remainder x 2))
                  (ry (remainder y 2)))
              (loop (quotient x 2) (quotient y 2) (* bit 2)
                    (if (and (= rx 1) (= ry 1)) (+ acc bit) acc))))))

    (define (u8-ior a b)
      (let loop ((x a) (y b) (bit 1) (acc 0))
        (if (and (= x 0) (= y 0))
            acc
            (let ((rx (remainder x 2))
                  (ry (remainder y 2)))
              (loop (quotient x 2) (quotient y 2) (* bit 2)
                    (if (or (= rx 1) (= ry 1)) (+ acc bit) acc))))))

    (define (u8-xor a b)
      (let loop ((x a) (y b) (bit 1) (acc 0))
        (if (and (= x 0) (= y 0))
            acc
            (let ((rx (remainder x 2))
                  (ry (remainder y 2)))
              (loop (quotient x 2) (quotient y 2) (* bit 2)
                    (if (not (= rx ry)) (+ acc bit) acc))))))

    (define (check-bv bv who)
      (unless (bytevector? bv)
        (error (string-append who ": expected bytevector") bv)))

    (define (bv-check-slice bv start end who)
      (check-bv bv who)
      (let ((n (bytevector-length bv)))
        (unless (and (exact-integer? start) (exact-integer? end)
                     (<= 0 start) (<= start end) (<= end n))
          (error (string-append who ": slice out of bounds") start end n))))

    (define (check-endian endian who)
      (unless (or (eq? endian 'big) (eq? endian 'little))
        (error (string-append who ": expected 'big or 'little") endian)))

    ;; ---- Base64 & Base64URL (RFC 4648) ----
    (define b64-std-alphabet
      "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/")
    (define b64-url-alphabet
      "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")

    (define (make-decode-table alphabet)
      (let ((tbl (make-vector 128 -1)))
        (do ((i 0 (+ i 1)))
            ((= i 64) tbl)
          (vector-set! tbl (char->integer (string-ref alphabet i)) i))))

    (define b64-std-dec (make-decode-table b64-std-alphabet))
    (define b64-url-dec (make-decode-table b64-url-alphabet))

    (define (b64-encode-impl bv alphabet pad? who)
      (let* ((data (cond ((bytevector? bv) bv)
                         ((string? bv) (string->utf8 bv))
                         (else (error (string-append who ": expected bytevector or string") bv))))
             (n (bytevector-length data)))
        (if (= n 0)
            ""
            (let* ((full (quotient n 3))
                   (rem (remainder n 3))
                   (out-len (+ (* full 4)
                               (cond ((= rem 0) 0)
                                     (pad? 4)
                                     ((= rem 1) 2)
                                     (else 3))))
                   (out (make-string out-len #\=)))
              (let loop ((i 0) (j 0))
                (cond
                  ((<= (+ i 3) n)
                   (let* ((b0 (bytevector-u8-ref data i))
                          (b1 (bytevector-u8-ref data (+ i 1)))
                          (b2 (bytevector-u8-ref data (+ i 2)))
                          (v (+ (* b0 65536) (* b1 256) b2)))
                     (string-set! out j       (string-ref alphabet (quotient v 262144)))
                     (string-set! out (+ j 1) (string-ref alphabet (remainder (quotient v 4096) 64)))
                     (string-set! out (+ j 2) (string-ref alphabet (remainder (quotient v 64) 64)))
                     (string-set! out (+ j 3) (string-ref alphabet (remainder v 64)))
                     (loop (+ i 3) (+ j 4))))
                  ((= rem 1)
                   (let ((b0 (bytevector-u8-ref data i)))
                     (string-set! out j       (string-ref alphabet (quotient b0 4)))
                     (string-set! out (+ j 1) (string-ref alphabet (* (remainder b0 4) 16)))
                     out))
                  ((= rem 2)
                   (let* ((b0 (bytevector-u8-ref data i))
                          (b1 (bytevector-u8-ref data (+ i 1)))
                          (v (+ (* b0 256) b1)))
                     (string-set! out j       (string-ref alphabet (quotient v 1024)))
                     (string-set! out (+ j 1) (string-ref alphabet (remainder (quotient v 16) 64)))
                     (string-set! out (+ j 2) (string-ref alphabet (* (remainder v 16) 4)))
                     out))
                  (else out)))))))

    (define (b64-decode-impl str tbl who)
      (unless (string? str)
        (error (string-append who ": expected string") str))
      (let ((len (string-length str)))
        (if (= len 0)
            (make-bytevector 0)
            (let* ((pad (cond
                          ((and (>= len 2)
                                (char=? (string-ref str (- len 1)) #\=)
                                (char=? (string-ref str (- len 2)) #\=))
                           2)
                          ((char=? (string-ref str (- len 1)) #\=) 1)
                          (else 0)))
                   (eff (- len pad)))
              ;; If padded, total length must be a multiple of 4
              (when (and (> pad 0) (not (= (remainder len 4) 0)))
                (error (string-append who ": invalid base64 padding length") str))
              ;; Effective data length mod 4 cannot be 1
              (let ((rem (remainder eff 4)))
                (when (= rem 1)
                  (error (string-append who ": invalid base64 length") str))
                (when (and (= pad 2) (not (= rem 2)))
                  (error (string-append who ": invalid base64 padding") str))
                (when (and (= pad 1) (not (= rem 3)))
                  (error (string-append who ": invalid base64 padding") str))
                (let* ((full (quotient eff 4))
                       (out-len (+ (* full 3) (cond ((= rem 0) 0) ((= rem 2) 1) (else 2))))
                       (out (make-bytevector out-len)))
                  (define (dec-char idx)
                    (let ((cp (char->integer (string-ref str idx))))
                      (if (>= cp 128)
                          (error (string-append who ": invalid base64 character") (string-ref str idx))
                          (let ((v (vector-ref tbl cp)))
                            (if (< v 0)
                                (error (string-append who ": invalid base64 character") (string-ref str idx))
                                v)))))
                  (let loop ((i 0) (j 0))
                    (cond
                      ((<= (+ i 4) eff)
                       (let* ((c0 (dec-char i))
                              (c1 (dec-char (+ i 1)))
                              (c2 (dec-char (+ i 2)))
                              (c3 (dec-char (+ i 3)))
                              (v (+ (* c0 262144) (* c1 4096) (* c2 64) c3)))
                         (bytevector-u8-set! out j       (quotient v 65536))
                         (bytevector-u8-set! out (+ j 1) (remainder (quotient v 256) 256))
                         (bytevector-u8-set! out (+ j 2) (remainder v 256))
                         (loop (+ i 4) (+ j 3))))
                      ((= rem 2)
                       (let ((c0 (dec-char i))
                             (c1 (dec-char (+ i 1))))
                         ;; Strict RFC 4648 §3.5: unused lower 4 bits must be 0
                         (unless (= (remainder c1 16) 0)
                           (error (string-append who ": non-zero trailing base64 bits") str))
                         (bytevector-u8-set! out j (+ (* c0 4) (quotient c1 16)))
                         out))
                      ((= rem 3)
                       (let ((c0 (dec-char i))
                             (c1 (dec-char (+ i 1)))
                             (c2 (dec-char (+ i 2))))
                         ;; Strict RFC 4648 §3.5: unused lower 2 bits must be 0
                         (unless (= (remainder c2 4) 0)
                           (error (string-append who ": non-zero trailing base64 bits") str))
                         (let ((v (+ (* c0 4096) (* c1 64) c2)))
                           (bytevector-u8-set! out j       (quotient v 1024))
                           (bytevector-u8-set! out (+ j 1) (remainder (quotient v 4) 256))
                           out)))
                      (else out)))))))))

    (define base64-encode
      (case-lambda
        ((bv) (b64-encode-impl bv b64-std-alphabet #t "base64-encode"))
        ((bv pad?) (b64-encode-impl bv b64-std-alphabet pad? "base64-encode"))))

    (define (base64-decode str)
      (b64-decode-impl str b64-std-dec "base64-decode"))

    (define base64url-encode
      (case-lambda
        ((bv) (b64-encode-impl bv b64-url-alphabet #f "base64url-encode"))
        ((bv pad?) (b64-encode-impl bv b64-url-alphabet pad? "base64url-encode"))))

    (define (base64url-decode str)
      (b64-decode-impl str b64-url-dec "base64url-decode"))

    ;; ---- Hex (lowercase output, case-insensitive strict input) ----
    (define binary-hex-digits "0123456789abcdef")

    (define (hex-encode bv)
      (check-bv bv "hex-encode")
      (let* ((n (bytevector-length bv))
             (out (make-string (* n 2))))
        (do ((i 0 (+ i 1)))
            ((= i n) out)
          (let ((b (bytevector-u8-ref bv i)))
            (string-set! out (* i 2)       (string-ref binary-hex-digits (quotient b 16)))
            (string-set! out (+ (* i 2) 1) (string-ref binary-hex-digits (remainder b 16)))))))

    (define (hex-nibble c)
      (let ((cp (char->integer c)))
        (cond
          ((and (>= cp 48) (<= cp 57))  (- cp 48))
          ((and (>= cp 97) (<= cp 102)) (- cp 87))
          ((and (>= cp 65) (<= cp 70))  (- cp 55))
          (else -1))))

    (define (hex-decode str)
      (unless (string? str)
        (error "hex-decode: expected string" str))
      (let ((len (string-length str)))
        (when (odd? len)
          (error "hex-decode: odd hex string length" len))
        (let* ((n (quotient len 2))
               (out (make-bytevector n)))
          (do ((i 0 (+ i 1)))
              ((= i n) out)
            (let ((hi (hex-nibble (string-ref str (* i 2))))
                  (lo (hex-nibble (string-ref str (+ (* i 2) 1)))))
              (when (or (< hi 0) (< lo 0))
                (error "hex-decode: invalid hex character" str))
              (bytevector-u8-set! out i (+ (* hi 16) lo)))))))

    ;; ---- Explicit-endian integer codecs ----
    (define (check-fixed-range bv offset width who)
      (check-bv bv who)
      (unless (and (exact-integer? offset) (>= offset 0)
                   (<= (+ offset width) (bytevector-length bv)))
        (error (string-append who ": offset out of bounds") offset width (bytevector-length bv))))

    (define (read-uint bv offset width endian who)
      (check-fixed-range bv offset width who)
      (check-endian endian who)
      (if (eq? endian 'big)
          (let loop ((i 0) (acc 0))
            (if (= i width)
                acc
                (loop (+ i 1) (+ (* acc 256) (bytevector-u8-ref bv (+ offset i))))))
          (let loop ((i (- width 1)) (acc 0))
            (if (< i 0)
                acc
                (loop (- i 1) (+ (* acc 256) (bytevector-u8-ref bv (+ offset i))))))))

    (define (write-uint! bv offset width val endian max-u who)
      (check-fixed-range bv offset width who)
      (check-endian endian who)
      (unless (and (exact-integer? val) (>= val 0) (<= val max-u))
        (error (string-append who ": integer out of range") val 0 max-u))
      (if (eq? endian 'big)
          (let loop ((i (- width 1)) (v val))
            (when (>= i 0)
              (bytevector-u8-set! bv (+ offset i) (remainder v 256))
              (loop (- i 1) (quotient v 256))))
          (let loop ((i 0) (v val))
            (when (< i width)
              (bytevector-u8-set! bv (+ offset i) (remainder v 256))
              (loop (+ i 1) (quotient v 256)))))
      (values))

    (define (u->s u half full)
      (if (>= u half) (- u full) u))

    (define (s->u s min-s max-s full who)
      (unless (and (exact-integer? s) (>= s min-s) (<= s max-s))
        (error (string-append who ": signed integer out of range") s min-s max-s))
      (if (< s 0) (+ s full) s))

    (define U16-MAX 65535)
    (define U16-MOD 65536)
    (define S16-MIN -32768)
    (define S16-MAX 32767)

    (define U32-MAX 4294967295)
    (define U32-MOD 4294967296)
    (define S32-MIN -2147483648)
    (define S32-MAX 2147483647)

    (define U64-MAX 18446744073709551615)
    (define U64-MOD 18446744073709551616)
    (define S64-MIN -9223372036854775808)
    (define S64-MAX 9223372036854775807)

    (define bytevector-u16-ref
      (case-lambda
        ((bv off) (read-uint bv off 2 'big "bytevector-u16-ref"))
        ((bv off end) (read-uint bv off 2 end "bytevector-u16-ref"))))
    (define bytevector-u16-set!
      (case-lambda
        ((bv off val) (write-uint! bv off 2 val 'big U16-MAX "bytevector-u16-set!"))
        ((bv off val end) (write-uint! bv off 2 val end U16-MAX "bytevector-u16-set!"))))

    (define bytevector-s16-ref
      (case-lambda
        ((bv off) (u->s (read-uint bv off 2 'big "bytevector-s16-ref") 32768 U16-MOD))
        ((bv off end) (u->s (read-uint bv off 2 end "bytevector-s16-ref") 32768 U16-MOD))))
    (define bytevector-s16-set!
      (case-lambda
        ((bv off val) (write-uint! bv off 2 (s->u val S16-MIN S16-MAX U16-MOD "bytevector-s16-set!") 'big U16-MAX "bytevector-s16-set!"))
        ((bv off val end) (write-uint! bv off 2 (s->u val S16-MIN S16-MAX U16-MOD "bytevector-s16-set!") end U16-MAX "bytevector-s16-set!"))))

    (define bytevector-u32-ref
      (case-lambda
        ((bv off) (read-uint bv off 4 'big "bytevector-u32-ref"))
        ((bv off end) (read-uint bv off 4 end "bytevector-u32-ref"))))
    (define bytevector-u32-set!
      (case-lambda
        ((bv off val) (write-uint! bv off 4 val 'big U32-MAX "bytevector-u32-set!"))
        ((bv off val end) (write-uint! bv off 4 val end U32-MAX "bytevector-u32-set!"))))

    (define bytevector-s32-ref
      (case-lambda
        ((bv off) (u->s (read-uint bv off 4 'big "bytevector-s32-ref") 2147483648 U32-MOD))
        ((bv off end) (u->s (read-uint bv off 4 end "bytevector-s32-ref") 2147483648 U32-MOD))))
    (define bytevector-s32-set!
      (case-lambda
        ((bv off val) (write-uint! bv off 4 (s->u val S32-MIN S32-MAX U32-MOD "bytevector-s32-set!") 'big U32-MAX "bytevector-s32-set!"))
        ((bv off val end) (write-uint! bv off 4 (s->u val S32-MIN S32-MAX U32-MOD "bytevector-s32-set!") end U32-MAX "bytevector-s32-set!"))))

    ;; Specialized fixed-arity little-endian 32-bit codecs (no case-lambda or endian dispatch).
    (define (bytevector-u32-ref/le bv off)
      (+ (bytevector-u8-ref bv off)
         (* (bytevector-u8-ref bv (+ off 1)) 256)
         (* (bytevector-u8-ref bv (+ off 2)) 65536)
         (* (bytevector-u8-ref bv (+ off 3)) 16777216)))

    (define (bytevector-u32-set!/le bv off val)
      (unless (and (exact-integer? val) (>= val 0) (<= val 4294967295))
        (error "bytevector-u32-set!/le: value out of range" val))
      (bytevector-u8-set! bv off (remainder val 256))
      (let ((v1 (quotient val 256)))
        (bytevector-u8-set! bv (+ off 1) (remainder v1 256))
        (let ((v2 (quotient v1 256)))
          (bytevector-u8-set! bv (+ off 2) (remainder v2 256))
          (bytevector-u8-set! bv (+ off 3) (remainder (quotient v2 256) 256)))))

    (define (bytevector-s32-ref/le bv off)
      (let ((u (bytevector-u32-ref/le bv off)))
        (if (>= u 2147483648) (- u 4294967296) u)))

    (define (bytevector-s32-set!/le bv off val)
      (unless (and (exact-integer? val) (>= val -2147483648) (<= val 2147483647))
        (error "bytevector-s32-set!/le: value out of range" val))
      (bytevector-u32-set!/le bv off (if (< val 0) (+ val 4294967296) val)))

    (define (bytevector-f32-ref/le bv off)
      (let* ((u (bytevector-u32-ref/le bv off))
             (neg (>= u 2147483648))
             (sign (if neg -1.0 1.0))
             (exp (remainder (quotient u 8388608) 256))
             (frac (remainder u 8388608)))
        (cond
          ((= exp 255)
           (if (= frac 0) (* sign +inf.0) +nan.0))
          ((= exp 0)
           (if (= frac 0)
               (* sign 0.0)
               (* sign (inexact frac) (expt 2.0 -149))))
          (else
           (* sign (+ 1.0 (/ (inexact frac) 8388608.0)) (expt 2.0 (- exp 127)))))))

    (define (bytevector-f32-set!/le bv off val)
      (unless (real? val)
        (error "bytevector-f32-set!/le: expected real" val))
      (let ((x (inexact val)))
        (cond
          ((not (= x x))
           (bytevector-u32-set!/le bv off 2143289344))
          ((= x +inf.0)
           (bytevector-u32-set!/le bv off 2139095040))
          ((= x -inf.0)
           (bytevector-u32-set!/le bv off 4286578688))
          ((= x 0.0)
           (bytevector-u32-set!/le bv off (if (< (/ 1.0 x) 0.0) 2147483648 0)))
          (else
           (let* ((neg (< x 0.0))
                  (ax (if neg (- x) x))
                  (sign-bit (if neg 2147483648 0))
                  (e (let loop ((v ax) (k 0))
                       (cond
                         ((>= v 2.0) (loop (/ v 2.0) (+ k 1)))
                         ((< v 1.0) (loop (* v 2.0) (- k 1)))
                         (else k)))))
             (cond
               ((> e 127)
                (bytevector-u32-set!/le bv off (+ sign-bit 2139095040)))
               ((< e -126)
                (let* ((scaled (* ax (expt 2.0 149)))
                       (mant (exact (round scaled))))
                  (if (>= mant 8388608)
                      (bytevector-u32-set!/le bv off (+ sign-bit 8388608))
                      (bytevector-u32-set!/le bv off (+ sign-bit mant)))))
               (else
                (let* ((norm (/ ax (expt 2.0 e)))
                       (mant (exact (round (* (- norm 1.0) 8388608.0)))))
                  (if (>= mant 8388608)
                      (let ((e2 (+ e 1)))
                        (if (> e2 127)
                            (bytevector-u32-set!/le bv off (+ sign-bit 2139095040))
                            (bytevector-u32-set!/le bv off (+ sign-bit (* (+ e2 127) 8388608)))))
                      (bytevector-u32-set!/le bv off
                        (+ sign-bit (* (+ e 127) 8388608) mant)))))))))))

    (define bytevector-u64-ref
      (case-lambda
        ((bv off) (read-uint bv off 8 'big "bytevector-u64-ref"))
        ((bv off end) (read-uint bv off 8 end "bytevector-u64-ref"))))
    (define bytevector-u64-set!
      (case-lambda
        ((bv off val) (write-uint! bv off 8 val 'big U64-MAX "bytevector-u64-set!"))
        ((bv off val end) (write-uint! bv off 8 val end U64-MAX "bytevector-u64-set!"))))

    (define bytevector-s64-ref
      (case-lambda
        ((bv off) (u->s (read-uint bv off 8 'big "bytevector-s64-ref") 9223372036854775808 U64-MOD))
        ((bv off end) (u->s (read-uint bv off 8 end "bytevector-s64-ref") 9223372036854775808 U64-MOD))))
    (define bytevector-s64-set!
      (case-lambda
        ((bv off val) (write-uint! bv off 8 (s->u val S64-MIN S64-MAX U64-MOD "bytevector-s64-set!") 'big U64-MAX "bytevector-s64-set!"))
        ((bv off val end) (write-uint! bv off 8 (s->u val S64-MIN S64-MAX U64-MOD "bytevector-s64-set!") end U64-MAX "bytevector-s64-set!"))))

    ;; Arbitrary-width integer <-> bytevector (bignum-safe)
    (define integer->bytevector
      (case-lambda
        ((n len) (integer->bytevector n len 'big #f))
        ((n len endian) (integer->bytevector n len endian #f))
        ((n len endian signed?)
         (unless (exact-integer? n)
           (error "integer->bytevector: expected exact integer" n))
         (unless (and (exact-integer? len) (>= len 0))
           (error "integer->bytevector: expected non-negative length" len))
         (check-endian endian "integer->bytevector")
         (if (= len 0)
             (begin
               (unless (= n 0)
                 (error "integer->bytevector: non-zero integer cannot fit in 0 bytes" n))
               (make-bytevector 0))
             (let* ((full (expt 256 len))
                    (u (if signed?
                           (let ((half (quotient full 2)))
                             (when (or (< n (- half)) (>= n half))
                               (error "integer->bytevector: signed integer out of range" n len))
                             (if (< n 0) (+ n full) n))
                           (begin
                             (when (or (< n 0) (>= n full))
                               (error "integer->bytevector: unsigned integer out of range" n len))
                             n)))
                    (out (make-bytevector len 0)))
               (if (eq? endian 'big)
                   (let loop ((i (- len 1)) (v u))
                     (when (>= i 0)
                       (bytevector-u8-set! out i (remainder v 256))
                       (loop (- i 1) (quotient v 256))))
                   (let loop ((i 0) (v u))
                     (when (< i len)
                       (bytevector-u8-set! out i (remainder v 256))
                       (loop (+ i 1) (quotient v 256)))))
               out)))))

    (define bytevector->integer
      (case-lambda
        ((bv) (bytevector->integer bv 'big #f))
        ((bv endian) (bytevector->integer bv endian #f))
        ((bv endian signed?)
         (check-bv bv "bytevector->integer")
         (check-endian endian "bytevector->integer")
         (let ((len (bytevector-length bv)))
           (if (= len 0)
               0
               (let ((u (read-uint bv 0 len endian "bytevector->integer")))
                 (if signed?
                     (let* ((full (expt 256 len))
                            (half (quotient full 2)))
                       (if (>= u half) (- u full) u))
                     u)))))))

    ;; ---- Bytevector operations ----
    (define (bytevector-xor a b)
      (check-bv a "bytevector-xor")
      (check-bv b "bytevector-xor")
      (let ((n (bytevector-length a)))
        (unless (= n (bytevector-length b))
          (error "bytevector-xor: bytevectors must have equal length" n (bytevector-length b)))
        (let ((out (make-bytevector n)))
          (do ((i 0 (+ i 1)))
              ((= i n) out)
            (bytevector-u8-set! out i (u8-xor (bytevector-u8-ref a i) (bytevector-u8-ref b i)))))))

    ;; Constant-work byte loop: runs one fixed sequence of arithmetic operations
    ;; per byte without value-dependent bit loops or early exit.
    (define (bytevector-constant-time=? a b)
      (check-bv a "bytevector-constant-time=?")
      (check-bv b "bytevector-constant-time=?")
      (let ((n (bytevector-length a)))
        (if (not (= n (bytevector-length b)))
            #f
            (let loop ((i 0) (diff 0))
              (if (= i n)
                  (= diff 0)
                  (let ((d (- (bytevector-u8-ref a i)
                              (bytevector-u8-ref b i))))
                    (loop (+ i 1) (+ diff (* d d)))))))))

    (define bytevector-index
      (case-lambda
        ((bv target) (bytevector-index bv target 0 (bytevector-length bv)))
        ((bv target start) (bytevector-index bv target start (bytevector-length bv)))
        ((bv target start end)
         (bv-check-slice bv start end "bytevector-index")
         (let ((pred (cond
                       ((procedure? target) target)
                       ((and (exact-integer? target) (<= 0 target 255))
                        (lambda (b) (= b target)))
                       (else (error "bytevector-index: expected predicate or byte" target)))))
           (let loop ((i start))
             (cond
               ((>= i end) #f)
               ((pred (bytevector-u8-ref bv i)) i)
               (else (loop (+ i 1)))))))))

    (define bytevector-search
      (case-lambda
        ((hay needle) (bytevector-search hay needle 0 (bytevector-length hay)))
        ((hay needle start) (bytevector-search hay needle start (bytevector-length hay)))
        ((hay needle start end)
         (bv-check-slice hay start end "bytevector-search")
         (check-bv needle "bytevector-search")
         (let ((nlen (bytevector-length needle)))
           (cond
             ((= nlen 0) start)
             ((> nlen (- end start)) #f)
             (else
              (let ((limit (- end nlen))
                    (first (bytevector-u8-ref needle 0)))
                (let loop ((i start))
                  (cond
                    ((> i limit) #f)
                    ((= (bytevector-u8-ref hay i) first)
                     (let inner ((j 1))
                       (cond
                         ((= j nlen) i)
                         ((= (bytevector-u8-ref hay (+ i j)) (bytevector-u8-ref needle j))
                          (inner (+ j 1)))
                         (else (loop (+ i 1))))))
                    (else (loop (+ i 1))))))))))))

    ;; ---- Growable <bytevector-builder> (amortized O(1) append) ----
    (define-record-type <bytevector-builder>
      (%make-bv-builder buf len)
      bytevector-builder?
      (buf builder-buf builder-buf-set!)
      (len builder-len builder-len-set!))

    (define make-bytevector-builder
      (case-lambda
        (() (%make-bv-builder (make-bytevector 64) 0))
        ((cap)
         (unless (and (exact-integer? cap) (>= cap 0))
           (error "make-bytevector-builder: non-negative capacity required" cap))
         (%make-bv-builder (make-bytevector (max 16 cap)) 0))))

    (define (builder-ensure! b extra)
      (let* ((len (builder-len b))
             (need (+ len extra))
             (buf (builder-buf b))
             (cap (bytevector-length buf)))
        (when (> need cap)
          (let loop ((new-cap (max 16 cap)))
            (if (< new-cap need)
                (loop (* new-cap 2))
                (let ((nbuf (make-bytevector new-cap)))
                  (bytevector-copy! nbuf 0 buf 0 len)
                  (builder-buf-set! b nbuf)))))))

    (define (check-builder b who)
      (unless (bytevector-builder? b)
        (error (string-append who ": expected bytevector-builder") b)))

    ;; Dispatches cleanly so (npl binary) does not shadow R7RS port write-u8
    (define write-u8
      (case-lambda
        ((a) (r7rs-write-u8 a))
        ((a b)
         (if (bytevector-builder? a)
             (begin
               (unless (and (exact-integer? b) (<= 0 b 255))
                 (error "write-u8: byte out of range" b))
               (builder-ensure! a 1)
               (let ((pos (builder-len a)))
                 (bytevector-u8-set! (builder-buf a) pos b)
                 (builder-len-set! a (+ pos 1)))
               (values))
             (r7rs-write-u8 a b)))))

    (define write-u16
      (case-lambda
        ((b val) (write-u16 b val 'big))
        ((b val endian)
         (check-builder b "write-u16")
         (builder-ensure! b 2)
         (let ((pos (builder-len b)))
           (bytevector-u16-set! (builder-buf b) pos val endian)
           (builder-len-set! b (+ pos 2)))
         (values))))

    (define write-u32
      (case-lambda
        ((b val) (write-u32 b val 'big))
        ((b val endian)
         (check-builder b "write-u32")
         (builder-ensure! b 4)
         (let ((pos (builder-len b)))
           (bytevector-u32-set! (builder-buf b) pos val endian)
           (builder-len-set! b (+ pos 4)))
         (values))))

    (define write-u64
      (case-lambda
        ((b val) (write-u64 b val 'big))
        ((b val endian)
         (check-builder b "write-u64")
         (builder-ensure! b 8)
         (let ((pos (builder-len b)))
           (bytevector-u64-set! (builder-buf b) pos val endian)
           (builder-len-set! b (+ pos 8)))
         (values))))

    (define write-bytes
      (case-lambda
        ((b bv)
         (check-builder b "write-bytes")
         (check-bv bv "write-bytes")
         (write-bytes b bv 0 (bytevector-length bv)))
        ((b bv start)
         (check-builder b "write-bytes")
         (check-bv bv "write-bytes")
         (write-bytes b bv start (bytevector-length bv)))
        ((b bv start end)
         (check-builder b "write-bytes")
         (bv-check-slice bv start end "write-bytes")
         (let ((n (- end start)))
           (when (> n 0)
             (builder-ensure! b n)
             (let ((pos (builder-len b)))
               (bytevector-copy! (builder-buf b) pos bv start end)
               (builder-len-set! b (+ pos n)))))
         (values))))

    (define (write-string-utf8 b str)
      (check-builder b "write-string-utf8")
      (unless (string? str)
        (error "write-string-utf8: expected string" str))
      (write-bytes b (string->utf8 str)))

    (define (bytevector-builder-length b)
      (check-builder b "bytevector-builder-length")
      (builder-len b))

    (define (bytevector-builder->bytevector b)
      (check-builder b "bytevector-builder->bytevector")
      (bytevector-copy (builder-buf b) 0 (builder-len b)))

    (define (bytevector-builder-reset! b)
      (check-builder b "bytevector-builder-reset!")
      (builder-len-set! b 0)
      (values))

    ;; ---- Strict RFC 3629 UTF-8 validation & decoding ----
    (define (utf8-cont? b)
      (and (>= b #x80) (<= b #xBF)))

    ;; Returns (values codepoint next-index) or (values #f next-index) on invalid
    (define (utf8-step bv i end)
      (let ((b0 (bytevector-u8-ref bv i)))
        (cond
          ((< b0 #x80)
           (values b0 (+ i 1)))
          ((and (>= b0 #xC2) (<= b0 #xDF))
           (if (< (+ i 1) end)
               (let ((b1 (bytevector-u8-ref bv (+ i 1))))
                 (if (utf8-cont? b1)
                     (values (+ (* (- b0 #xC0) 64) (- b1 #x80)) (+ i 2))
                     (values #f (+ i 1))))
               (values #f (+ i 1))))
          ((and (>= b0 #xE0) (<= b0 #xEF))
           (if (< (+ i 2) end)
               (let ((b1 (bytevector-u8-ref bv (+ i 1)))
                     (b2 (bytevector-u8-ref bv (+ i 2))))
                 (if (and (utf8-cont? b1)
                          (utf8-cont? b2)
                          ;; Reject overlong E0 80..9F and UTF-16 surrogates ED A0..BF
                          (not (and (= b0 #xE0) (< b1 #xA0)))
                          (not (and (= b0 #xED) (>= b1 #xA0))))
                     (values (+ (* (- b0 #xE0) 4096) (* (- b1 #x80) 64) (- b2 #x80))
                             (+ i 3))
                     (values #f (+ i 1))))
               (values #f (+ i 1))))
          ((and (>= b0 #xF0) (<= b0 #xF4))
           (if (< (+ i 3) end)
               (let ((b1 (bytevector-u8-ref bv (+ i 1)))
                     (b2 (bytevector-u8-ref bv (+ i 2)))
                     (b3 (bytevector-u8-ref bv (+ i 3))))
                 (if (and (utf8-cont? b1)
                          (utf8-cont? b2)
                          (utf8-cont? b3)
                          ;; Reject overlong F0 80..8F and > U+10FFFF (F4 90..BF)
                          (not (and (= b0 #xF0) (< b1 #x90)))
                          (not (and (= b0 #xF4) (>= b1 #x90))))
                     (values (+ (* (- b0 #xF0) 262144)
                                (* (- b1 #x80) 4096)
                                (* (- b2 #x80) 64)
                                (- b3 #x80))
                             (+ i 4))
                     (values #f (+ i 1))))
               (values #f (+ i 1))))
          (else
           (values #f (+ i 1))))))

    (define utf8-valid?
      (case-lambda
        ((bv) (utf8-valid? bv 0 (bytevector-length bv)))
        ((bv start) (utf8-valid? bv start (bytevector-length bv)))
        ((bv start end)
         (bv-check-slice bv start end "utf8-valid?")
         (let loop ((i start))
           (if (>= i end)
               #t
               (let-values (((cp next) (utf8-step bv i end)))
                 (if cp (loop next) #f)))))))

    (define utf8->string/strict
      (case-lambda
        ((bv) (utf8->string/strict bv 0 (bytevector-length bv)))
        ((bv start) (utf8->string/strict bv start (bytevector-length bv)))
        ((bv start end)
         (bv-check-slice bv start end "utf8->string/strict")
         (unless (utf8-valid? bv start end)
           (error "utf8->string/strict: invalid UTF-8 byte sequence"))
         (utf8->string bv start end))))

    (define utf8->string/replace
      (case-lambda
        ((bv) (utf8->string/replace bv 0 (bytevector-length bv)))
        ((bv start) (utf8->string/replace bv start (bytevector-length bv)))
        ((bv start end)
         (bv-check-slice bv start end "utf8->string/replace")
         (let ((out (open-output-string)))
           (let loop ((i start))
             (if (>= i end)
                 (get-output-string out)
                 (let-values (((cp next) (utf8-step bv i end)))
                   (write-char (integer->char (if cp cp #xFFFD)) out)
                   (loop next)))))))))
)
