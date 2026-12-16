;; Unit tests for (npl alloc arena) — unmanaged bump arena & slab pool allocators.
(import (scheme base)
        (scheme inexact)
        (npl alloc arena)
        (npl test))

(test-begin "npl-arena")

;; ---- 1. Arena construction & optional arities ----

(test-assert "arena-default-arities"
  (let ((a0 (make-arena))
        (a1 (make-arena 64))
        (a2 (make-arena 64 #f)))
    (let ((ok (and (arena? a0) (arena-alive? a0) (>= (arena-capacity a0) 4096) (= 0 (arena-used a0))
                   (arena? a1) (arena-alive? a1) (>= (arena-capacity a1) 64)   (= 0 (arena-used a1))
                   (arena? a2) (arena-alive? a2) (= (arena-capacity a2) 64)    (= 0 (arena-used a2))
                   (not (arena? "not-an-arena"))
                   (not (arena-slice? a0)))))
      (arena-destroy! a0)
      (arena-destroy! a1)
      (arena-destroy! a2)
      ok)))

(test-error "make-arena-capacity-too-small" (make-arena 15))
(test-error "make-arena-negative-capacity" (make-arena -64))
(test-error "make-arena-non-integer-capacity" (make-arena "64"))
(test-error "arena-destroy-non-arena" (arena-destroy! "nope"))
(test-error "arena-alloc-non-arena" (arena-alloc "nope" 8))
(test-error "arena-slice-address-non-slice" (arena-slice-address "nope"))

;; ---- 2. Alignment (all powers of 2 up to 4096), zero-init, and invalid args ----

(test-assert "arena-alignments-and-zero-init"
  (with-arena 64
    (lambda (a)
      (let loop ((aligns '(1 2 4 8 16 32 64 128 256 512 1024 2048 4096)))
        (if (null? aligns)
            #t
            (let* ((al (car aligns))
                   (s (arena-alloc a 17 al)))
              (and (arena-slice? s)
                   (= 17 (arena-slice-size s))
                   (arena-slice-pointer s)
                   (= 0 (modulo (arena-slice-address s) al))
                   ;; Newly allocated memory must be zero-initialized
                   (equal? (make-bytevector 17 0) (arena-copy-out s 0 17))
                   (loop (cdr aligns)))))))))

(test-assert "arena-default-align-and-zero-size-slice"
  (with-arena 64
    (lambda (a)
      (let* ((s-def (arena-alloc a 16))
             (s0 (arena-alloc a 0 1)))
        (and (= 0 (modulo (arena-slice-address s-def) 8))
             (arena-slice? s0)
             (= 0 (arena-slice-size s0))
             (= 0 (arena-copy-in! s0 0 #u8()))
             (equal? #u8() (arena-copy-out s0 0 0))
             (test-raises? (lambda () (arena-u8-ref s0 0)))
             (test-raises? (lambda () (arena-copy-out s0 0 1))))))))

(test-assert "arena-alloc-invalid-args"
  (with-arena 64
    (lambda (a)
      (and (test-raises? (lambda () (arena-alloc a -1 8)))
           (test-raises? (lambda () (arena-alloc a 8 0)))
           (test-raises? (lambda () (arena-alloc a 8 3)))
           (test-raises? (lambda () (arena-alloc a 8 6)))
           (test-raises? (lambda () (arena-alloc a 8 8192)))))))

;; ---- 3. Typed accessors: extreme values, unaligned offsets, and bounds checking ----

(test-assert "arena-typed-accessors-extremes"
  (with-arena 256
    (lambda (a)
      (let ((s (arena-alloc a 64 16))
            (i32-min -2147483648)
            (i32-max  2147483647)
            (i64-min -9223372036854775808)
            (i64-max  9223372036854775807))
        (arena-u8-set! s 0 0)
        (arena-u8-set! s 1 255)
        ;; Unaligned i32 at offset 3 (uses memcpy in C)
        (arena-i32-set! s 3 i32-min)
        (arena-i32-set! s 8 i32-max)
        (arena-i64-set! s 16 i64-min)
        (arena-i64-set! s 24 i64-max)
        (arena-f64-set! s 32 3.141592653589793)
        (arena-f64-set! s 40 -1e200)
        (arena-f64-set! s 48 +inf.0)
        (arena-f64-set! s 56 +nan.0)
        (and (= 0 (arena-u8-ref s 0))
             (= 255 (arena-u8-ref s 1))
             (= i32-min (arena-i32-ref s 3))
             (= i32-max (arena-i32-ref s 8))
             (= i64-min (arena-i64-ref s 16))
             (= i64-max (arena-i64-ref s 24))
             (< (abs (- (arena-f64-ref s 32) 3.141592653589793)) 1e-12)
             (= -1e200 (arena-f64-ref s 40))
             (= +inf.0 (arena-f64-ref s 48))
             (nan? (arena-f64-ref s 56)))))))

(test-assert "arena-typed-accessors-bounds-and-range-errors"
  (with-arena 64
    (lambda (a)
      (let ((s (arena-alloc a 16 8)))
        (and ;; u8 value range and offset bounds
             (test-raises? (lambda () (arena-u8-set! s 0 -1)))
             (test-raises? (lambda () (arena-u8-set! s 0 256)))
             (test-raises? (lambda () (arena-u8-ref s -1)))
             (test-raises? (lambda () (arena-u8-ref s 16)))
             ;; i32 range and partial-overlap OOB (off=13 needs bytes 13..16)
             (test-raises? (lambda () (arena-i32-set! s 0 2147483648)))
             (test-raises? (lambda () (arena-i32-set! s 0 -2147483649)))
             (test-raises? (lambda () (arena-i32-ref s 13)))
             (test-raises? (lambda () (arena-i32-set! s 13 1)))
             ;; i64 & f64 partial-overlap OOB (off=9 needs bytes 9..16)
             (test-raises? (lambda () (arena-i64-ref s 9)))
             (test-raises? (lambda () (arena-i64-set! s 9 1)))
             (test-raises? (lambda () (arena-f64-ref s 9)))
             (test-raises? (lambda () (arena-f64-set! s 9 1.0)))
             ;; copy-in! & copy-out bounds and type checks
             (= 5 (arena-copy-in! s 11 #u8(1 2 3 4 5)))
             (equal? #u8(1 2 3 4 5) (arena-copy-out s 11 5))
             (test-raises? (lambda () (arena-copy-in! s 12 #u8(1 2 3 4 5))))
             (test-raises? (lambda () (arena-copy-in! s 0 "not-bv")))
             (test-raises? (lambda () (arena-copy-out s 12 5)))
             (test-raises? (lambda () (arena-copy-out s 0 -1))))))))

;; ---- 4. Multi-chunk growth, nested marks, cross-chunk rewind & UAF guards ----

(test-assert "arena-multi-chunk-nested-marks-and-rewind"
  (with-arena 64
    (lambda (a)
      (let* ((s1 (arena-alloc a 24 8))
             (m1 (arena-mark a))
             (used1 (arena-used a))
             (cap1 (arena-capacity a))
             ;; Force chunk 2
             (s2 (arena-alloc a 128 8))
             (m2 (arena-mark a))
             (used2 (arena-used a))
             (cap2 (arena-capacity a))
             ;; Force chunk 3
             (s3 (arena-alloc a 256 8))
             (cap3 (arena-capacity a)))
        (arena-u8-set! s2 0 77)
        (arena-u8-set! s3 0 88)
        ;; Rewind to m2: drops chunk 3, restores used2 & cap2
        (arena-rewind! a m2)
        (let ((after-m2 (and (= used2 (arena-used a))
                             (= cap2 (arena-capacity a))
                             (> cap3 cap2)
                             ;; s3 is stale
                             (test-raises? (lambda () (arena-u8-ref s3 0))))))
          ;; Rewind to m1: drops chunk 2, restores used1 & cap1
          (arena-rewind! a m1)
          (let ((after-m1 (and (= used1 (arena-used a))
                               (= cap1 (arena-capacity a))
                               ;; m2 is now invalidated (chunk 2 was freed)
                               (test-raises? (lambda () (arena-rewind! a m2)))
                               ;; s1 & s2 are both stale due to epoch bump
                               (test-raises? (lambda () (arena-u8-ref s1 0)))
                               (test-raises? (lambda () (arena-u8-ref s2 0))))))
            ;; Re-allocating after rewind gives clean zeroed memory
            (let ((s-fresh (arena-alloc a 16 8)))
              (and after-m2 after-m1
                   (equal? (make-bytevector 16 0) (arena-copy-out s-fresh 0 16))))))))))

(test-assert "arena-foreign-and-malformed-mark-rejected-without-mutation"
  (with-arena 64
    (lambda (a1)
      (with-arena 64
        (lambda (a2)
          (let* ((s (arena-alloc a1 32 8))
                 (m2 (arena-mark a2))
                 (used-before (arena-used a1)))
            (arena-i32-set! s 0 12345)
            (and (test-raises? (lambda () (arena-rewind! a1 m2)))
                 (test-raises? (lambda () (arena-rewind! a1 'bad-mark)))
                 (test-raises? (lambda () (arena-rewind! a1 #(1 2))))
                 ;; Arena a1 and its slice remain intact
                 (= used-before (arena-used a1))
                 (= 12345 (arena-i32-ref s 0)))))))))

(test-assert "arena-reset-and-destroy-uaf-guards"
  (let* ((a (make-arena 64 #t))
         (s (arena-alloc a 16 8)))
    (arena-i64-set! s 0 999)
    (arena-reset! a)
    (let* ((reset-used (= 0 (arena-used a)))
           (uaf-after-reset
             (and (test-raises? (lambda () (arena-u8-ref s 0)))
                  (test-raises? (lambda () (arena-u8-set! s 0 1)))
                  (test-raises? (lambda () (arena-i32-ref s 0)))
                  (test-raises? (lambda () (arena-i64-ref s 0)))
                  (test-raises? (lambda () (arena-f64-ref s 0)))
                  (test-raises? (lambda () (arena-copy-in! s 0 #u8(1))))
                  (test-raises? (lambda () (arena-copy-out s 0 1)))))
           (s2 (arena-alloc a 16 8))
           ;; Reset zeroed the backing buffer
           (zeroed (equal? (make-bytevector 16 0) (arena-copy-out s2 0 16))))
      (arena-destroy! a)
      ;; Double destroy is idempotent
      (arena-destroy! a)
      (and reset-used
           uaf-after-reset
           zeroed
           (not (arena-alive? a))
           (test-raises? (lambda () (arena-alloc a 8 8)))
           (test-raises? (lambda () (arena-mark a)))
           (test-raises? (lambda () (arena-reset! a)))
           (test-raises? (lambda () (arena-used a)))
           (test-raises? (lambda () (arena-capacity a)))
           (test-raises? (lambda () (arena-u8-ref s2 0)))))))

;; ---- 5. Fixed-size (non-growable) arena ----

(test-assert "fixed-arena-overflow-and-reset-reuse"
  (let ((fixed (make-arena 64 #f)))
    (let* ((s1 (arena-alloc fixed 48 8))
           (s2 (arena-alloc fixed 48 8))
           (ok1 (and (arena-slice? s1) (not s2))))
      (arena-reset! fixed)
      (let ((s3 (arena-alloc fixed 48 8)))
        (arena-destroy! fixed)
        (and ok1 (arena-slice? s3))))))

;; ---- 6. Scoped with-arena & exception safety ----

(test-assert "with-arena-default-and-exception-cleanup"
  (let ((captured #f)
        (seen-alive #f))
    (let ((caught
            (test-raises?
              (lambda ()
                (with-arena
                  (lambda (a)
                    (set! captured a)
                    (set! seen-alive (arena-alive? a))
                    (arena-alloc a 16)
                    (error 'boom "forced")))))))
      (and caught seen-alive (arena? captured) (not (arena-alive? captured))))))

;; ---- 7. Slab pool: block-size rounding, multi-byte bitmap, reuse, UAF & foreign free ----

(test-error "make-pool-zero-block" (make-pool 0 4))
(test-error "make-pool-zero-cap" (make-pool 16 0))
(test-error "pool-destroy-non-pool" (pool-destroy! "nope"))

(test-assert "pool-block-size-rounding-and-multi-byte-bitmap"
  (with-pool 1 20
    (lambda (p)
      (let* ((bsize (pool-block-size p))
             ;; Allocate all 20 slots (spans 3 bitmap bytes: indices 0..19)
             (slots (let loop ((i 0) (acc '()))
                      (if (= i 20)
                          (reverse acc)
                          (let ((s (pool-alloc p)))
                            (arena-u8-set! s 0 (+ i 1))
                            (loop (+ i 1) (cons s acc))))))
             (full-none (not (pool-alloc p)))
             (used20 (= 20 (pool-used p)))
             ;; Free slots at indices 0, 7, 8, 15, 19 (across bitmap byte boundaries)
             (s0 (list-ref slots 0))
             (s7 (list-ref slots 7))
             (s8 (list-ref slots 8))
             (s15 (list-ref slots 15))
             (s19 (list-ref slots 19)))
        (for-each (lambda (s) (pool-free! p s)) (list s0 s7 s8 s15 s19))
        (let ((used15 (= 15 (pool-used p)))
              ;; Double-free & UAF rejected on freed slots
              (dbl-err (test-raises? (lambda () (pool-free! p s8))))
              (uaf-err (test-raises? (lambda () (arena-u8-ref s8 0))))
              ;; Re-allocating 5 slots returns zeroed memory (no stale bytes)
              (reused-zeroed
                (let loop ((k 0))
                  (if (= k 5)
                      #t
                      (let ((r (pool-alloc p)))
                        (and (arena-slice? r)
                             (= 0 (arena-u8-ref r 0))
                             (loop (+ k 1))))))))
          (and (pool? p)
               (pool-alive? p)
               (>= bsize 8)
               (= 20 (pool-capacity p))
               full-none used20 used15 dbl-err uaf-err reused-zeroed
               (= 20 (pool-used p))
               (not (pool-alloc p))))))))

(test-assert "pool-foreign-slice-reset-and-destroy-guards"
  (let* ((p1 (make-pool 32 2))
         (p2 (make-pool 32 2))
         (a  (make-arena 64))
         (b1 (pool-alloc p1))
         (b2 (pool-alloc p2))
         (sa (arena-alloc a 32 8)))
    (arena-i64-set! b1 0 111)
    (let ((foreign-pool-err (test-raises? (lambda () (pool-free! p1 b2))))
          (foreign-arena-err (test-raises? (lambda () (pool-free! p1 sa)))))
      (pool-reset! p1)
      (let ((reset0 (= 0 (pool-used p1)))
            (stale-err (test-raises? (lambda () (arena-i64-ref b1 0))))
            (b1-new (pool-alloc p1)))
        (pool-destroy! p1)
        (pool-destroy! p1) ;; idempotent
        (pool-destroy! p2)
        (arena-destroy! a)
        (and foreign-pool-err
             foreign-arena-err
             reset0
             stale-err
             (not (pool-alive? p1))
             (test-raises? (lambda () (pool-alloc p1)))
             (test-raises? (lambda () (pool-reset! p1)))
             (test-raises? (lambda () (pool-used p1)))
             (test-raises? (lambda () (pool-capacity p1)))
             (test-raises? (lambda () (pool-block-size p1)))
             (test-raises? (lambda () (arena-i64-ref b1-new 0))))))))

(test-assert "with-pool-exception-cleanup"
  (let ((captured #f))
    (let ((caught
            (test-raises?
              (lambda ()
                (with-pool 16 2
                  (lambda (p)
                    (set! captured p)
                    (pool-alloc p)
                    (error 'boom "forced")))))))
      (and caught (pool? captured) (not (pool-alive? captured))))))

(test-end "npl-arena")
(finish-tests "npl-arena")
