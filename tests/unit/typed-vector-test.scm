(import (scheme base)
        (scheme inexact)
        (npl data typed-vector)
        (prefix (srfi 4) srfi4:)
        (npl test))

(test-begin "npl-typed-vector")

(test-group "u8-unified-with-bytevector"
  (let ((bv (bytevector 1 2 3 255)))
    (test-assert (u8vector? bv))
    (test-assert (srfi4:u8vector? bv))
    (test-assert (typed-vector? bv))
    (test-equal 'u8 (typed-vector-type bv))
    (test-equal 4 (u8vector-length bv))
    (test-equal 4 (typed-vector-byte-length bv))
    (test-equal 255 (u8vector-ref bv 3))
    (u8vector-set! bv 1 42)
    (test-equal 42 (bytevector-u8-ref bv 1))
    (test-assert (bytevector? (make-u8vector 3 7)))
    (test-assert (bytevector? (u8vector 10 20)))
    (test-equal '(1 42 3 255) (u8vector->list bv))
    (test-equal #(1 42 3 255) (u8vector->vector bv))
    (test-assert (u8vector=? bv (list->u8vector '(1 42 3 255))))
    (test-assert (u8vector=? bv (vector->u8vector #(1 42 3 255))))
    (test-equal 301 (u8vector-fold + 0 bv))
    (test-error (u8vector-set! bv 0 -1))
    (test-error (u8vector-set! bv 0 256))
    (test-error (u8vector-set! bv 0 1.5))
    (test-error (u8vector-ref bv 4))))

(test-group "integer-bounds-and-bignums"
  ;; s8
  (let ((v (s8vector -128 0 127)))
    (test-assert (s8vector? v))
    (test-equal 3 (s8vector-byte-length v))
    (test-equal '(-128 0 127) (s8vector->list v))
    (test-error (s8vector-set! v 0 -129))
    (test-error (s8vector-set! v 0 128))
    (test-error (s8vector-set! v 0 1.0)))

  ;; u16 / s16
  (let ((u (u16vector 0 65535))
        (s (s16vector -32768 32767)))
    (test-equal 4 (u16vector-byte-length u))
    (test-equal '(0 65535) (u16vector->list u))
    (test-equal '(-32768 32767) (s16vector->list s))
    (test-error (u16vector-set! u 0 65536))
    (test-error (s16vector-set! s 0 -32769)))

  ;; u32 / s32
  (let ((u (u32vector 0 4294967295))
        (s (s32vector -2147483648 2147483647)))
    (test-equal 8 (u32vector-byte-length u))
    (test-equal '(0 4294967295) (u32vector->list u))
    (test-equal '(-2147483648 2147483647) (s32vector->list s))
    (test-error (u32vector-set! u 0 -1))
    (test-error (u32vector-set! u 0 4294967296))
    (test-error (s32vector-set! s 0 2147483648)))

  ;; u64 / s64 with bignums > 2^53 and full 64-bit extremes
  (let ((u (u64vector 0 9007199254740993 18446744073709551615))
        (s (s64vector -9223372036854775808 0 9223372036854775807)))
    (test-equal 24 (u64vector-byte-length u))
    (test-equal 24 (typed-vector-byte-length s))
    (test-assert (exact-integer? (u64vector-ref u 2)))
    (test-equal 9007199254740993 (u64vector-ref u 1))
    (test-equal 18446744073709551615 (u64vector-ref u 2))
    (test-equal -9223372036854775808 (s64vector-ref s 0))
    (test-equal 9223372036854775807 (s64vector-ref s 2))
    (test-error (u64vector-set! u 0 18446744073709551616))
    (test-error (u64vector-set! u 0 -1))
    (test-error (s64vector-set! s 0 -9223372036854775809))
    (test-error (s64vector-set! s 0 9223372036854775808))))

(test-group "ieee754-f32-and-f64"
  (let ((pos-inf (/ 1.0 0.0))
        (neg-inf (/ -1.0 0.0))
        (nan-val (/ 0.0 0.0)))
    ;; f32
    (let ((v (f32vector 0.0 -0.0 1.5 -3.25 pos-inf neg-inf nan-val 1e-40)))
      (test-equal 32 (f32vector-byte-length v))
      (test-equal 0.0 (f32vector-ref v 0))
      (test-assert (< (/ 1.0 (f32vector-ref v 1)) 0.0)) ; -0.0 preserved
      (test-equal 1.5 (f32vector-ref v 2))
      (test-equal -3.25 (f32vector-ref v 3))
      (test-assert (and (infinite? (f32vector-ref v 4)) (> (f32vector-ref v 4) 0.0)))
      (test-assert (and (infinite? (f32vector-ref v 5)) (< (f32vector-ref v 5) 0.0)))
      (test-assert (nan? (f32vector-ref v 6)))
      ;; Subnormal round-trip > 0
      (test-assert (and (> (f32vector-ref v 7) 0.0) (< (f32vector-ref v 7) 1e-38)))
      ;; NaN != NaN under IEEE equality
      (test-assert (not (f32vector=? (f32vector nan-val) (f32vector nan-val))))
      ;; -0.0 = +0.0 under IEEE equality
      (test-assert (f32vector=? (f32vector -0.0) (f32vector 0.0)))
      ;; Non-real rejected
      (test-error (f32vector-set! v 0 "bad")))

    ;; f64
    (let ((v (f64vector 0.0 -0.0 3.141592653589793 -1e300 1e-320 pos-inf neg-inf nan-val)))
      (test-equal 64 (f64vector-byte-length v))
      (test-assert (< (/ 1.0 (f64vector-ref v 1)) 0.0))
      (test-equal 3.141592653589793 (f64vector-ref v 2))
      (test-equal -1e300 (f64vector-ref v 3))
      (test-assert (and (> (f64vector-ref v 4) 0.0) (< (f64vector-ref v 4) 1e-319)))
      (test-assert (infinite? (f64vector-ref v 5)))
      (test-assert (infinite? (f64vector-ref v 6)))
      (test-assert (nan? (f64vector-ref v 7)))
      (test-error (f64vector-set! v 0 #t)))))

(test-group "bulk-ops-overlap-and-large"
  ;; Length 0 and 1
  (let ((z (make-u32vector 0))
        (one (make-u32vector 1 99)))
    (test-equal 0 (u32vector-length z))
    (test-equal 0 (u32vector-byte-length z))
    (test-equal '() (u32vector->list z))
    (test-equal '(99) (u32vector->list one))
    (test-error (make-u32vector -1)))

  ;; Overlapping copy! (both directions, memmove semantics)
  (let ((v (u16vector 1 2 3 4 5)))
    (u16vector-copy! v 1 v 0 4)
    (test-equal '(1 1 2 3 4) (u16vector->list v))
    (u16vector-copy! v 0 v 2 5)
    (test-equal '(2 3 4 3 4) (u16vector->list v)))

  ;; fill!, append, map, for-each, fold, copy
  (let* ((a (u32vector 1 2 3))
         (b (u32vector-copy a))
         (c (u32vector-append a (u32vector 4 5))))
    (u32vector-fill! b 9 1 3)
    (test-equal '(1 2 3) (u32vector->list a))
    (test-equal '(1 9 9) (u32vector->list b))
    (test-equal '(1 2 3 4 5) (u32vector->list c))
    (test-equal '(2 4 6 8 10) (u32vector->list (u32vector-map (lambda (x) (* x 2)) c)))
    (test-equal 15 (u32vector-fold + 0 c))
    (let ((sum 0))
      (u32vector-for-each (lambda (x) (set! sum (+ sum x))) c)
      (test-equal 15 sum)))

  ;; Large vector (10000 elements)
  (let ((big (make-s32vector 10000 0)))
    (test-equal 10000 (s32vector-length big))
    (test-equal 40000 (s32vector-byte-length big))
    (s32vector-set! big 0 -123456)
    (s32vector-set! big 9999 654321)
    (test-equal -123456 (s32vector-ref big 0))
    (test-equal 654321 (s32vector-ref big 9999))))

(test-group "endian-bridge-and-srfi4"
  (let* ((v (u16vector #x0102 #x0304))
         (bv-be (u16vector->bytevector v 'big))
         (bv-le (u16vector->bytevector v 'little)))
    (test-equal (bytevector #x01 #x02 #x03 #x04) bv-be)
    (test-equal (bytevector #x02 #x01 #x04 #x03) bv-le)
    (test-assert (u16vector=? v (bytevector->u16vector bv-be 0 4 'big)))
    (test-assert (u16vector=? v (bytevector->typed-vector 'u16 bv-le 0 4 'little)))
    ;; Mutation of returned bytevector does not alias typed vector
    (bytevector-u8-set! bv-be 0 #xff)
    (test-equal #x0102 (u16vector-ref v 0))
    ;; Non-multiple byte length raises error
    (test-error (bytevector->u16vector (bytevector 1 2 3)))
    (test-error (bytevector->typed-vector 'u32 (bytevector 1 2 3))))

  ;; SRFI 4 compatibility
  (let ((sv (srfi4:s16vector -10 20)))
    (test-assert (s16vector? sv))
    (test-equal '(-10 20) (srfi4:s16vector->list sv))))

(test-end "npl-typed-vector")
(finish-tests "npl-typed-vector")
