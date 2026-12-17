(import (scheme base) (scheme process-context) (npl internal primitive))

(define-c-function %trigger-minor-gc "npl_gc_collect_minor_internal" () -> void)
(define-c-function %gc-root-count "npl_gc_root_count_internal" () -> int)
(define-c-function %observe-inside-gc "npl_test_observe_inside_gc" (int) -> void)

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

(if (null? (command-line))
    (list (direct-hold-pair (cons (cons 1 2) 0))
          (direct-loop-pair (cons (cons 3 4) 0) 1)
          (call-direct-raise-caught (cons (cons 5 6) 0))
          (direct-swap4-step (cons 1 0) (cons 2 0) (cons 3 0) (cons 4 0))
          (direct-swap4-loop (cons (cons 1 2) 1) (cons (cons 3 4) 0)
                             (cons (cons 5 6) 0) (cons (cons 7 8) 0))
          (direct-call-nested-cps (cons (cons 9 10) 0)))
    #t)
