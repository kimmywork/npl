(import (scheme base) (scheme write) (npl fiber))

;; 1. Single-shot escape
(define t1
  (fiber-run
    (lambda ()
      (+ 2 (fiber-call/cc (lambda (k) (+ 100 (k 40))))))))

;; 2. Multi-shot inside fiber
(define saved-k #f)
(define acc '())
(define (multi-inside)
  (fiber-run
    (lambda ()
      (let ((v (fiber-call/cc (lambda (k) (set! saved-k k) 10))))
        (set! acc (cons v acc))
        (if (< v 30)
            (saved-k (+ v 10))
            acc)))))
(define t2 (multi-inside))

;; 3. Multi-shot re-entry from outside fiber (exercises different fiber stack + rbp relocation)
(define outer-k #f)
(define t3-first
  (fiber-run
    (lambda ()
      (+ 1000 (fiber-call/cc (lambda (k) (set! outer-k k) 1))))))
(define t3-a (outer-k 23))
(define t3-b (outer-k 45))

;; 4. Deep recursion + heap allocation across fiber-call/cc (GC stress)
(define (sum-tree-cc n)
  (if (= n 0)
      0
      (let ((pair (cons n '())))
        (+ (car pair)
           (fiber-call/cc
             (lambda (k)
               (k (sum-tree-cc (- n 1)))))))))

(define t4
  (fiber-run
    (lambda ()
      (sum-tree-cc 200))))

(display t1) (newline)
(display t2) (newline)
(display t3-first) (newline)
(display t3-a) (newline)
(display t3-b) (newline)
(display t4) (newline)
