(import (scheme base)
        (only (npl crypto) crypto-available? crypto-error? crypto-error-kind)
        (npl uuid)
        (npl test))

(test-begin "npl-uuid")

(test-group "uuid-nil-and-roundtrip"
  (test-assert (uuid? uuid-nil))
  (test-equal "00000000-0000-0000-0000-000000000000" (uuid->string uuid-nil))
  (test-equal 0 (uuid-version uuid-nil))
  (test-equal #f (uuid-time uuid-nil))
  (let* ((s "550e8400-e29b-41d4-a716-446655440000")
         (u (string->uuid s)))
    (test-assert (uuid? u))
    (test-equal s (uuid->string u))
    (test-equal 4 (uuid-version u))
    (test-assert (uuid=? u (make-uuid (uuid->bytevector u)))))
  ;; Strict parse rejections
  (test-error (string->uuid "not-a-uuid"))
  (test-error (string->uuid "550e8400e29b41d4a716446655440000"))
  (test-error (make-uuid #u8(1 2 3))))

(if (not (crypto-available?))
    (test-group "uuid-disabled-raises"
      (test-equal 'unavailable
        (guard (e ((crypto-error? e) (crypto-error-kind e)))
          (uuid-v4) #f))
      (test-equal 'unavailable
        (guard (e ((crypto-error? e) (crypto-error-kind e)))
          (uuid-v7) #f)))
    (begin
      (test-group "uuid-v4"
        (let ((u1 (uuid-v4))
              (u2 (uuid-v4)))
          (test-equal 4 (uuid-version u1))
          (test-equal #f (uuid-time u1))
          (test-assert (not (uuid=? u1 u2)))
          ;; RFC 9562 variant bits: byte 8 top 2 bits = 10 (0x80..0xBF)
          (let ((b8 (bytevector-u8-ref (uuid->bytevector u1) 8)))
            (test-assert (and (>= b8 #x80) (<= b8 #xbf))))))

      (test-group "uuid-v7-monotonicity"
        (let ((first (uuid-v7)))
          (test-equal 7 (uuid-version first))
          (test-assert (> (uuid-time first) 1700000000000))
          ;; Generate 500 UUID v7s rapidly and verify strict lexicographic monotonicity
          (let loop ((i 0) (prev (uuid->string first)))
            (when (< i 500)
              (let* ((u (uuid-v7))
                     (s (uuid->string u)))
                (test-assert (string<? prev s))
                (loop (+ i 1) s))))))))

(test-end "npl-uuid")
(finish-tests "npl-uuid")
