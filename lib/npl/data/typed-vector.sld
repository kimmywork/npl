;; (npl data typed-vector) — Homogeneous compact numeric vectors
;; (u8, s8, u16, s16, u32, s32, u64, s64, f32, f64).
;;
;; Storage & GC:
;; - u8vector is unified with R7RS bytevector (u8vector? IS bytevector?).
;; - s8/u16/s16/u32/s32/u64/s64/f32/f64 are backed by a single contiguous,
;;   GC-managed bytevector of size (* element-width length) in dynamically
;;   detected host native byte order, accessed via the npl_typed_vector
;;   native C99 backend (memcpy type-punning, hardware IEEE-754 float/double).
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
          (npl ffi)
          (npl native))

  (begin
    (native-package "npl_typed_vector"))

  (cond-expand
    (npl-native-linked
     (begin
       (define-c-primitive (%tv-endian (u any)) any "npl_tv_native_endian")
       (define-c-primitive (%tv-ref (bv any) (tid any) (idx any)) any "npl_tv_ref")
       (define-c-primitive (%tv-set! (bv any) (tid any) (idx any) (val any)) any "npl_tv_set")
       (define-c-primitive (%tv-fill! (bv any) (tid any) (val any) (s any) (e any)) any "npl_tv_fill")
       (define-c-primitive (%tv-ecopy! (dst any) (src any) (sb any) (bl any) (w any) (sw any)) any "npl_tv_endian_copy")
       (define (ensure-tv!) #t)))
    (else
     (begin
       (define %tv-loaded? #f)
       (define %tv-endian #f)
       (define %tv-ref #f)
       (define %tv-set! #f)
       (define %tv-fill! #f)
       (define %tv-ecopy! #f)
       (define (ensure-tv!)
         (unless %tv-loaded?
           (let ((path (native-library-path "npl_typed_vector")))
             (unless path (error "npl_typed_vector native library not found"))
             (let ((r (ffi-load-library path)))
               (when (string? r) (error "failed to load npl_typed_vector" r)))
             (set! %tv-endian (ffi-procedure "npl_tv_native_endian" 1))
             (set! %tv-ref (ffi-procedure "npl_tv_ref" 3))
             (set! %tv-set! (ffi-procedure "npl_tv_set" 4))
             (set! %tv-fill! (ffi-procedure "npl_tv_fill" 5))
             (set! %tv-ecopy! (ffi-procedure "npl_tv_endian_copy" 6))
             (set! %tv-loaded? #t)))
         #t))))

  (begin
    (define *native-endian-cached* #f)
    (define (native-endian)
      (or *native-endian-cached*
          (begin
            (ensure-tv!)
            (let ((e (if (= (%tv-endian 0) 0) 'little 'big)))
              (set! *native-endian-cached* e)
              e))))

    (define (resolve-endian e)
      (cond
        ((eq? e 'native) (native-endian))
        ((or (eq? e 'little) (eq? e 'big)) e)
        (else (error "typed-vector: invalid endianness (expected 'native, 'big, or 'little)" e))))

    ;; Cap backing bytevector allocations safely below the 2 GiB output-port hard limit
    ;; so oversized requests raise a catchable error instead of aborting on OOM.
    (define MAX-TYPED-VECTOR-BYTES 1073741824)

    (define (check-length who n width)
      (unless (and (exact-integer? n) (>= n 0))
        (error (string-append who ": length must be a non-negative exact integer") n))
      (when (> (* n width) MAX-TYPED-VECTOR-BYTES)
        (error (string-append who ": requested byte size exceeds maximum supported limit")
               n (* n width) MAX-TYPED-VECTOR-BYTES)))

    (define (tv-check-index who idx len)
      (unless (and (exact-integer? idx) (>= idx 0) (< idx len))
        (error (string-append who ": index out of range") idx len)))

    (define (tv-check-slice who len start end)
      (unless (and (exact-integer? start) (exact-integer? end)
                   (>= start 0) (<= start end) (<= end len))
        (error (string-append who ": invalid slice bounds") start end len)))

    (define (check-u8 who val)
      (unless (and (exact-integer? val) (>= val 0) (<= val 255))
        (error (string-append who ": value out of range 0..255") val)))

    (define (copy-bv-with-endian src start byte-len width endian)
      (ensure-tv!)
      (let* ((eff (resolve-endian endian))
             (swap (if (or (= width 1) (eq? eff (native-endian))) 0 1))
             (out (make-bytevector byte-len 0)))
        (%tv-ecopy! out src start byte-len width swap)
        out))

    ;; ---- u8vector (unified with R7RS bytevector) ----
    (define u8vector? bytevector?)

    (define make-u8vector
      (case-lambda
        ((n)
         (check-length "make-u8vector" n 1)
         (make-bytevector n 0))
        ((n fill)
         (check-length "make-u8vector" n 1)
         (check-u8 "make-u8vector" fill)
         (make-bytevector n fill))))

    (define (u8vector . args)
      (let* ((n (length args))
             (bv (make-bytevector n 0)))
        (let loop ((i 0) (xs args))
          (if (null? xs)
              bv
              (begin
                (check-u8 "u8vector" (car xs))
                (bytevector-u8-set! bv i (car xs))
                (loop (+ i 1) (cdr xs)))))))

    (define u8vector-length bytevector-length)
    (define u8vector-byte-length bytevector-length)

    (define (u8vector-ref bv i)
      (unless (bytevector? bv) (error "u8vector-ref: expected u8vector" bv))
      (tv-check-index "u8vector-ref" i (bytevector-length bv))
      (bytevector-u8-ref bv i))

    (define (u8vector-set! bv i v)
      (unless (bytevector? bv) (error "u8vector-set!: expected u8vector" bv))
      (tv-check-index "u8vector-set!" i (bytevector-length bv))
      (check-u8 "u8vector-set!" v)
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
         (check-u8 "u8vector-fill!" fill)
         (tv-check-slice "u8vector-fill!" (bytevector-length bv) start end)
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
                (check-u8 "vector->u8vector" x)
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
                (check-u8 "u8vector-map" v)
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

    ;; ---- Macro generating s8/u16/s16/u32/s32/u64/s64/f32/f64 backed by npl_typed_vector ----
    (define-syntax define-typed-vector
      (syntax-rules ()
        ((_ rtd raw-ctor raw-bv tid width name-str default-fill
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
                (check-length (string-append "make-" name-str) n width)
                (ensure-tv!)
                (raw-ctor (make-bytevector (* n width) 0)))
               ((n fill)
                (check-length (string-append "make-" name-str) n width)
                (ensure-tv!)
                (let ((bv (make-bytevector (* n width) 0)))
                  (%tv-fill! bv tid fill 0 n)
                  (raw-ctor bv)))))

           (define (tv-ctor . args)
             (let ((n (length args)))
               (check-length name-str n width)
               (ensure-tv!)
               (let ((bv (make-bytevector (* n width) 0)))
               (let loop ((i 0) (xs args))
                 (if (null? xs)
                     (raw-ctor bv)
                     (begin
                       (%tv-set! bv tid i (car xs))
                       (loop (+ i 1) (cdr xs))))))))

           (define (tv-ref x i)
             (unless (pred? x) (error (string-append name-str "-ref: wrong type") x))
             (ensure-tv!)
             (%tv-ref (raw-bv x) tid i))

           (define (tv-set! x i val)
             (unless (pred? x) (error (string-append name-str "-set!: wrong type") x))
             (ensure-tv!)
             (%tv-set! (raw-bv x) tid i val))

           (define tv-copy
             (case-lambda
               ((x)
                (unless (pred? x) (error (string-append name-str "-copy: wrong type") x))
                (raw-ctor (bytevector-copy (raw-bv x))))
               ((x start)
                (tv-copy x start (tv-len x)))
               ((x start end)
                (unless (pred? x) (error (string-append name-str "-copy: wrong type") x))
                (tv-check-slice (string-append name-str "-copy") (tv-len x) start end)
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
                (tv-check-slice (string-append name-str "-copy!") (tv-len from) start end)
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
                (ensure-tv!)
                (%tv-fill! (raw-bv x) tid fill start end))))

           (define (tv-append . tvs)
             (for-each (lambda (x)
                         (unless (pred? x)
                           (error (string-append name-str "-append: wrong type") x)))
                       tvs)
             (raw-ctor (apply bytevector-append (map raw-bv tvs))))

           (define (tv->list x)
             (unless (pred? x) (error (string-append name-str "->list: wrong type") x))
             (ensure-tv!)
             (let ((bv (raw-bv x))
                   (n (tv-len x)))
               (let loop ((i (- n 1)) (acc '()))
                 (if (< i 0) acc
                     (loop (- i 1) (cons (%tv-ref bv tid i) acc))))))

           (define (list->tv xs)
             (apply tv-ctor xs))

           (define (tv->vec x)
             (unless (pred? x) (error (string-append name-str "->vector: wrong type") x))
             (ensure-tv!)
             (let* ((bv (raw-bv x))
                    (n (tv-len x))
                    (v (make-vector n default-fill)))
               (let loop ((i 0))
                 (if (= i n) v
                     (begin (vector-set! v i (%tv-ref bv tid i))
                            (loop (+ i 1)))))))

           (define (vec->tv v)
             (unless (vector? v) (error (string-append "vector->" name-str ": expected vector") v))
             (ensure-tv!)
             (let* ((n (vector-length v))
                    (bv (make-bytevector (* n width) 0)))
               (let loop ((i 0))
                 (if (= i n)
                     (raw-ctor bv)
                     (begin (%tv-set! bv tid i (vector-ref v i))
                            (loop (+ i 1)))))))

           (define (tv=? a b)
             (unless (and (pred? a) (pred? b))
               (error (string-append name-str "=?: wrong type") a b))
             (ensure-tv!)
             (let ((na (tv-len a))
                   (nb (tv-len b)))
               (and (= na nb)
                    (let ((ba (raw-bv a))
                          (bb (raw-bv b)))
                      (let loop ((i 0))
                        (or (= i na)
                            (and (= (%tv-ref ba tid i) (%tv-ref bb tid i))
                                 (loop (+ i 1)))))))))

           (define (tv-map proc x)
             (unless (pred? x) (error (string-append name-str "-map: wrong type") x))
             (ensure-tv!)
             (let* ((n (tv-len x))
                    (src (raw-bv x))
                    (out (make-bytevector (* n width) 0)))
               (let loop ((i 0))
                 (if (= i n)
                     (raw-ctor out)
                     (begin
                       (%tv-set! out tid i (proc (%tv-ref src tid i)))
                       (loop (+ i 1)))))))

           (define (tv-for-each proc x)
             (unless (pred? x) (error (string-append name-str "-for-each: wrong type") x))
             (ensure-tv!)
             (let ((n (tv-len x))
                   (src (raw-bv x)))
               (let loop ((i 0))
                 (when (< i n)
                   (proc (%tv-ref src tid i))
                   (loop (+ i 1))))))

           (define (tv-fold kons knil x)
             (unless (pred? x) (error (string-append name-str "-fold: wrong type") x))
             (ensure-tv!)
             (let ((n (tv-len x))
                   (src (raw-bv x)))
               (let loop ((i 0) (acc knil))
                 (if (= i n) acc
                     (loop (+ i 1) (kons acc (%tv-ref src tid i)))))))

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
                (tv-check-slice (string-append "bytevector->" name-str) (bytevector-length bv) start end)
                (let ((blen (- end start)))
                  (unless (= (remainder blen width) 0)
                    (error (string-append "bytevector->" name-str ": byte length not a multiple of element width")
                           blen width))
                  (raw-ctor (copy-bv-with-endian bv start blen width endian))))))))))

    (define-typed-vector <s8vector> %make-s8 %s8-bv 1 1 "s8vector" 0
      s8vector? make-s8vector s8vector s8vector-length s8vector-ref s8vector-set!
      s8vector-copy s8vector-copy! s8vector-fill! s8vector-append
      s8vector->list list->s8vector s8vector->vector vector->s8vector
      s8vector=? s8vector-map s8vector-for-each s8vector-fold
      s8vector->bytevector bytevector->s8vector s8vector-byte-length)

    (define-typed-vector <u16vector> %make-u16 %u16-bv 2 2 "u16vector" 0
      u16vector? make-u16vector u16vector u16vector-length u16vector-ref u16vector-set!
      u16vector-copy u16vector-copy! u16vector-fill! u16vector-append
      u16vector->list list->u16vector u16vector->vector vector->u16vector
      u16vector=? u16vector-map u16vector-for-each u16vector-fold
      u16vector->bytevector bytevector->u16vector u16vector-byte-length)

    (define-typed-vector <s16vector> %make-s16 %s16-bv 3 2 "s16vector" 0
      s16vector? make-s16vector s16vector s16vector-length s16vector-ref s16vector-set!
      s16vector-copy s16vector-copy! s16vector-fill! s16vector-append
      s16vector->list list->s16vector s16vector->vector vector->s16vector
      s16vector=? s16vector-map s16vector-for-each s16vector-fold
      s16vector->bytevector bytevector->s16vector s16vector-byte-length)

    (define-typed-vector <u32vector> %make-u32 %u32-bv 4 4 "u32vector" 0
      u32vector? make-u32vector u32vector u32vector-length u32vector-ref u32vector-set!
      u32vector-copy u32vector-copy! u32vector-fill! u32vector-append
      u32vector->list list->u32vector u32vector->vector vector->u32vector
      u32vector=? u32vector-map u32vector-for-each u32vector-fold
      u32vector->bytevector bytevector->u32vector u32vector-byte-length)

    (define-typed-vector <s32vector> %make-s32 %s32-bv 5 4 "s32vector" 0
      s32vector? make-s32vector s32vector s32vector-length s32vector-ref s32vector-set!
      s32vector-copy s32vector-copy! s32vector-fill! s32vector-append
      s32vector->list list->s32vector s32vector->vector vector->s32vector
      s32vector=? s32vector-map s32vector-for-each s32vector-fold
      s32vector->bytevector bytevector->s32vector s32vector-byte-length)

    (define-typed-vector <u64vector> %make-u64 %u64-bv 6 8 "u64vector" 0
      u64vector? make-u64vector u64vector u64vector-length u64vector-ref u64vector-set!
      u64vector-copy u64vector-copy! u64vector-fill! u64vector-append
      u64vector->list list->u64vector u64vector->vector vector->u64vector
      u64vector=? u64vector-map u64vector-for-each u64vector-fold
      u64vector->bytevector bytevector->u64vector u64vector-byte-length)

    (define-typed-vector <s64vector> %make-s64 %s64-bv 7 8 "s64vector" 0
      s64vector? make-s64vector s64vector s64vector-length s64vector-ref s64vector-set!
      s64vector-copy s64vector-copy! s64vector-fill! s64vector-append
      s64vector->list list->s64vector s64vector->vector vector->s64vector
      s64vector=? s64vector-map s64vector-for-each s64vector-fold
      s64vector->bytevector bytevector->s64vector s64vector-byte-length)

    (define-typed-vector <f32vector> %make-f32 %f32-bv 8 4 "f32vector" 0.0
      f32vector? make-f32vector f32vector f32vector-length f32vector-ref f32vector-set!
      f32vector-copy f32vector-copy! f32vector-fill! f32vector-append
      f32vector->list list->f32vector f32vector->vector vector->f32vector
      f32vector=? f32vector-map f32vector-for-each f32vector-fold
      f32vector->bytevector bytevector->f32vector f32vector-byte-length)

    (define-typed-vector <f64vector> %make-f64 %f64-bv 9 8 "f64vector" 0.0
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
