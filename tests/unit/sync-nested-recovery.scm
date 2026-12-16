; Synchronous callback error recovery across npl_call_sync:
; - single-level and multi-layer (3-deep) nested callbacks
; - raising #f and '() (distinct from normal return)
; - consecutive failures followed by a succeeding callback
; - dynamic-wind before/after ordering across sync boundaries
; - young-pair exception survival and outer trampoline tail-buffer preservation
(import (scheme base) (scheme write) (scheme process-context) (srfi 125))

(define (check name cond)
  (if (not cond)
      (begin
        (display "sync-nested-recovery FAIL: ")
        (display name)
        (newline)
        (exit 1))))

(define (tail-check value)
  ((lambda (result) result) value))

; 1. Single-level raise from hash-table equivalence predicate
(define (always-raise a b)
  (raise 'sync-nested-recovery))

(define table1 (make-hash-table always-raise (lambda (key) 0)))
(hash-table-set! table1 'seed 1)

(define r1
  (guard (condition (else condition))
    (hash-table-ref table1 'missing)
    'not-raised))

(check "single-raise" (eq? r1 'sync-nested-recovery))
(check "outer-tail-after-single" (= (tail-check (+ 20 22)) 42))

; 2. Multi-layer (3-deep) nested npl_call_sync callbacks
(define inner-table
  (make-hash-table (lambda (a b) (raise (cons 'deep (cons 1 2))))
                   (lambda (k) 0)))
(hash-table-set! inner-table 'k 1)

(define mid-table
  (make-hash-table (lambda (a b) (hash-table-ref inner-table 'other))
                   (lambda (k) 0)))
(hash-table-set! mid-table 'k 1)

(define outer-table
  (make-hash-table (lambda (a b) (hash-table-ref mid-table 'other))
                   (lambda (k) 0)))
(hash-table-set! outer-table 'k 1)

(define r2
  (guard (condition (else condition))
    (hash-table-ref outer-table 'other)
    'not-raised))

(check "nested-3-deep"
       (and (pair? r2) (eq? (car r2) 'deep) (equal? (cdr r2) '(1 . 2))))
(check "outer-tail-after-nested" (= (tail-check (+ 100 23)) 123))

; 3. Raising #f and '() must be distinguishable from normal return
(define false-raise-table
  (make-hash-table (lambda (a b) (raise #f)) (lambda (k) 0)))
(hash-table-set! false-raise-table 'k 1)

(define caught-false 'not-caught)
(guard (condition (else (set! caught-false (list 'caught condition))))
  (hash-table-ref false-raise-table 'other)
  (set! caught-false 'returned-normally))
(check "raise-false" (equal? caught-false '(caught #f)))

(define nil-raise-table
  (make-hash-table (lambda (a b) (raise '())) (lambda (k) 0)))
(hash-table-set! nil-raise-table 'k 1)

(define caught-nil 'not-caught)
(guard (condition (else (set! caught-nil (list 'caught condition))))
  (hash-table-ref nil-raise-table 'other)
  (set! caught-nil 'returned-normally))
(check "raise-nil" (equal? caught-nil '(caught ())))

; 4. Consecutive failures followed by a succeeding callback
(define attempts 0)
(define flaky-table
  (make-hash-table
    (lambda (a b)
      (set! attempts (+ attempts 1))
      (if (<= attempts 3)
          (raise (list 'fail attempts))
          (equal? a b)))
    (lambda (k) 0)))
(hash-table-set! flaky-table (cons 'ok 1) 77)

(let loop ((n 1))
  (when (<= n 3)
    (let ((got (guard (c (else c))
                 (hash-table-ref flaky-table (cons 'ok 1))
                 'unexpected)))
      (check "consecutive-failure" (equal? got (list 'fail n))))
    (loop (+ n 1))))

(check "succeed-after-failures" (= (hash-table-ref flaky-table (cons 'ok 1)) 77))
(check "outer-tail-after-flaky" (= (tail-check 99) 99))

; 5. dynamic-wind before/after ordering across sync callback raise
(define trace '())
(define (log! x) (set! trace (cons x trace)))

(define wind-table
  (make-hash-table
    (lambda (a b)
      (dynamic-wind
        (lambda () (log! 'inner-before))
        (lambda ()
          (log! 'inner-body)
          (raise 'wind-boom))
        (lambda () (log! 'inner-after))))
    (lambda (k) 0)))
(hash-table-set! wind-table 'k 1)

(define r5
  (dynamic-wind
    (lambda () (log! 'outer-before))
    (lambda ()
      (guard (c (else (log! (list 'caught c)) c))
        (hash-table-ref wind-table 'other)
        'not-raised))
    (lambda () (log! 'outer-after))))

(check "wind-result" (eq? r5 'wind-boom))
(check "wind-order"
       (equal? (reverse trace)
               '(outer-before inner-before inner-body inner-after
                 (caught wind-boom) outer-after)))

(display "sync-nested-recovery: PASS")
(newline)
(exit 0)
