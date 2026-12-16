;; Unit tests for (npl alloc arena) — unmanaged bump arena & slab pool allocators.
(import (scheme base)
        (npl alloc arena)
        (npl test))

(test-begin "npl-arena")

;; 1. Unmanaged bump arena: lifecycle, alignment, typed accessors, mark/rewind/reset
(test-assert "arena-full-lifecycle"
  (let ((a (make-arena 128 #t)))
    (and (arena? a)
         (arena-alive? a)
         (= 0 (arena-used a))
         (>= (arena-capacity a) 128)
         (let ((s1 (arena-alloc a 32 16)))
           (arena-u8-set! s1 0 255)
           (arena-u8-set! s1 1 42)
           (arena-i32-set! s1 4 -123456)
           (arena-i64-set! s1 8 9876543210123)
           (arena-f64-set! s1 16 3.141592653589793)
           (arena-copy-in! s1 24 #u8(10 20 30 40 50))
           (and (arena-slice? s1)
                (= 32 (arena-slice-size s1))
                (arena-slice-pointer s1)
                (= 0 (modulo (arena-slice-address s1) 16))
                (= 255 (arena-u8-ref s1 0))
                (= 42 (arena-u8-ref s1 1))
                (= -123456 (arena-i32-ref s1 4))
                (= 9876543210123 (arena-i64-ref s1 8))
                (< (abs (- (arena-f64-ref s1 16) 3.141592653589793)) 1e-12)
                (equal? #u8(10 20 30 40 50) (arena-copy-out s1 24 5))))
         (let ((m (arena-mark a))
               (used-before (arena-used a)))
           (arena-alloc a 40 8)
           (let ((grew (> (arena-used a) used-before)))
             (arena-rewind! a m)
             (and grew (= used-before (arena-used a)))))
         (let ((big (arena-alloc a 256 8)))
           (and (arena-slice? big) (>= (arena-capacity a) 384)))
         (begin
           (arena-reset! a)
           (let ((after-reset (= 0 (arena-used a))))
             (arena-destroy! a)
             (and after-reset (not (arena-alive? a))))))))

;; 2. High alignment (4096-byte page alignment) and stale-slice UAF rejection
(test-assert "arena-high-align-and-uaf-guard"
  (let* ((a (make-arena 64 #t))
         (a2 (make-arena 64 #t))
         (m2 (arena-mark a2))
         (s4k (arena-alloc a 64 4096))
         (aligned? (= 0 (modulo (arena-slice-address s4k) 4096)))
         ;; Foreign mark must fail without corrupting arena `a`
         (used-before (arena-used a))
         (foreign-err (guard (e (else (error-object? e)))
                        (arena-rewind! a m2)))
         (still-intact (= used-before (arena-used a))))
    (arena-reset! a)
    (let ((stale-err (guard (e (else (error-object? e)))
                       (arena-u8-ref s4k 0))))
      (arena-destroy! a)
      (arena-destroy! a2)
      (and aligned? foreign-err still-intact stale-err))))

;; 3. Fixed-size (non-growable) arena returns #f on overflow
(test-assert "fixed-arena-overflow"
  (let ((fixed (make-arena 64 #f)))
    (let ((ok1 (arena-slice? (arena-alloc fixed 48 8)))
          (ok2 (not (arena-alloc fixed 48 8))))
      (arena-destroy! fixed)
      (and ok1 ok2))))

;; 4. Scoped with-arena
(test-assert "scoped-with-arena"
  (let ((seen-alive #f)
        (captured #f))
    (let ((res (with-arena 256
                 (lambda (a)
                   (set! captured a)
                   (set! seen-alive (arena-alive? a))
                   (let ((s (arena-alloc a 8)))
                     (arena-i64-set! s 0 777)
                     (arena-i64-ref s 0))))))
      (and (= 777 res) seen-alive (not (arena-alive? captured))))))

;; 5. Fixed-size unmanaged slab pool + double-free & UAF rejection
(test-assert "pool-full-lifecycle"
  (let ((p (make-pool 32 3)))
    (let* ((b1 (pool-alloc p))
           (b2 (pool-alloc p))
           (b3 (pool-alloc p))
           (b4 (pool-alloc p)))
      (arena-i64-set! b2 0 424242)
      (let ((ok-init (and (pool? p)
                          (pool-alive? p)
                          (= 3 (pool-capacity p))
                          (= 32 (pool-block-size p))
                          (arena-slice? b1)
                          (arena-slice? b2)
                          (arena-slice? b3)
                          (not b4)
                          (= 3 (pool-used p))
                          (= 424242 (arena-i64-ref b2 0)))))
        (pool-free! p b2)
        (let* ((uaf-err (guard (e (else (error-object? e)))
                          (arena-i64-ref b2 0)))
               (dbl-err (guard (e (else (error-object? e)))
                          (pool-free! p b2)))
               (used2 (= 2 (pool-used p)))
               (b2-reused (pool-alloc p))
               (same-addr (= (arena-slice-address b2) (arena-slice-address b2-reused))))
          (pool-reset! p)
          (let ((reset0 (= 0 (pool-used p)))
                (post-reset-uaf (guard (e (else (error-object? e)))
                                  (arena-i64-ref b1 0))))
            (pool-destroy! p)
            (and ok-init uaf-err dbl-err used2 same-addr reset0 post-reset-uaf
                 (not (pool-alive? p)))))))))

;; 6. Scoped with-pool
(test-assert "scoped-with-pool"
  (let ((captured #f))
    (let ((v (with-pool 16 2
               (lambda (p)
                 (set! captured p)
                 (let ((b (pool-alloc p)))
                   (arena-i32-set! b 0 99)
                   (arena-i32-ref b 0))))))
      (and (= 99 v) (not (pool-alive? captured))))))

(test-end)
