;; (npl data typed-vector) — Homogeneous compact numeric vectors
;; (u8, s8, u16, s16, u32, s32, u64, s64, f32, f64).
;;
;; Storage & GC:
;; - u8vector is unified with R7RS bytevector (u8vector? IS bytevector?).
;; - s8/u16/s16/u32/s32/u64/s64/f32/f64 are backed by a single contiguous,
;;   GC-managed bytevector of size (* element-width length) in native
;;   byte order (little-endian on amd64/arm64).
;;
;; Thread safety:
;; - Typed vectors are mutable; concurrent read-only access is safe,
;;   while concurrent mutation requires external synchronization.
;;
;; Numeric semantics:
;; - Integer vectors store/return exact integers (bignums supported for
;;   u64/s64). Out-of-range or inexact values raise an error.
;; - f32/f64 store IEEE-754 single/double precision floats (preserving
;;   NaN, +/-Inf, -0.0, and subnormals). Equality uses IEEE numeric `=`
;;   (so -0.0 = +0.0 and NaN != NaN).
(define-library (npl data typed-vector)
  (export
    ;; Generic helpers
    typed-vector?
    typed-vector-type
    typed-vector-byte-length
    typed-vector->bytevector
    bytevector->typed-vector

    ;; u8 (unified with R7RS bytevector)
    u8vector? make-u8vector u8vector u8vector-length u8vector-ref u8vector-set!
    u8vector-copy u8vector-copy! u8vector-fill! u8vector-append
    u8vector->list list->u8vector u8vector->vector vector->u8vector
    u8vector=? u8vector-map u8vector-for-each u8vector-fold
    u8vector->bytevector bytevector->u8vector u8vector-byte-length

    ;; s8
    s8vector? make-s8vector s8vector s8vector-length s8vector-ref s8vector-set!
    s8vector-copy s8vector-copy! s8vector-fill! s8vector-append
    s8vector->list list->s8vector s8vector->vector vector->s8vector
    s8vector=? s8vector-map s8vector-for-each s8vector-fold
    s8vector->bytevector bytevector->s8vector s8vector-byte-length

    ;; u16
    u16vector? make-u16vector u16vector u16vector-length u16vector-ref u16vector-set!
    u16vector-copy u16vector-copy! u16vector-fill! u16vector-append
    u16vector->list list->u16vector u16vector->vector vector->u16vector
    u16vector=? u16vector-map u16vector-for-each u16vector-fold
    u16vector->bytevector bytevector->u16vector u16vector-byte-length

    ;; s16
    s16vector? make-s16vector s16vector s16vector-length s16vector-ref s16vector-set!
    s16vector-copy s16vector-copy! s16vector-fill! s16vector-append
    s16vector->list list->s16vector s16vector->vector vector->s16vector
    s16vector=? s16vector-map s16vector-for-each s16vector-fold
    s16vector->bytevector bytevector->s16vector s16vector-byte-length

    ;; u32
    u32vector? make-u32vector u32vector u32vector-length u32vector-ref u32vector-set!
    u32vector-copy u32vector-copy! u32vector-fill! u32vector-append
    u32vector->list list->u32vector u32vector->vector vector->u32vector
    u32vector=? u32vector-map u32vector-for-each u32vector-fold
    u32vector->bytevector bytevector->u32vector u32vector-byte-length

    ;; s32
    s32vector? make-s32vector s32vector s32vector-length s32vector-ref s32vector-set!
    s32vector-copy s32vector-copy! s32vector-fill! s32vector-append
    s32vector->list list->s32vector s32vector->vector vector->s32vector
    s32vector=? s32vector-map s32vector-for-each s32vector-fold
    s32vector->bytevector bytevector->s32vector s32vector-byte-length

    ;; u64
    u64vector? make-u64vector u64vector u64vector-length u64vector-ref u64vector-set!
    u64vector-copy u64vector-copy! u64vector-fill! u64vector-append
    u64vector->list list->u64vector u64vector->vector vector->u64vector
    u64vector=? u64vector-map u64vector-for-each u64vector-fold
    u64vector->bytevector bytevector->u64vector u64vector-byte-length

    ;; s64
    s64vector? make-s64vector s64vector s64vector-length s64vector-ref s64vector-set!
    s64vector-copy s64vector-copy! s64vector-fill! s64vector-append
    s64vector->list list->s64vector s64vector->vector vector->s64vector
    s64vector=? s64vector-map s64vector-for-each s64vector-fold
    s64vector->bytevector bytevector->s64vector s64vector-byte-length

    ;; f32
    f32vector? make-f32vector f32vector f32vector-length f32vector-ref f32vector-set!
    f32vector-copy f32vector-copy! f32vector-fill! f32vector-append
    f32vector->list list->f32vector f32vector->vector vector->f32vector
    f32vector=? f32vector-map f32vector-for-each f32vector-fold
    f32vector->bytevector bytevector->f32vector f32vector-byte-length

    ;; f64
    f64vector? make-f64vector f64vector f64vector-length f64vector-ref f64vector-set!
    f64vector-copy f64vector-copy! f64vector-fill! f64vector-append
    f64vector->list list->f64vector f64vector->vector vector->f64vector
    f64vector=? f64vector-map f64vector-for-each f64vector-fold
    f64vector->bytevector bytevector->f64vector f64vector-byte-length)

  (import (scheme base)
          (scheme case-lambda)
          (scheme inexact)
          (npl binary))

  (begin
    ;; Host native byte order (little-endian on amd64 / arm64)
    (define *native-endian* 'little)

    (define (resolve-endian e)
      (cond
        ((eq? e 'native) *native-endian*)
        ((or (eq? e 'little) (eq? e 'big)) e)
        (else (error "typed-vector: invalid endianness (expected 'native, 'big, or 'little)" e))))

    (define (check-length who n)
      (unless (and (exact-integer? n) (>= n 0))
        (error (string-append who ": length must be a non-negative exact integer") n)))

    (define (check-index who idx len)
      (unless (and (exact-integer? idx) (>= idx 0) (< idx len))
        (error (string-append who ": index out of range") idx len)))

    (define (check-slice who len start end)
      (unless (and (exact-integer? start) (exact-integer? end)
                   (>= start 0) (<= start end) (<= end len))
        (error (string-append who ": invalid slice bounds") start end len)))

    (define (check-exact-int-range who val lo hi)
      (unless (and (exact-integer? val) (>= val lo) (<= val hi))
        (error (string-append who ": value out of range") val lo hi)))

    (define (check-real who val)
      (unless (real? val)
        (error (string-append who ": expected real number") val))
      (if (inexact? val) val (inexact val)))

    ;; Copy bytevector with optional element-wise byte-swap
    (define (copy-bv-with-endian src start byte-len width endian)
      (let* ((eff (resolve-endian endian))
             (out (make-bytevector byte-len 0)))
        (if (or (= width 1) (eq? eff *native-endian*))
            (bytevector-copy! out 0 src start (+ start byte-len))
            (let loop ((off 0))
              (when (< off byte-len)
                (let inner ((j 0))
                  (when (< j width)
                    (bytevector-u8-set! out (+ off j)
                      (bytevector-u8-ref src (+ start off (- width 1 j))))
                    (inner (+ j 1))))
                (loop (+ off width)))))
        out))

    ;; ---- IEEE-754 f32 & f64 exact bit-level codecs ----
    (define (neg-zero? x)
      (and (= x 0.0) (< (/ 1.0 x) 0.0)))

    (define (round-to-even-exact x)
      ;; x >= 0 finite inexact -> exact integer rounded to nearest-even
      (let* ((f (floor x))
             (diff (- x f))
             (fi (exact f)))
        (cond
          ((< diff 0.5) fi)
          ((> diff 0.5) (+ fi 1))
          ((even? fi) fi)
          (else (+ fi 1)))))

    (define (pow2-scale x k)
      ;; Exact multiplication by 2^k without intermediate overflow/underflow
      (cond
        ((> k 512) (pow2-scale (* x (expt 2.0 512)) (- k 512)))
        ((< k -512) (pow2-scale (* x (expt 2.0 -512)) (+ k 512)))
        (else (* x (expt 2.0 k)))))

    (define (find-binary-exp ax)
      ;; ax > 0 finite -> exact integer e such that 2^e <= ax < 2^(e+1)
      (let ((e (exact (floor (/ (log ax) (log 2.0))))))
        (let loop ((e e))
          (let ((m (pow2-scale ax (- e))))
            (cond
              ((< m 1.0) (loop (- e 1)))
              ((>= m 2.0) (loop (+ e 1)))
              (else e))))))

    (define (f32->u32 x)
      (cond
        ((nan? x) #x7fc00000)
        ((infinite? x) (if (< x 0.0) #xff800000 #x7f800000))
        ((= x 0.0) (if (neg-zero? x) #x80000000 0))
        (else
          (let* ((sign (if (< x 0.0) #x80000000 0))
                 (ax (abs x))
                 (e (find-binary-exp ax)))
            (cond
              ((> e 127) (+ sign #x7f800000))
              ((< e -126)
               ;; Subnormal
               (let ((mant (round-to-even-exact (pow2-scale ax 149))))
                 (if (>= mant 8388608)
                     (+ sign #x00800000) ; rounds up to smallest normal
                     (+ sign mant))))
              (else
                (let* ((m (pow2-scale ax (- e)))
                       (mant (round-to-even-exact (* (- m 1.0) 8388608.0))))
                  (if (>= mant 8388608)
                      (let ((e2 (+ e 1)))
                        (if (> e2 127)
                            (+ sign #x7f800000)
                            (+ sign (* (+ e2 127) 8388608))))
                      (+ sign (* (+ e 127) 8388608) mant)))))))))

    (define (u32->f32 u)
      (let* ((sign (quotient u #x80000000))
             (exp (remainder (quotient u 8388608) 256))
             (frac (remainder u 8388608)))
        (cond
          ((= exp 255)
           (if (= frac 0)
               (if (= sign 1) (/ -1.0 0.0) (/ 1.0 0.0))
               (/ 0.0 0.0)))
          ((= exp 0)
           (if (= frac 0)
               (if (= sign 1) -0.0 0.0)
               (let ((v (pow2-scale (inexact frac) -149)))
                 (if (= sign 1) (- v) v))))
          (else
            (let ((v (pow2-scale (+ 1.0 (/ (inexact frac) 8388608.0)) (- exp 127))))
              (if (= sign 1) (- v) v))))))

    (define *2^52* 4503599627370496)
    (define *2^52-inexact* 4503599627370496.0)
    (define *2^63* 9223372036854775808)
    (define *f64-inf-bits* #x7ff0000000000000)
    (define *f64-ninf-bits* #xfff0000000000000)
    (define *f64-nan-bits* #x7ff8000000000000)

    (define (f64->u64 x)
      (cond
        ((nan? x) *f64-nan-bits*)
        ((infinite? x) (if (< x 0.0) *f64-ninf-bits* *f64-inf-bits*))
        ((= x 0.0) (if (neg-zero? x) *2^63* 0))
        (else
          (let* ((sign (if (< x 0.0) *2^63* 0))
                 (ax (abs x))
                 (e (find-binary-exp ax)))
            (cond
              ((> e 1023) (+ sign *f64-inf-bits*))
              ((< e -1022)
               (let ((mant (round-to-even-exact (pow2-scale ax 1074))))
                 (if (>= mant *2^52*)
                     (+ sign *2^52*)
                     (+ sign mant))))
              (else
                (let* ((m (pow2-scale ax (- e)))
                       (mant (round-to-even-exact (* (- m 1.0) *2^52-inexact*))))
                  (if (>= mant *2^52*)
                      (let ((e2 (+ e 1)))
                        (if (> e2 1023)
                            (+ sign *f64-inf-bits*)
                            (+ sign (* (+ e2 1023) *2^52*))))
                      (+ sign (* (+ e 1023) *2^52*) mant)))))))))

    (define (u64->f64 u)
      (let* ((sign (quotient u *2^63*))
             (exp (remainder (quotient u *2^52*) 2048))
             (frac (remainder u *2^52*)))
        (cond
          ((= exp 2047)
           (if (= frac 0)
               (if (= sign 1) (/ -1.0 0.0) (/ 1.0 0.0))
               (/ 0.0 0.0)))
          ((= exp 0)
           (if (= frac 0)
               (if (= sign 1) -0.0 0.0)
               (let ((v (pow2-scale (inexact frac) -1074)))
                 (if (= sign 1) (- v) v))))
          (else
            (let ((v (pow2-scale (+ 1.0 (/ (inexact frac) *2^52-inexact*)) (- exp 1023))))
              (if (= sign 1) (- v) v))))))

    ;; ---- Low-level native-endian element read/write on raw bytevector ----
    (define (bv-s8-ref bv off)
      (let ((u (bytevector-u8-ref bv off)))
        (if (>= u 128) (- u 256) u)))
    (define (bv-s8-set! bv off v)
      (check-exact-int-range "s8vector-set!" v -128 127)
      (bytevector-u8-set! bv off (if (< v 0) (+ v 256) v)))

    (define (bv-u16-ref bv off) (bytevector-u16-ref bv off *native-endian*))
    (define (bv-u16-set! bv off v)
      (check-exact-int-range "u16vector-set!" v 0 65535)
      (bytevector-u16-set! bv off v *native-endian*))

    (define (bv-s16-ref bv off) (bytevector-s16-ref bv off *native-endian*))
    (define (bv-s16-set! bv off v)
      (check-exact-int-range "s16vector-set!" v -32768 32767)
      (bytevector-s16-set! bv off v *native-endian*))

    (define (bv-u32-ref bv off) (bytevector-u32-ref bv off *native-endian*))
    (define (bv-u32-set! bv off v)
      (check-exact-int-range "u32vector-set!" v 0 4294967295)
      (bytevector-u32-set! bv off v *native-endian*))

    (define (bv-s32-ref bv off) (bytevector-s32-ref bv off *native-endian*))
    (define (bv-s32-set! bv off v)
      (check-exact-int-range "s32vector-set!" v -2147483648 2147483647)
      (bytevector-s32-set! bv off v *native-endian*))

    (define (bv-u64-ref bv off) (bytevector-u64-ref bv off *native-endian*))
    (define (bv-u64-set! bv off v)
      (check-exact-int-range "u64vector-set!" v 0 18446744073709551615)
      (bytevector-u64-set! bv off v *native-endian*))

    (define (bv-s64-ref bv off) (bytevector-s64-ref bv off *native-endian*))
    (define (bv-s64-set! bv off v)
      (check-exact-int-range "s64vector-set!" v -9223372036854775808 9223372036854775807)
      (bytevector-s64-set! bv off v *native-endian*))

    (define (bv-f32-ref bv off)
      (u32->f32 (bytevector-u32-ref bv off *native-endian*)))
    (define (bv-f32-set! bv off v)
      (let ((fv (check-real "f32vector-set!" v)))
        (bytevector-u32-set! bv off (f32->u32 fv) *native-endian*)))

    (define (bv-f64-ref bv off)
      (u64->f64 (bytevector-u64-ref bv off *native-endian*)))
    (define (bv-f64-set! bv off v)
      (let ((fv (check-real "f64vector-set!" v)))
        (bytevector-u64-set! bv off (f64->u64 fv) *native-endian*)))

    ;; ---- u8vector (unified with R7RS bytevector) ----
    (define u8vector? bytevector?)

    (define make-u8vector
      (case-lambda
        ((n)
         (check-length "make-u8vector" n)
         (make-bytevector n 0))
        ((n fill)
         (check-length "make-u8vector" n)
         (check-exact-int-range "make-u8vector" fill 0 255)
         (make-bytevector n fill))))

    (define (u8vector . args)
      (let* ((n (length args))
             (bv (make-bytevector n 0)))
        (let loop ((i 0) (xs args))
          (if (null? xs)
              bv
              (begin
                (check-exact-int-range "u8vector" (car xs) 0 255)
                (bytevector-u8-set! bv i (car xs))
                (loop (+ i 1) (cdr xs)))))))

    (define u8vector-length bytevector-length)
    (define u8vector-byte-length bytevector-length)

    (define (u8vector-ref bv i)
      (unless (bytevector? bv) (error "u8vector-ref: expected u8vector" bv))
      (check-index "u8vector-ref" i (bytevector-length bv))
      (bytevector-u8-ref bv i))

    (define (u8vector-set! bv i v)
      (unless (bytevector? bv) (error "u8vector-set!: expected u8vector" bv))
      (check-index "u8vector-set!" i (bytevector-length bv))
      (check-exact-int-range "u8vector-set!" v 0 255)
      (bytevector-u8-set! bv i v))

    (define u8vector-copy
      (case-lambda
        ((bv) (bytevector-copy bv))
        ((bv start) (bytevector-copy bv start))
        ((bv start end) (bytevector-copy bv start end))))

    (define u8vector-copy!
      (case-lambda
        ((to at from) (bytevector-copy! to at from))
        ((to at from start) (bytevector-copy! to at from start))
        ((to at from start end) (bytevector-copy! to at from start end))))

    (define u8vector-fill!
      (case-lambda
        ((bv fill) (u8vector-fill! bv fill 0 (bytevector-length bv)))
        ((bv fill start) (u8vector-fill! bv fill start (bytevector-length bv)))
        ((bv fill start end)
         (unless (bytevector? bv) (error "u8vector-fill!: expected u8vector" bv))
         (check-exact-int-range "u8vector-fill!" fill 0 255)
         (check-slice "u8vector-fill!" (bytevector-length bv) start end)
         (let loop ((i start))
           (when (< i end)
             (bytevector-u8-set! bv i fill)
             (loop (+ i 1)))))))

    (define (u8vector-append . bvs)
      (apply bytevector-append bvs))

    (define (u8vector->list bv)
      (unless (bytevector? bv) (error "u8vector->list: expected u8vector" bv))
      (let loop ((i (- (bytevector-length bv) 1)) (acc '()))
        (if (< i 0) acc (loop (- i 1) (cons (bytevector-u8-ref bv i) acc)))))

    (define (list->u8vector xs)
      (apply u8vector xs))

    (define (u8vector->vector bv)
      (unless (bytevector? bv) (error "u8vector->vector: expected u8vector" bv))
      (let* ((n (bytevector-length bv))
             (v (make-vector n 0)))
        (let loop ((i 0))
          (if (= i n) v
              (begin (vector-set! v i (bytevector-u8-ref bv i))
                     (loop (+ i 1)))))))

    (define (vector->u8vector v)
      (unless (vector? v) (error "vector->u8vector: expected vector" v))
      (let* ((n (vector-length v))
             (bv (make-bytevector n 0)))
        (let loop ((i 0))
          (if (= i n) bv
              (let ((x (vector-ref v i)))
                (check-exact-int-range "vector->u8vector" x 0 255)
                (bytevector-u8-set! bv i x)
                (loop (+ i 1)))))))

    (define (u8vector=? a b)
      (unless (and (bytevector? a) (bytevector? b))
        (error "u8vector=?: expected u8vectors" a b))
      (let ((n (bytevector-length a)))
        (and (= n (bytevector-length b))
             (let loop ((i 0))
               (or (= i n)
                   (and (= (bytevector-u8-ref a i) (bytevector-u8-ref b i))
                        (loop (+ i 1))))))))

    (define (u8vector-map proc bv)
      (unless (bytevector? bv) (error "u8vector-map: expected u8vector" bv))
      (let* ((n (bytevector-length bv))
             (out (make-bytevector n 0)))
        (let loop ((i 0))
          (if (= i n) out
              (let ((v (proc (bytevector-u8-ref bv i))))
                (check-exact-int-range "u8vector-map" v 0 255)
                (bytevector-u8-set! out i v)
                (loop (+ i 1)))))))

    (define (u8vector-for-each proc bv)
      (unless (bytevector? bv) (error "u8vector-for-each: expected u8vector" bv))
      (let ((n (bytevector-length bv)))
        (let loop ((i 0))
          (when (< i n)
            (proc (bytevector-u8-ref bv i))
            (loop (+ i 1))))))

    (define (u8vector-fold kons knil bv)
      (unless (bytevector? bv) (error "u8vector-fold: expected u8vector" bv))
      (let ((n (bytevector-length bv)))
        (let loop ((i 0) (acc knil))
          (if (= i n) acc
              (loop (+ i 1) (kons acc (bytevector-u8-ref bv i)))))))

    (define u8vector->bytevector
      (case-lambda
        ((bv) (u8vector->bytevector bv 'native))
        ((bv endian)
         (unless (bytevector? bv) (error "u8vector->bytevector: expected u8vector" bv))
         (resolve-endian endian)
         (bytevector-copy bv))))

    (define bytevector->u8vector
      (case-lambda
        ((bv) (bytevector-copy bv))
        ((bv start) (bytevector-copy bv start))
        ((bv start end) (bytevector-copy bv start end))
        ((bv start end endian)
         (resolve-endian endian)
         (bytevector-copy bv start end))))

    ;; ---- Macro generating s8/u16/s16/u32/s32/u64/s64/f32/f64 ----
    (define-syntax define-typed-vector
      (syntax-rules ()
        ((_ rtd raw-ctor raw-bv width name-str default-fill bv-ref bv-set!
            pred? make-tv tv-ctor tv-len tv-ref tv-set!
            tv-copy tv-copy! tv-fill! tv-append
            tv->list list->tv tv->vec vec->tv
            tv=? tv-map tv-for-each tv-fold
            tv->bv bv->tv tv-byte-len)
         (begin
           (define-record-type rtd
             (raw-ctor bv)
             pred?
             (bv raw-bv))

           (define (tv-byte-len x)
             (unless (pred? x) (error (string-append name-str "-byte-length: wrong type") x))
             (bytevector-length (raw-bv x)))

           (define (tv-len x)
             (unless (pred? x) (error (string-append name-str "-length: wrong type") x))
             (quotient (bytevector-length (raw-bv x)) width))

           (define make-tv
             (case-lambda
               ((n)
                (check-length (string-append "make-" name-str) n)
                (raw-ctor (make-bytevector (* n width) 0)))
               ((n fill)
                (check-length (string-append "make-" name-str) n)
                (let* ((bv (make-bytevector (* n width) 0))
                       (res (raw-ctor bv)))
                  ;; Validate fill even when n = 0
                  (if (= n 0)
                      (let ((tmp (make-bytevector width 0)))
                        (bv-set! tmp 0 fill))
                      (let loop ((i 0))
                        (when (< i n)
                          (bv-set! bv (* i width) fill)
                          (loop (+ i 1)))))
                  res))))

           (define (tv-ctor . args)
             (let* ((n (length args))
                    (bv (make-bytevector (* n width) 0)))
               (let loop ((i 0) (xs args))
                 (if (null? xs)
                     (raw-ctor bv)
                     (begin
                       (bv-set! bv (* i width) (car xs))
                       (loop (+ i 1) (cdr xs)))))))

           (define (tv-ref x i)
             (unless (pred? x) (error (string-append name-str "-ref: wrong type") x))
             (let ((bv (raw-bv x)))
               (check-index (string-append name-str "-ref") i (quotient (bytevector-length bv) width))
               (bv-ref bv (* i width))))

           (define (tv-set! x i val)
             (unless (pred? x) (error (string-append name-str "-set!: wrong type") x))
             (let ((bv (raw-bv x)))
               (check-index (string-append name-str "-set!") i (quotient (bytevector-length bv) width))
               (bv-set! bv (* i width) val)))

           (define tv-copy
             (case-lambda
               ((x)
                (unless (pred? x) (error (string-append name-str "-copy: wrong type") x))
                (raw-ctor (bytevector-copy (raw-bv x))))
               ((x start)
                (tv-copy x start (tv-len x)))
               ((x start end)
                (unless (pred? x) (error (string-append name-str "-copy: wrong type") x))
                (check-slice (string-append name-str "-copy") (tv-len x) start end)
                (raw-ctor (bytevector-copy (raw-bv x) (* start width) (* end width))))))

           (define tv-copy!
             (case-lambda
               ((to at from)
                (tv-copy! to at from 0 (tv-len from)))
               ((to at from start)
                (tv-copy! to at from start (tv-len from)))
               ((to at from start end)
                (unless (and (pred? to) (pred? from))
                  (error (string-append name-str "-copy!: wrong type") to from))
                (check-slice (string-append name-str "-copy!") (tv-len from) start end)
                (let ((cnt (- end start)))
                  (unless (and (exact-integer? at) (>= at 0) (<= (+ at cnt) (tv-len to)))
                    (error (string-append name-str "-copy!: target index out of range") at cnt (tv-len to)))
                  (bytevector-copy! (raw-bv to) (* at width)
                                    (raw-bv from) (* start width) (* end width))))))

           (define tv-fill!
             (case-lambda
               ((x fill) (tv-fill! x fill 0 (tv-len x)))
               ((x fill start) (tv-fill! x fill start (tv-len x)))
               ((x fill start end)
                (unless (pred? x) (error (string-append name-str "-fill!: wrong type") x))
                (check-slice (string-append name-str "-fill!") (tv-len x) start end)
                (let ((bv (raw-bv x)))
                  (if (= start end)
                      (let ((tmp (make-bytevector width 0)))
                        (bv-set! tmp 0 fill))
                      (let loop ((i start))
                        (when (< i end)
                          (bv-set! bv (* i width) fill)
                          (loop (+ i 1)))))))))

           (define (tv-append . tvs)
             (for-each (lambda (x)
                         (unless (pred? x)
                           (error (string-append name-str "-append: wrong type") x)))
                       tvs)
             (raw-ctor (apply bytevector-append (map raw-bv tvs))))

           (define (tv->list x)
             (unless (pred? x) (error (string-append name-str "->list: wrong type") x))
             (let ((bv (raw-bv x))
                   (n (tv-len x)))
               (let loop ((i (- n 1)) (acc '()))
                 (if (< i 0) acc
                     (loop (- i 1) (cons (bv-ref bv (* i width)) acc))))))

           (define (list->tv xs)
             (apply tv-ctor xs))

           (define (tv->vec x)
             (unless (pred? x) (error (string-append name-str "->vector: wrong type") x))
             (let* ((bv (raw-bv x))
                    (n (tv-len x))
                    (v (make-vector n default-fill)))
               (let loop ((i 0))
                 (if (= i n) v
                     (begin (vector-set! v i (bv-ref bv (* i width)))
                            (loop (+ i 1)))))))

           (define (vec->tv v)
             (unless (vector? v) (error (string-append "vector->" name-str ": expected vector") v))
             (let* ((n (vector-length v))
                    (bv (make-bytevector (* n width) 0)))
               (let loop ((i 0))
                 (if (= i n)
                     (raw-ctor bv)
                     (begin (bv-set! bv (* i width) (vector-ref v i))
                            (loop (+ i 1)))))))

           (define (tv=? a b)
             (unless (and (pred? a) (pred? b))
               (error (string-append name-str "=?: wrong type") a b))
             (let ((na (tv-len a))
                   (nb (tv-len b)))
               (and (= na nb)
                    (let ((ba (raw-bv a))
                          (bb (raw-bv b)))
                      (let loop ((i 0))
                        (or (= i na)
                            (and (= (bv-ref ba (* i width)) (bv-ref bb (* i width)))
                                 (loop (+ i 1)))))))))

           (define (tv-map proc x)
             (unless (pred? x) (error (string-append name-str "-map: wrong type") x))
             (let* ((n (tv-len x))
                    (src (raw-bv x))
                    (out (make-bytevector (* n width) 0)))
               (let loop ((i 0))
                 (if (= i n)
                     (raw-ctor out)
                     (begin
                       (bv-set! out (* i width) (proc (bv-ref src (* i width))))
                       (loop (+ i 1)))))))

           (define (tv-for-each proc x)
             (unless (pred? x) (error (string-append name-str "-for-each: wrong type") x))
             (let ((n (tv-len x))
                   (src (raw-bv x)))
               (let loop ((i 0))
                 (when (< i n)
                   (proc (bv-ref src (* i width)))
                   (loop (+ i 1))))))

           (define (tv-fold kons knil x)
             (unless (pred? x) (error (string-append name-str "-fold: wrong type") x))
             (let ((n (tv-len x))
                   (src (raw-bv x)))
               (let loop ((i 0) (acc knil))
                 (if (= i n) acc
                     (loop (+ i 1) (kons acc (bv-ref src (* i width))))))))

           (define tv->bv
             (case-lambda
               ((x) (tv->bv x 'native))
               ((x endian)
                (unless (pred? x) (error (string-append name-str "->bytevector: wrong type") x))
                (let ((bv (raw-bv x)))
                  (copy-bv-with-endian bv 0 (bytevector-length bv) width endian)))))

           (define bv->tv
             (case-lambda
               ((bv) (bv->tv bv 0 (bytevector-length bv) 'native))
               ((bv start) (bv->tv bv start (bytevector-length bv) 'native))
               ((bv start end) (bv->tv bv start end 'native))
               ((bv start end endian)
                (unless (bytevector? bv)
                  (error (string-append "bytevector->" name-str ": expected bytevector") bv))
                (check-slice (string-append "bytevector->" name-str) (bytevector-length bv) start end)
                (let ((blen (- end start)))
                  (unless (= (remainder blen width) 0)
                    (error (string-append "bytevector->" name-str ": byte length not a multiple of element width")
                           blen width))
                  (raw-ctor (copy-bv-with-endian bv start blen width endian))))))))))

    (define-typed-vector <s8vector> %make-s8 %s8-bv 1 "s8vector" 0 bv-s8-ref bv-s8-set!
      s8vector? make-s8vector s8vector s8vector-length s8vector-ref s8vector-set!
      s8vector-copy s8vector-copy! s8vector-fill! s8vector-append
      s8vector->list list->s8vector s8vector->vector vector->s8vector
      s8vector=? s8vector-map s8vector-for-each s8vector-fold
      s8vector->bytevector bytevector->s8vector s8vector-byte-length)

    (define-typed-vector <u16vector> %make-u16 %u16-bv 2 "u16vector" 0 bv-u16-ref bv-u16-set!
      u16vector? make-u16vector u16vector u16vector-length u16vector-ref u16vector-set!
      u16vector-copy u16vector-copy! u16vector-fill! u16vector-append
      u16vector->list list->u16vector u16vector->vector vector->u16vector
      u16vector=? u16vector-map u16vector-for-each u16vector-fold
      u16vector->bytevector bytevector->u16vector u16vector-byte-length)

    (define-typed-vector <s16vector> %make-s16 %s16-bv 2 "s16vector" 0 bv-s16-ref bv-s16-set!
      s16vector? make-s16vector s16vector s16vector-length s16vector-ref s16vector-set!
      s16vector-copy s16vector-copy! s16vector-fill! s16vector-append
      s16vector->list list->s16vector s16vector->vector vector->s16vector
      s16vector=? s16vector-map s16vector-for-each s16vector-fold
      s16vector->bytevector bytevector->s16vector s16vector-byte-length)

    (define-typed-vector <u32vector> %make-u32 %u32-bv 4 "u32vector" 0 bv-u32-ref bv-u32-set!
      u32vector? make-u32vector u32vector u32vector-length u32vector-ref u32vector-set!
      u32vector-copy u32vector-copy! u32vector-fill! u32vector-append
      u32vector->list list->u32vector u32vector->vector vector->u32vector
      u32vector=? u32vector-map u32vector-for-each u32vector-fold
      u32vector->bytevector bytevector->u32vector u32vector-byte-length)

    (define-typed-vector <s32vector> %make-s32 %s32-bv 4 "s32vector" 0 bv-s32-ref bv-s32-set!
      s32vector? make-s32vector s32vector s32vector-length s32vector-ref s32vector-set!
      s32vector-copy s32vector-copy! s32vector-fill! s32vector-append
      s32vector->list list->s32vector s32vector->vector vector->s32vector
      s32vector=? s32vector-map s32vector-for-each s32vector-fold
      s32vector->bytevector bytevector->s32vector s32vector-byte-length)

    (define-typed-vector <u64vector> %make-u64 %u64-bv 8 "u64vector" 0 bv-u64-ref bv-u64-set!
      u64vector? make-u64vector u64vector u64vector-length u64vector-ref u64vector-set!
      u64vector-copy u64vector-copy! u64vector-fill! u64vector-append
      u64vector->list list->u64vector u64vector->vector vector->u64vector
      u64vector=? u64vector-map u64vector-for-each u64vector-fold
      u64vector->bytevector bytevector->u64vector u64vector-byte-length)

    (define-typed-vector <s64vector> %make-s64 %s64-bv 8 "s64vector" 0 bv-s64-ref bv-s64-set!
      s64vector? make-s64vector s64vector s64vector-length s64vector-ref s64vector-set!
      s64vector-copy s64vector-copy! s64vector-fill! s64vector-append
      s64vector->list list->s64vector s64vector->vector vector->s64vector
      s64vector=? s64vector-map s64vector-for-each s64vector-fold
      s64vector->bytevector bytevector->s64vector s64vector-byte-length)

    (define-typed-vector <f32vector> %make-f32 %f32-bv 4 "f32vector" 0.0 bv-f32-ref bv-f32-set!
      f32vector? make-f32vector f32vector f32vector-length f32vector-ref f32vector-set!
      f32vector-copy f32vector-copy! f32vector-fill! f32vector-append
      f32vector->list list->f32vector f32vector->vector vector->f32vector
      f32vector=? f32vector-map f32vector-for-each f32vector-fold
      f32vector->bytevector bytevector->f32vector f32vector-byte-length)

    (define-typed-vector <f64vector> %make-f64 %f64-bv 8 "f64vector" 0.0 bv-f64-ref bv-f64-set!
      f64vector? make-f64vector f64vector f64vector-length f64vector-ref f64vector-set!
      f64vector-copy f64vector-copy! f64vector-fill! f64vector-append
      f64vector->list list->f64vector f64vector->vector vector->f64vector
      f64vector=? f64vector-map f64vector-for-each f64vector-fold
      f64vector->bytevector bytevector->f64vector f64vector-byte-length)

    ;; ---- Generic typed-vector dispatchers ----
    (define (typed-vector? x)
      (or (bytevector? x)
          (s8vector? x) (u16vector? x) (s16vector? x)
          (u32vector? x) (s32vector? x) (u64vector? x)
          (s64vector? x) (f32vector? x) (f64vector? x)))

    (define (typed-vector-type x)
      (cond
        ((bytevector? x) 'u8)
        ((s8vector? x) 's8)
        ((u16vector? x) 'u16)
        ((s16vector? x) 's16)
        ((u32vector? x) 'u32)
        ((s32vector? x) 's32)
        ((u64vector? x) 'u64)
        ((s64vector? x) 's64)
        ((f32vector? x) 'f32)
        ((f64vector? x) 'f64)
        (else (error "typed-vector-type: not a typed vector" x))))

    (define (typed-vector-byte-length x)
      (cond
        ((bytevector? x) (bytevector-length x))
        ((s8vector? x) (s8vector-byte-length x))
        ((u16vector? x) (u16vector-byte-length x))
        ((s16vector? x) (s16vector-byte-length x))
        ((u32vector? x) (u32vector-byte-length x))
        ((s32vector? x) (s32vector-byte-length x))
        ((u64vector? x) (u64vector-byte-length x))
        ((s64vector? x) (s64vector-byte-length x))
        ((f32vector? x) (f32vector-byte-length x))
        ((f64vector? x) (f64vector-byte-length x))
        (else (error "typed-vector-byte-length: not a typed vector" x))))

    (define typed-vector->bytevector
      (case-lambda
        ((x) (typed-vector->bytevector x 'native))
        ((x endian)
         (cond
           ((bytevector? x) (u8vector->bytevector x endian))
           ((s8vector? x) (s8vector->bytevector x endian))
           ((u16vector? x) (u16vector->bytevector x endian))
           ((s16vector? x) (s16vector->bytevector x endian))
           ((u32vector? x) (u32vector->bytevector x endian))
           ((s32vector? x) (s32vector->bytevector x endian))
           ((u64vector? x) (u64vector->bytevector x endian))
           ((s64vector? x) (s64vector->bytevector x endian))
           ((f32vector? x) (f32vector->bytevector x endian))
           ((f64vector? x) (f64vector->bytevector x endian))
           (else (error "typed-vector->bytevector: not a typed vector" x))))))

    (define bytevector->typed-vector
      (case-lambda
        ((type bv) (bytevector->typed-vector type bv 0 (bytevector-length bv) 'native))
        ((type bv start) (bytevector->typed-vector type bv start (bytevector-length bv) 'native))
        ((type bv start end) (bytevector->typed-vector type bv start end 'native))
        ((type bv start end endian)
         (case type
           ((u8) (bytevector->u8vector bv start end endian))
           ((s8) (bytevector->s8vector bv start end endian))
           ((u16) (bytevector->u16vector bv start end endian))
           ((s16) (bytevector->s16vector bv start end endian))
           ((u32) (bytevector->u32vector bv start end endian))
           ((s32) (bytevector->s32vector bv start end endian))
           ((u64) (bytevector->u64vector bv start end endian))
           ((s64) (bytevector->s64vector bv start end endian))
           ((f32) (bytevector->f32vector bv start end endian))
           ((f64) (bytevector->f64vector bv start end endian))
           (else (error "bytevector->typed-vector: unknown type" type))))))))
