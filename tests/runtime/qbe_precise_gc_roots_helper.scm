(define-library (precise-gc state)
  (export saved-pair set-saved-pair!)
  (import (scheme base))
  (begin
    (define saved-pair #f)
    (define (set-saved-pair! pair)
      (set! saved-pair pair))))

(import (scheme base) (scheme process-context) (npl internal primitive)
        (precise-gc state))

(define-c-function %trigger-minor-gc "npl_gc_collect_minor_internal" () -> void)
(define-c-function %gc-root-count "npl_gc_root_count_internal" () -> int)
(define-c-function %observe-inside-gc "npl_test_observe_inside_gc" (int) -> void)
(define-c-primitive (%invoke-callback (callback procedure)) any
  "npl_test_invoke_gc_callback")

(define (trigger-minor-gc)
  (%observe-inside-gc (%gc-root-count))
  (let loop ((i 0))
    (if (< i 200)
        (begin (make-vector 128 0) (loop (+ i 1)))
        (%trigger-minor-gc)))
  #t)

(define (direct-hold-pair p)
  (trigger-minor-gc)
  (if (pair? p) p #f))

(define (direct-loop-pair p n)
  (if (= n 0)
      p
      (begin
        (trigger-minor-gc)
        (direct-loop-pair p (- n 1)))))

(define (direct-raise-pair p)
  (trigger-minor-gc)
  (raise (car p)))

(define (call-direct-raise-caught p)
  (guard (exn (else 'caught))
    (direct-raise-pair p)))

; 4-parameter cyclic swap self-tail-recursion across multiple minor GCs
(define (direct-swap4-step a b c d)
  (trigger-minor-gc)
  (cons (cons d c) (cons b a)))

(define (direct-swap4-loop a b c d)
  (trigger-minor-gc)
  (if (= (cdr a) 0)
      (cons (cons a b) (cons c d))
      (direct-swap4-loop
        (cons (car d) (- (cdr a) 1))
        c
        b
        a)))

; Nested CPS lambda invoking a direct-entry function across minor GC
(define (direct-call-nested-cps p)
  (let ((f (lambda (x)
             (let ((r (direct-hold-pair x)))
               (trigger-minor-gc)
               r))))
    (f p)))


; Test 7: Non-escaping cons & vector inside a tight 50k tail loop -> stack-allocated
(define (stack-alloc-loop n acc)
  (if (= n 0)
      acc
      (let ((p (cons n (+ n 1)))
            (v (vector n (+ n 2) 3)))
        (stack-alloc-loop (- n 1)
                          (+ acc (- (+ (car p) (cdr p))
                                    (+ (vector-ref v 0) (vector-ref v 1)))
                             (vector-ref v 2))))))

; Test 8: Primitive error propagation inside a direct entry with exact GC roots
(define (direct-bad-car x)
  (trigger-minor-gc)
  (car x))

(define (call-direct-bad-car-caught x)
  (guard (exn (else (if (error-object? exn) 'error-ok 'bad)))
    (direct-bad-car x)))

; Test 9: Local escape continuation direct jump + full dynamic-wind call/cc
(define (escape-k-direct x)
  (call/cc (lambda (k)
             (if (< x 0)
                 (k (* x -10))
                 (+ x 1)))))

(define (escape-k-dynamic-wind x)
  (let ((log 0))
    (let ((res (call/cc
                 (lambda (k)
                   (dynamic-wind
                     (lambda () (set! log (+ log 1)))
                     (lambda () (if (< x 0) (k (* x -5)) (+ x 2)))
                     (lambda () (set! log (+ log 10))))))))
      (+ res log))))

; Test 10: >4 params (6 params) + nested direct-safe lambda with captures across minor GC
(define (direct-hold6 a b c d e f)
  (trigger-minor-gc)
  (cons (cons a b) (cons (cons c d) (cons e f))))

(define (direct-nested-lambda-gc cap p)
  (let ((f (lambda (x)
             (trigger-minor-gc)
             (cons cap x))))
    (f p)))

(define (direct-make-escaping-closure pair)
  (lambda ()
    (trigger-minor-gc)
    pair))

(define (direct-save-global-pair pair)
  (set-saved-pair! pair))

(define (direct-collect-global-pair)
  (trigger-minor-gc)
  (let ((pair saved-pair))
    (set-saved-pair! #f)
    pair))

(define (direct-invoke-gc-callback callback)
  (%invoke-callback callback))

(define (direct-invoke-gc-callback-caught callback)
  (guard (condition (else condition))
    (%invoke-callback (lambda () (raise (callback))))))

(if (null? (command-line))
    (list (direct-hold-pair (cons (cons 1 2) 0))
          (direct-loop-pair (cons (cons 3 4) 0) 1)
          (call-direct-raise-caught (cons (cons 5 6) 0))
          (direct-swap4-step (cons 1 0) (cons 2 0) (cons 3 0) (cons 4 0))
          (direct-swap4-loop (cons (cons 1 2) 1) (cons (cons 3 4) 0)
                             (cons (cons 5 6) 0) (cons (cons 7 8) 0))
          (direct-call-nested-cps (cons (cons 9 10) 0))
          (stack-alloc-loop 10 0)
          (call-direct-bad-car-caught 42)
          (escape-k-direct -3)
          (escape-k-dynamic-wind -2)
          (direct-hold6 (cons 1 2) (cons 3 4) (cons 5 6)
                        (cons 7 8) (cons 9 10) (cons 11 12))
          (direct-nested-lambda-gc (cons 1 2) (cons 3 4))
          (direct-make-escaping-closure (cons 5 6))
          (direct-save-global-pair (cons 7 8))
          (direct-collect-global-pair)
          (direct-invoke-gc-callback (lambda () 42))
          (direct-invoke-gc-callback-caught (lambda () 'raised)))
    #t)
