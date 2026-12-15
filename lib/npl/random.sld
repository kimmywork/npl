;; (npl random) — SRFI 27 Sources of Random Bits (MRG32k3a).
(define-library (npl random)
  (export random-integer
          random-real
          default-random-source
          make-random-source
          random-source?
          random-source-state-ref
          random-source-state-set!
          random-source-randomize!
          random-source-pseudo-randomize!
          random-source-make-integers
          random-source-make-reals)
  (import (scheme base)
          (scheme case-lambda)
          (scheme time)
          (npl thread))
  (begin
    ;; L'Ecuyer MRG32k3a constants
    (define M1 4294967087)     ; 2^32 - 209
    (define M2 4294944443)     ; 2^32 - 22853
    (define A12 1403580)
    (define A13N 810728)
    (define A21 527612)
    (define A23N 1370589)

    (define-record-type <random-source>
      (%make-random-source state mutex)
      random-source?
      (state rs-state rs-state-set!)
      (mutex rs-mutex))

    (define (initial-state)
      (vector 10621 10621 10621 10621 10621 10621))

    (define (make-random-source)
      (%make-random-source (initial-state) (make-mutex)))

    (define (check-source who s)
      (unless (random-source? s)
        (error who "expected a random-source" s)))

    (define (with-rs-lock s thunk)
      (let ((mtx (rs-mutex s)))
        (dynamic-wind
          (lambda () (mutex-lock! mtx))
          thunk
          (lambda () (mutex-unlock! mtx)))))

    ;; Advance MRG32k3a by one step; returns integer in [0, M1 - 1].
    ;; Caller must hold (rs-mutex s).
    (define (mrg32k3a-next-unlocked! s)
      (let* ((st (rs-state s))
             (s10 (vector-ref st 0))
             (s11 (vector-ref st 1))
             (s12 (vector-ref st 2))
             (s20 (vector-ref st 3))
             (s21 (vector-ref st 4))
             (s22 (vector-ref st 5))
             (p1 (modulo (- (* A12 s11) (* A13N s10)) M1))
             (p2 (modulo (- (* A21 s22) (* A23N s20)) M2)))
        (vector-set! st 0 s11)
        (vector-set! st 1 s12)
        (vector-set! st 2 p1)
        (vector-set! st 3 s21)
        (vector-set! st 4 s22)
        (vector-set! st 5 p2)
        (modulo (- p1 p2) M1)))

    (define (mrg32k3a-next! s)
      (with-rs-lock s (lambda () (mrg32k3a-next-unlocked! s))))

    (define (random-source-state-ref s)
      (check-source 'random-source-state-ref s)
      (with-rs-lock s
        (lambda ()
          (let ((st (rs-state s)))
            (vector 'mrg32k3a
                    (vector-ref st 0) (vector-ref st 1) (vector-ref st 2)
                    (vector-ref st 3) (vector-ref st 4) (vector-ref st 5))))))

    (define (valid-state? state)
      (and (vector? state)
           (= (vector-length state) 7)
           (eq? (vector-ref state 0) 'mrg32k3a)
           (let ((s10 (vector-ref state 1))
                 (s11 (vector-ref state 2))
                 (s12 (vector-ref state 3))
                 (s20 (vector-ref state 4))
                 (s21 (vector-ref state 5))
                 (s22 (vector-ref state 6)))
             (and (exact-integer? s10) (<= 0 s10 (- M1 1))
                  (exact-integer? s11) (<= 0 s11 (- M1 1))
                  (exact-integer? s12) (<= 0 s12 (- M1 1))
                  (not (= 0 s10 s11 s12))
                  (exact-integer? s20) (<= 0 s20 (- M2 1))
                  (exact-integer? s21) (<= 0 s21 (- M2 1))
                  (exact-integer? s22) (<= 0 s22 (- M2 1))
                  (not (= 0 s20 s21 s22))))))

    (define (random-source-state-set! s state)
      (check-source 'random-source-state-set! s)
      (unless (valid-state? state)
        (error 'random-source-state-set! "invalid random-source state" state))
      (with-rs-lock s
        (lambda ()
          (let ((st (rs-state s)))
            (vector-set! st 0 (vector-ref state 1))
            (vector-set! st 1 (vector-ref state 2))
            (vector-set! st 2 (vector-ref state 3))
            (vector-set! st 3 (vector-ref state 4))
            (vector-set! st 4 (vector-ref state 5))
            (vector-set! st 5 (vector-ref state 6))))))

    ;; Deterministic mixing step (SplitMix-like over exact integers)
    (define MIX-MOD 18446744073709551616) ; 2^64

    (define (mix64 x)
      (let* ((z (modulo (+ x #x9e3779b97f4a7c15) MIX-MOD))
             (z (modulo (* z #xbf58476d1ce4e5b9) MIX-MOD))
             (z (modulo (+ z (quotient z 134217728)) MIX-MOD))
             (z (modulo (* z #x94d049bb133111eb) MIX-MOD)))
        (modulo (+ z (quotient z 2147483648)) MIX-MOD)))

    (define (seed-source-from-ints! s a b)
      (let* ((h1 (mix64 (+ a 1)))
             (h2 (mix64 (+ h1 b 2)))
             (h3 (mix64 (+ h2 a 3)))
             (h4 (mix64 (+ h3 b 4)))
             (h5 (mix64 (+ h4 a 5)))
             (h6 (mix64 (+ h5 b 6)))
             (s10 (+ 1 (modulo h1 (- M1 1))))
             (s11 (modulo h2 M1))
             (s12 (modulo h3 M1))
             (s20 (+ 1 (modulo h4 (- M2 1))))
             (s21 (modulo h5 M2))
             (s22 (modulo h6 M2)))
        (with-rs-lock s
          (lambda ()
            (let ((st (rs-state s)))
              (vector-set! st 0 s10)
              (vector-set! st 1 s11)
              (vector-set! st 2 s12)
              (vector-set! st 3 s20)
              (vector-set! st 4 s21)
              (vector-set! st 5 s22)
              ;; Warm up generator
              (mrg32k3a-next-unlocked! s)
              (mrg32k3a-next-unlocked! s)
              (mrg32k3a-next-unlocked! s))))))

    (define randomize-counter 0)
    (define randomize-mutex (make-mutex))

    (define (next-randomize-nonce!)
      (dynamic-wind
        (lambda () (mutex-lock! randomize-mutex))
        (lambda ()
          (set! randomize-counter (+ randomize-counter 1))
          randomize-counter)
        (lambda () (mutex-unlock! randomize-mutex))))

    (define (random-source-randomize! s)
      (check-source 'random-source-randomize! s)
      (let ((sec (exact (floor (* (current-second) 1000000))))
            (jif (+ (current-jiffy) (* (next-randomize-nonce!) 2654435761))))
        (seed-source-from-ints! s sec jif)))

    (define (random-source-pseudo-randomize! s i j)
      (check-source 'random-source-pseudo-randomize! s)
      (unless (and (exact-integer? i) (>= i 0))
        (error 'random-source-pseudo-randomize! "expected non-negative exact integer i" i))
      (unless (and (exact-integer? j) (>= j 0))
        (error 'random-source-pseudo-randomize! "expected non-negative exact integer j" j))
      (seed-source-from-ints! s i j))

    (define (random-source-make-integers s)
      (check-source 'random-source-make-integers s)
      (lambda (n)
        (unless (and (exact-integer? n) (> n 0))
          (error 'random-integer "expected positive exact integer" n))
        (cond
          ((= n 1) 0)
          ((<= n M1)
           (let ((limit (- M1 (remainder M1 n))))
             (let loop ()
               (let ((x (mrg32k3a-next! s)))
                 (if (< x limit)
                     (remainder x n)
                     (loop))))))
          (else
           ;; Multi-digit rejection sampling for arbitrary bignum n > M1
           (let ((base M1))
             (let find-range ((range base) (digits 1))
               (if (>= range n)
                   (let ((limit (- range (remainder range n))))
                     (let loop ()
                       (let draw ((k digits) (acc 0))
                         (if (= k 0)
                             (if (< acc limit)
                                 (remainder acc n)
                                 (loop))
                             (draw (- k 1) (+ (* acc base) (mrg32k3a-next! s)))))))
                   (find-range (* range base) (+ digits 1)))))))))

    (define POW53 9007199254740992) ; 2^53

    ;; A grid finer than unit that still produces values of the requested
    ;; numerical type.  Used when the coarser grid has fewer than two points
    ;; in the open interval (0, 1).
    (define (make-fine-reals rand-int exact-type?)
      (lambda ()
        (let ((k (+ 1 (rand-int (- POW53 1)))))
          (if exact-type?
              (/ k POW53)
              (/ (inexact k) (inexact POW53))))))

    (define random-source-make-reals
      (case-lambda
        ((s)
         (check-source 'random-source-make-reals s)
         (let ((rand-int (random-source-make-integers s)))
           (make-fine-reals rand-int #f)))
        ((s unit)
         (check-source 'random-source-make-reals s)
         (unless (and (real? unit) (< 0 unit 1))
           (error 'random-source-make-reals "expected real unit with 0 < unit < 1" unit))
         (let* ((exact-type? (exact? unit))
                ;; Work with the exact value of an inexact unit so tiny
                ;; inexact units do not overflow (/ 1 unit).
                (exact-unit (if exact-type? unit (exact unit)))
                ;; Number of positive integer multiples of unit strictly
                ;; below 1: ceil(1/unit) - 1.
                (steps (- (ceiling (/ 1 exact-unit)) 1))
                (rand-int (random-source-make-integers s)))
           (cond
             ((<= steps 1)
              (make-fine-reals rand-int exact-type?))
             ((and (not exact-type?) (> steps POW53))
              ;; Avoid converting a huge integer k to a flonum before scaling:
              ;; multiply exactly, then convert the result in (0, 1) back to an
              ;; inexact real.  Retry if rounding lands on 1.0 or 0.0.
              (lambda ()
                (let loop ()
                  (let* ((k (+ 1 (rand-int steps)))
                         (v (inexact (* k exact-unit))))
                    (if (and (< 0 v) (< v 1))
                        v
                        (loop))))))
             (else
              (lambda ()
                (let loop ()
                  (let* ((k (+ 1 (rand-int steps)))
                         (v (* k unit)))
                    (if (and (< 0 v) (< v 1))
                        v
                        (loop)))))))))))

    (define default-random-source (make-random-source))
    (define random-integer (random-source-make-integers default-random-source))
    (define random-real (random-source-make-reals default-random-source))))
