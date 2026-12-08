(import (scheme base) (scheme write) (npl thread virtual))

;; acceptance:
;; 1. 500 concurrent virtual-thread-sleep! tasks (uses 1 timer thread, 0 helpers)
(let* ((n 500)
       (ts (make-vector n #f)))
  (let spawn ((i 0))
    (when (< i n)
      (let ((t (make-virtual-thread
                 (lambda ()
                   (virtual-thread-sleep! 0.02)
                   i))))
        (vector-set! ts i t)
        (virtual-thread-start! t))
      (spawn (+ i 1))))
  (let join ((i 0) (acc 0))
    (if (= i n)
        (unless (= acc 124750)
          (error "sleep fan-out sum mismatch" acc))
        (join (+ i 1) (+ acc (virtual-thread-join! (vector-ref ts i)))))))

;; 2. 150-deep nested virtual-thread-join! chain (0 helpers, no deadlock!)
(define (nested-join depth)
  (if (= depth 0)
      42
      (let ((child (make-virtual-thread (lambda () (+ 1 (nested-join (- depth 1)))))))
        (virtual-thread-start! child)
        (virtual-thread-join! child))))

(let ((root (make-virtual-thread (lambda () (nested-join 150)))))
  (virtual-thread-start! root)
  (let ((res (virtual-thread-join! root)))
    (unless (= res 192)
      (error "nested virtual join mismatch" res))))

(display "PASS: P2c 500 concurrent virtual sleeps + 150-deep nested virtual joins\n")
