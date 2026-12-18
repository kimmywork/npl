;; Benchmark comparing (npl data typed-vector) u32vector/f64vector vs boxed vector.
;; Usage:
;;   build/bin/nplc --stdlib-root lib -o /tmp/bench_tv tools/bench_typed_vector.scm && /tmp/bench_tv
(import (scheme base)
        (scheme time)
        (scheme write)
        (npl data typed-vector))

(define N 100000)

(define (bench label thunk)
  (let* ((t0 (current-jiffy))
         (res (thunk))
         (t1 (current-jiffy))
         (ms (* 1000.0 (/ (- t1 t0) (jiffies-per-second)))))
    (display label) (display ": ") (display ms) (display " ms (result=") (display res) (display ")\n")))

(display "=== Typed Vector vs Boxed Vector Benchmark (N=") (display N) (display ") ===\n")

(let ((tv (make-u32vector N 0)))
  (display "u32vector backing bytes: ") (display (u32vector-byte-length tv))
  (display " (4 bytes/elem vs ~8+ bytes/elem boxed)\n")
  (bench "u32vector fill+sum"
    (lambda ()
      (do ((i 0 (+ i 1))) ((= i N))
        (u32vector-set! tv i i))
      (let loop ((i 0) (s 0))
        (if (= i N) s (loop (+ i 1) (+ s (u32vector-ref tv i))))))))

(let ((bv (make-vector N 0)))
  (bench "boxed vector (int) fill+sum"
    (lambda ()
      (do ((i 0 (+ i 1))) ((= i N))
        (vector-set! bv i i))
      (let loop ((i 0) (s 0))
        (if (= i N) s (loop (+ i 1) (+ s (vector-ref bv i))))))))

(let ((fv (make-f64vector N 0.0)))
  (display "f64vector backing bytes: ") (display (f64vector-byte-length fv))
  (display " (8 bytes/elem contiguous vs heap-boxed flonum per elem)\n")
  (bench "f64vector fill+sum"
    (lambda ()
      (do ((i 0 (+ i 1))) ((= i N))
        (f64vector-set! fv i (inexact i)))
      (let loop ((i 0) (s 0.0))
        (if (= i N) s (loop (+ i 1) (+ s (f64vector-ref fv i))))))))

(let ((bv (make-vector N 0.0)))
  (bench "boxed vector (float) fill+sum"
    (lambda ()
      (do ((i 0 (+ i 1))) ((= i N))
        (vector-set! bv i (inexact i)))
      (let loop ((i 0) (s 0.0))
        (if (= i N) s (loop (+ i 1) (+ s (vector-ref bv i))))))))
