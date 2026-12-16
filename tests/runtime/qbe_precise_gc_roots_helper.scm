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

(if (null? (command-line))
    (list (direct-hold-pair (cons (cons 1 2) 0))
          (direct-loop-pair (cons (cons 3 4) 0) 1)
          (call-direct-raise-caught (cons (cons 5 6) 0)))
    #t)
