(import (scheme base) (scheme write) (npl thread) (npl atomic))

;; Compiled allocation-free direct loop must observe both GC world-stop
;; requests and cooperative thread-terminate! on its backedge safepoint poll.
(define started (make-atomic-flag))

(define (spin-direct n acc)
  (if (= n 0)
      (begin
        (atomic-flag-test-and-set! started (memory-order release))
        (spin-direct 1 acc))
      (spin-direct (+ n 1) (+ acc 1))))

(define worker (make-thread (lambda () (spin-direct 0 0)) 'direct-loop))
(thread-start! worker)

(let wait ()
  (unless (atomic-flag-test-and-set! started (memory-order acquire))
    (atomic-flag-clear! started (memory-order relaxed))
    (thread-yield!)
    (wait)))

;; Allocate enough to trigger collections while worker is inside its tight
;; allocation-free direct loop.
(let alloc ((i 0) (acc '()))
  (if (< i 20000)
      (alloc (+ i 1) (cons i (if (> i 100) '() acc)))
      acc))

;; Now terminate the worker; it must observe cancellation at its backedge poll.
(thread-terminate! worker)
(let ((terminated
        (guard (exn
                 ((terminated-thread-exception? exn) #t)
                 (else #f))
          (thread-join! worker)
          #f)))
  (unless terminated
    (error "expected terminated-thread-exception from direct loop worker")))

(display "PASS: compiled direct loop observed GC and cancellation\n")
