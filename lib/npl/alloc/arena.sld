;; (npl alloc arena) — Unmanaged Bump Arena & Fixed-Size Pool Allocators.
;;
;; Allocates memory directly on the unmanaged C/OS heap (completely independent
;; of NPL's GC-managed memory) with deterministic lifecycle (reset, mark/rewind,
;; destroy, with-arena, with-pool) and bounds-checked typed scalar accessors.
(define-library (npl alloc arena)
  (export make-arena
          arena?
          arena-alive?
          arena-alloc
          arena-mark
          arena-rewind!
          arena-reset!
          arena-destroy!
          arena-used
          arena-capacity
          with-arena
          ;; Unmanaged slice & typed accessors
          arena-slice?
          arena-slice-size
          arena-slice-pointer
          arena-slice-address
          arena-u8-ref
          arena-u8-set!
          arena-i32-ref
          arena-i32-set!
          arena-i64-ref
          arena-i64-set!
          arena-f64-ref
          arena-f64-set!
          arena-copy-in!
          arena-copy-out
          ;; Fixed-size unmanaged slab pool
          make-pool
          pool?
          pool-alive?
          pool-alloc
          pool-free!
          pool-reset!
          pool-destroy!
          pool-used
          pool-capacity
          pool-block-size
          with-pool)
  (import (scheme base)
          (scheme case-lambda)
          (npl ffi))
  (begin
    (native-package "npl_arena")

    (define-c-primitive (%arena-create (cap any) (grow any)) any "npl_arena_create")
    (define-c-primitive (%arena-alloc (a any) (size any) (align any)) any "npl_arena_alloc")
    (define-c-primitive (%arena-mark (a any)) any "npl_arena_mark")
    (define-c-primitive (%arena-rewind (a any) (m any)) any "npl_arena_rewind")
    (define-c-primitive (%arena-reset (a any)) any "npl_arena_reset")
    (define-c-primitive (%arena-destroy (a any)) any "npl_arena_destroy")
    (define-c-primitive (%arena-stats (a any)) any "npl_arena_stats")

    (define-c-primitive (%u-u8-ref (p any) (off any) (lim any)) any "npl_unmanaged_u8_ref")
    (define-c-primitive (%u-u8-set (p any) (off any) (lim any) (v any)) any "npl_unmanaged_u8_set")
    (define-c-primitive (%u-i32-ref (p any) (off any) (lim any)) any "npl_unmanaged_i32_ref")
    (define-c-primitive (%u-i32-set (p any) (off any) (lim any) (v any)) any "npl_unmanaged_i32_set")
    (define-c-primitive (%u-i64-ref (p any) (off any) (lim any)) any "npl_unmanaged_i64_ref")
    (define-c-primitive (%u-i64-set (p any) (off any) (lim any) (v any)) any "npl_unmanaged_i64_set")
    (define-c-primitive (%u-f64-ref (p any) (off any) (lim any)) any "npl_unmanaged_f64_ref")
    (define-c-primitive (%u-f64-set (p any) (off any) (lim any) (v any)) any "npl_unmanaged_f64_set")
    (define-c-primitive (%u-copy-in (p any) (off any) (lim any) (bv any)) any "npl_unmanaged_copy_in")
    (define-c-primitive (%u-copy-out (p any) (off any) (lim any) (len any)) any "npl_unmanaged_copy_out")

    (define-c-primitive (%pool-create (bsize any) (cap any)) any "npl_pool_create")
    (define-c-primitive (%pool-alloc (p any)) any "npl_pool_alloc")
    (define-c-primitive (%pool-free (p any) (ptr any)) any "npl_pool_free")
    (define-c-primitive (%pool-reset (p any)) any "npl_pool_reset")
    (define-c-primitive (%pool-destroy (p any)) any "npl_pool_destroy")
    (define-c-primitive (%pool-stats (p any)) any "npl_pool_stats")

    ;; ---- Records ----

    (define-record-type <arena>
      (%make-arena ptr alive?)
      arena?
      (ptr %arena-ptr %arena-set-ptr!)
      (alive? arena-alive? %arena-set-alive!))

    (define-record-type <arena-slice>
      (%make-arena-slice ptr size)
      arena-slice?
      (ptr arena-slice-pointer)
      (size arena-slice-size))

    (define-record-type <pool>
      (%make-pool ptr block-size alive?)
      pool?
      (ptr %pool-ptr %pool-set-ptr!)
      (block-size %pool-bsize)
      (alive? pool-alive? %pool-set-alive!))

    (define (check-arena who a)
      (unless (arena? a) (error who "expected an arena" a))
      (unless (arena-alive? a) (error who "arena has been destroyed" a))
      (%arena-ptr a))

    (define (check-slice who s)
      (unless (arena-slice? s) (error who "expected an arena-slice" s))
      s)

    (define (check-pool who p)
      (unless (pool? p) (error who "expected a pool" p))
      (unless (pool-alive? p) (error who "pool has been destroyed" p))
      (%pool-ptr p))

    ;; ---- Arena API ----

    (define make-arena
      (case-lambda
        (() (make-arena 4096 #t))
        ((capacity) (make-arena capacity #t))
        ((capacity growable?)
         (%make-arena (%arena-create capacity growable?) #t))))

    (define arena-alloc
      (case-lambda
        ((a size) (arena-alloc a size 8))
        ((a size align)
         (let* ((ptr (check-arena 'arena-alloc a))
                (raw (%arena-alloc ptr size align)))
           (and raw (%make-arena-slice raw size))))))

    (define (arena-mark a)
      (%arena-mark (check-arena 'arena-mark a)))

    (define (arena-rewind! a mark)
      (%arena-rewind (check-arena 'arena-rewind! a) mark))

    (define (arena-reset! a)
      (%arena-reset (check-arena 'arena-reset! a)))

    (define (arena-destroy! a)
      (unless (arena? a) (error 'arena-destroy! "expected an arena" a))
      (when (arena-alive? a)
        (%arena-set-alive! a #f)
        (%arena-destroy (%arena-ptr a))
        (%arena-set-ptr! a #f)))

    (define (arena-used a)
      (vector-ref (%arena-stats (check-arena 'arena-used a)) 0))

    (define (arena-capacity a)
      (vector-ref (%arena-stats (check-arena 'arena-capacity a)) 1))

    (define with-arena
      (case-lambda
        ((proc) (with-arena 4096 proc))
        ((capacity proc)
         (let ((a (make-arena capacity)))
           (dynamic-wind
             (lambda () #f)
             (lambda () (proc a))
             (lambda () (arena-destroy! a)))))))

    ;; ---- Unmanaged Slice Typed Accessors ----

    (define (arena-slice-address s)
      (check-slice 'arena-slice-address s)
      (pointer->integer (arena-slice-pointer s)))

    (define (arena-u8-ref s off)
      (check-slice 'arena-u8-ref s)
      (%u-u8-ref (arena-slice-pointer s) off (arena-slice-size s)))

    (define (arena-u8-set! s off v)
      (check-slice 'arena-u8-set! s)
      (%u-u8-set (arena-slice-pointer s) off (arena-slice-size s) v))

    (define (arena-i32-ref s off)
      (check-slice 'arena-i32-ref s)
      (%u-i32-ref (arena-slice-pointer s) off (arena-slice-size s)))

    (define (arena-i32-set! s off v)
      (check-slice 'arena-i32-set! s)
      (%u-i32-set (arena-slice-pointer s) off (arena-slice-size s) v))

    (define (arena-i64-ref s off)
      (check-slice 'arena-i64-ref s)
      (%u-i64-ref (arena-slice-pointer s) off (arena-slice-size s)))

    (define (arena-i64-set! s off v)
      (check-slice 'arena-i64-set! s)
      (%u-i64-set (arena-slice-pointer s) off (arena-slice-size s) v))

    (define (arena-f64-ref s off)
      (check-slice 'arena-f64-ref s)
      (%u-f64-ref (arena-slice-pointer s) off (arena-slice-size s)))

    (define (arena-f64-set! s off v)
      (check-slice 'arena-f64-set! s)
      (%u-f64-set (arena-slice-pointer s) off (arena-slice-size s) v))

    (define (arena-copy-in! s off bv)
      (check-slice 'arena-copy-in! s)
      (%u-copy-in (arena-slice-pointer s) off (arena-slice-size s) bv))

    (define (arena-copy-out s off len)
      (check-slice 'arena-copy-out s)
      (%u-copy-out (arena-slice-pointer s) off (arena-slice-size s) len))

    ;; ---- Fixed-Size Unmanaged Slab Pool API ----

    (define (make-pool block-size capacity)
      (let* ((ptr (%pool-create block-size capacity))
             (actual-bsize (vector-ref (%pool-stats ptr) 2)))
        (%make-pool ptr actual-bsize #t)))

    (define (pool-alloc p)
      (let* ((ptr (check-pool 'pool-alloc p))
             (raw (%pool-alloc ptr)))
        (and raw (%make-arena-slice raw (%pool-bsize p)))))

    (define (pool-free! p slice)
      (let ((ptr (check-pool 'pool-free! p)))
        (check-slice 'pool-free! slice)
        (%pool-free ptr (arena-slice-pointer slice))))

    (define (pool-reset! p)
      (%pool-reset (check-pool 'pool-reset! p)))

    (define (pool-destroy! p)
      (unless (pool? p) (error 'pool-destroy! "expected a pool" p))
      (when (pool-alive? p)
        (%pool-set-alive! p #f)
        (%pool-destroy (%pool-ptr p))
        (%pool-set-ptr! p #f)))

    (define (pool-used p)
      (vector-ref (%pool-stats (check-pool 'pool-used p)) 0))

    (define (pool-capacity p)
      (vector-ref (%pool-stats (check-pool 'pool-capacity p)) 1))

    (define (pool-block-size p)
      (vector-ref (%pool-stats (check-pool 'pool-block-size p)) 2))

    (define (with-pool block-size capacity proc)
      (let ((p (make-pool block-size capacity)))
        (dynamic-wind
          (lambda () #f)
          (lambda () (proc p))
          (lambda () (pool-destroy! p)))))))
