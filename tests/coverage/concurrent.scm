(import (scheme base) (npl thread virtual))

(define (work n)
  (if (= n 0) n (work (- n 1))))

(define workers
  (map (lambda (_) (virtual-thread-start! (make-virtual-thread (lambda () (work 10000)))))
       '(0 1 2 3 4 5 6 7)))

(for-each (lambda (thread)
            (unless (zero? (virtual-thread-join! thread)) (error "bad worker result")))
          workers)
