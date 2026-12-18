;; (npl uuid) — RFC 9562 UUID v4 & monotonic UUID v7 backed by CSPRNG.
;;
;; Thread safety:
;; - <uuid> values are immutable 16-byte objects safe to share across threads.
;; - uuid-v7 uses an internal mutex to guarantee strict process-wide
;;   monotonicity within the same millisecond (12-bit rand_a sub-ms counter)
;;   and handles small wall-clock rollbacks by continuing from the last
;;   issued timestamp until wall time catches up.
(define-library (npl uuid)
  (export uuid? make-uuid uuid-nil
          uuid-v4 uuid-v7
          uuid->bytevector uuid->string string->uuid
          uuid-version uuid-time uuid=?)
  (import (scheme base)
          (only (npl binary) hex-encode hex-decode)
          (npl crypto)
          (npl time)
          (only (npl thread) make-mutex mutex-lock! mutex-unlock!
                             abandoned-mutex-exception?))
  (begin
    (define-record-type <uuid>
      (%make-uuid bytes)
      uuid?
      (bytes uuid-raw-bytes))

    (define uuid-nil (%make-uuid (make-bytevector 16 0)))

    (define (make-uuid bv)
      (unless (and (bytevector? bv) (= (bytevector-length bv) 16))
        (error "make-uuid: expected 16-byte bytevector" bv))
      (%make-uuid (bytevector-copy bv)))

    (define (uuid->bytevector u)
      (unless (uuid? u)
        (error "uuid->bytevector: expected uuid" u))
      (bytevector-copy (uuid-raw-bytes u)))

    (define (uuid=? a b)
      (unless (and (uuid? a) (uuid? b))
        (error "uuid=?: expected two uuids" a b))
      (equal? (uuid-raw-bytes a) (uuid-raw-bytes b)))

    (define (uuid-v4)
      (let ((bv (crypto-random-bytes 16)))
        ;; Version 4: top 4 bits of byte 6 = 0100
        (bytevector-u8-set! bv 6 (+ #x40 (remainder (bytevector-u8-ref bv 6) 16)))
        ;; RFC 9562 variant: top 2 bits of byte 8 = 10
        (bytevector-u8-set! bv 8 (+ #x80 (remainder (bytevector-u8-ref bv 8) 64)))
        (%make-uuid bv)))

    ;; Process-wide monotonic UUID v7 state
    (define v7-mutex (make-mutex))
    (define v7-last-ms -1)
    (define v7-seq 0)

    (define (current-unix-ms)
      (let ((t (current-time time-utc)))
        (+ (* (time-second t) 1000)
           (quotient (time-nanosecond t) 1000000))))

    (define (with-v7-lock thunk)
      (guard (e ((abandoned-mutex-exception? e) #t))
        (mutex-lock! v7-mutex))
      (dynamic-wind
        (lambda () #f)
        thunk
        (lambda () (mutex-unlock! v7-mutex))))

    (define (uuid-v7)
      (let ((bv (crypto-random-bytes 16))
            (ts 0)
            (seq 0))
        (with-v7-lock
          (lambda ()
            (let ((now (current-unix-ms)))
              (cond
                ((> now v7-last-ms)
                 (set! v7-last-ms now)
                 ;; Seed 12-bit rand_a with top bit 0 to leave >= 2048 increments per ms
                 (let ((r (+ (* (remainder (bytevector-u8-ref bv 6) 8) 256)
                             (bytevector-u8-ref bv 7))))
                   (set! v7-seq r)))
                (else
                 ;; Same ms or clock rollback: advance monotonic counter
                 (if (< v7-seq 4095)
                     (set! v7-seq (+ v7-seq 1))
                     (begin
                       (set! v7-last-ms (+ v7-last-ms 1))
                       (set! v7-seq 0)))))
              (set! ts v7-last-ms)
              (set! seq v7-seq))))
        ;; Bytes 0..5: 48-bit big-endian Unix timestamp in ms
        (let loop ((i 5) (v ts))
          (when (>= i 0)
            (bytevector-u8-set! bv i (remainder v 256))
            (loop (- i 1) (quotient v 256))))
        ;; Bytes 6..7: version 7 (0111) + 12-bit monotonic seq
        (bytevector-u8-set! bv 6 (+ #x70 (quotient seq 256)))
        (bytevector-u8-set! bv 7 (remainder seq 256))
        ;; Byte 8: RFC 9562 variant 10xxxxxx
        (bytevector-u8-set! bv 8 (+ #x80 (remainder (bytevector-u8-ref bv 8) 64)))
        (%make-uuid bv)))

    (define (uuid->string u)
      (unless (uuid? u)
        (error "uuid->string: expected uuid" u))
      (let ((h (hex-encode (uuid-raw-bytes u))))
        (string-append
          (substring h 0 8) "-"
          (substring h 8 12) "-"
          (substring h 12 16) "-"
          (substring h 16 20) "-"
          (substring h 20 32))))

    (define (string->uuid str)
      (unless (string? str)
        (error "string->uuid: expected string" str))
      (unless (and (= (string-length str) 36)
                   (char=? (string-ref str 8) #\-)
                   (char=? (string-ref str 13) #\-)
                   (char=? (string-ref str 18) #\-)
                   (char=? (string-ref str 23) #\-))
        (error "string->uuid: invalid canonical UUID format" str))
      (let ((hex (string-append
                   (substring str 0 8)
                   (substring str 9 13)
                   (substring str 14 18)
                   (substring str 19 23)
                   (substring str 24 36))))
        (%make-uuid (hex-decode hex))))

    (define (uuid-version u)
      (unless (uuid? u)
        (error "uuid-version: expected uuid" u))
      (quotient (bytevector-u8-ref (uuid-raw-bytes u) 6) 16))

    (define (uuid-time u)
      (unless (uuid? u)
        (error "uuid-time: expected uuid" u))
      (if (= (uuid-version u) 7)
          (let ((bv (uuid-raw-bytes u)))
            (let loop ((i 0) (acc 0))
              (if (= i 6)
                  acc
                  (loop (+ i 1) (+ (* acc 256) (bytevector-u8-ref bv i))))))
          #f))))
