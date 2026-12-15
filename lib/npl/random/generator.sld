;; (npl random generator) — SRFI 194 Random data generators.
(define-library (npl random generator)
  (export current-random-source
          with-random-source
          make-random-source-generator
          make-random-integer-generator
          make-random-u1-generator
          make-random-u8-generator
          make-random-s8-generator
          make-random-u16-generator
          make-random-s16-generator
          make-random-u32-generator
          make-random-s32-generator
          make-random-u64-generator
          make-random-s64-generator
          clamp-real-number
          make-random-real-generator
          make-random-rectangular-generator
          make-random-polar-generator
          make-random-boolean-generator
          make-random-char-generator
          make-random-string-generator
          make-bernoulli-generator
          make-binomial-generator
          make-categorical-generator
          make-normal-generator
          make-exponential-generator
          make-geometric-generator
          make-poisson-generator
          make-zipf-generator
          make-sphere-generator
          make-ellipsoid-generator
          make-ball-generator
          gsampling)
  (import (scheme base)
          (scheme case-lambda)
          (scheme complex)
          (scheme inexact)
          (npl random))
  (begin
    (define PI 3.141592653589793)
    (define TWO-PI (* 2.0 PI))

    (define current-random-source
      (make-parameter default-random-source
        (lambda (s)
          (unless (random-source? s)
            (error 'current-random-source "expected a random-source" s))
          s)))

    (define (with-random-source src thunk)
      (parameterize ((current-random-source src))
        (thunk)))

    (define (make-random-source-generator i)
      (unless (and (exact-integer? i) (>= i 0))
        (error 'make-random-source-generator "expected non-negative exact integer" i))
      (let ((j 0))
        (lambda ()
          (let ((src (make-random-source)))
            (random-source-pseudo-randomize! src i j)
            (set! j (+ j 1))
            src))))

    ;; ---- Uniform distributions ----

    (define (make-random-integer-generator lower upper)
      (unless (and (exact-integer? lower) (exact-integer? upper))
        (error 'make-random-integer-generator "bounds must be exact integers" lower upper))
      (unless (< lower upper)
        (error 'make-random-integer-generator "empty interval" lower upper))
      (let ((rand-int (random-source-make-integers (current-random-source)))
            (span (- upper lower)))
        (lambda () (+ lower (rand-int span)))))

    (define (make-random-u1-generator) (make-random-integer-generator 0 2))
    (define (make-random-u8-generator) (make-random-integer-generator 0 256))
    (define (make-random-s8-generator) (make-random-integer-generator -128 128))
    (define (make-random-u16-generator) (make-random-integer-generator 0 65536))
    (define (make-random-s16-generator) (make-random-integer-generator -32768 32768))
    (define (make-random-u32-generator) (make-random-integer-generator 0 4294967296))
    (define (make-random-s32-generator) (make-random-integer-generator -2147483648 2147483648))
    (define (make-random-u64-generator)
      (make-random-integer-generator 0 18446744073709551616))
    (define (make-random-s64-generator)
      (make-random-integer-generator -9223372036854775808 9223372036854775808))

    (define (clamp-real-number lower upper value)
      (unless (and (real? lower) (real? upper) (real? value))
        (error 'clamp-real-number "expected real numbers" lower upper value))
      (unless (<= lower upper)
        (error 'clamp-real-number "empty interval" lower upper))
      (cond
        ((< value lower) lower)
        ((> value upper) upper)
        (else value)))

    (define (make-random-real-generator lower upper)
      (unless (and (real? lower) (real? upper) (finite? lower) (finite? upper))
        (error 'make-random-real-generator "bounds must be finite real numbers" lower upper))
      (unless (<= lower upper)
        (error 'make-random-real-generator "empty interval" lower upper))
      (let ((rand-real (random-source-make-reals (current-random-source)))
            (lo (inexact lower))
            (hi (inexact upper)))
        (let ((span (- hi lo)))
          (lambda ()
            (clamp-real-number lo hi (+ lo (* (rand-real) span)))))))

    (define (make-random-rectangular-generator rlo rhi ilo ihi)
      (let ((rgen (make-random-real-generator rlo rhi))
            (igen (make-random-real-generator ilo ihi)))
        (lambda () (make-rectangular (rgen) (igen)))))

    (define make-random-polar-generator
      (case-lambda
        ((mag-lo mag-hi)
         (make-random-polar-generator 0.0+0.0i mag-lo mag-hi 0.0 TWO-PI))
        ((origin mag-lo mag-hi)
         (make-random-polar-generator origin mag-lo mag-hi 0.0 TWO-PI))
        ((mag-lo mag-hi ang-lo ang-hi)
         (make-random-polar-generator 0.0+0.0i mag-lo mag-hi ang-lo ang-hi))
        ((origin mag-lo mag-hi ang-lo ang-hi)
         (unless (and (number? origin) (real? mag-lo) (real? mag-hi)
                      (<= 0 mag-lo mag-hi))
           (error 'make-random-polar-generator "invalid origin or magnitude bounds"))
         (unless (and (real? ang-lo) (real? ang-hi) (<= ang-lo ang-hi))
           (error 'make-random-polar-generator "invalid angle bounds"))
         (let* ((lo2 (* (inexact mag-lo) (inexact mag-lo)))
                (hi2 (* (inexact mag-hi) (inexact mag-hi)))
                (r2gen (make-random-real-generator lo2 hi2))
                (agen (make-random-real-generator ang-lo ang-hi)))
           (lambda ()
             (+ origin (make-polar (sqrt (r2gen)) (agen))))))))

    (define (make-random-boolean-generator)
      (let ((rand-int (random-source-make-integers (current-random-source))))
        (lambda () (= (rand-int 2) 1))))

    (define (make-random-char-generator str)
      (unless (and (string? str) (> (string-length str) 0))
        (error 'make-random-char-generator "expected non-empty string" str))
      (let ((rand-int (random-source-make-integers (current-random-source)))
            (len (string-length str)))
        (lambda () (string-ref str (rand-int len)))))

    (define (make-random-string-generator k str)
      (unless (and (exact-integer? k) (> k 0))
        (error 'make-random-string-generator "expected positive exact integer k" k))
      (let ((cgen (make-random-char-generator str))
            (lgen (make-random-integer-generator 0 k)))
        (lambda ()
          (let* ((n (lgen))
                 (s (make-string n)))
            (let loop ((i 0))
              (when (< i n)
                (string-set! s i (cgen))
                (loop (+ i 1))))
            s))))

    ;; ---- Nonuniform distributions ----

    (define (make-bernoulli-generator p)
      (unless (and (real? p) (<= 0 p 1))
        (error 'make-bernoulli-generator "probability p must be in [0, 1]" p))
      (let ((rand-real (random-source-make-reals (current-random-source))))
        (lambda ()
          (cond
            ((= p 0) 0)
            ((= p 1) 1)
            ((< (rand-real) p) 1)
            (else 0)))))

    (define (make-binomial-generator n p)
      (unless (and (exact-integer? n) (>= n 0))
        (error 'make-binomial-generator "expected non-negative exact integer n" n))
      (unless (and (real? p) (<= 0 p 1))
        (error 'make-binomial-generator "probability p must be in [0, 1]" p))
      (let ((bgen (make-bernoulli-generator p)))
        (lambda ()
          (let loop ((i 0) (acc 0))
            (if (= i n)
                acc
                (loop (+ i 1) (+ acc (bgen))))))))

    (define (make-categorical-generator weight-vec)
      (unless (and (vector? weight-vec) (> (vector-length weight-vec) 0))
        (error 'make-categorical-generator "expected non-empty weight vector" weight-vec))
      (let* ((n (vector-length weight-vec))
             (cdf (make-vector n 0.0)))
        (let loop ((i 0) (total 0.0))
          (if (= i n)
              (begin
                (unless (> total 0.0)
                  (error 'make-categorical-generator "weight sum must be positive" weight-vec))
                (let ((rand-real (random-source-make-reals (current-random-source))))
                  (lambda ()
                    (let ((u (* (rand-real) total)))
                      (let bsearch ((lo 0) (hi (- n 1)))
                        (if (= lo hi)
                            lo
                            (let ((mid (quotient (+ lo hi) 2)))
                              (if (< u (vector-ref cdf mid))
                                  (bsearch lo mid)
                                  (bsearch (+ mid 1) hi)))))))))
              (let ((w (vector-ref weight-vec i)))
                (unless (and (real? w) (>= w 0))
                  (error 'make-categorical-generator "weights must be non-negative reals" w))
                (let ((next (+ total (inexact w))))
                  (vector-set! cdf i next)
                  (loop (+ i 1) next)))))))

    (define make-normal-generator
      (case-lambda
        (() (make-normal-generator 0.0 1.0))
        ((mean) (make-normal-generator mean 1.0))
        ((mean deviation)
         (unless (and (real? mean) (real? deviation) (>= deviation 0))
           (error 'make-normal-generator "invalid mean or deviation" mean deviation))
         ;; Box-Muller transform
         (let ((rand-real (random-source-make-reals (current-random-source)))
               (mu (inexact mean))
               (sigma (inexact deviation))
               (spare #f))
           (lambda ()
             (if spare
                 (let ((v spare))
                   (set! spare #f)
                   (+ mu (* sigma v)))
                 (let* ((u1 (rand-real))
                        (u2 (rand-real))
                        (r (sqrt (* -2.0 (log u1))))
                        (theta (* TWO-PI u2)))
                   (set! spare (* r (sin theta)))
                   (+ mu (* sigma (* r (cos theta)))))))))))

    (define (make-exponential-generator mean)
      (unless (and (real? mean) (> mean 0))
        (error 'make-exponential-generator "mean must be positive" mean))
      (let ((rand-real (random-source-make-reals (current-random-source)))
            (m (inexact mean)))
        (lambda () (* (- m) (log (rand-real))))))

    (define (make-geometric-generator p)
      (unless (and (real? p) (< 0 p) (<= p 1))
        (error 'make-geometric-generator "probability p must be in (0, 1]" p))
      (if (= p 1)
          (lambda () 1)
          (let ((rand-real (random-source-make-reals (current-random-source)))
                (log-q (log (- 1.0 (inexact p)))))
            (lambda ()
              (+ 1 (exact (floor (/ (log (rand-real)) log-q))))))))

    (define (make-poisson-generator L)
      (unless (and (real? L) (> L 0))
        (error 'make-poisson-generator "mean L must be positive" L))
      (let ((rand-real (random-source-make-reals (current-random-source)))
            (lam (inexact L)))
        (if (< lam 30.0)
            ;; Knuth algorithm
            (let ((exp-neg-l (exp (- lam))))
              (lambda ()
                (let loop ((k 0) (p 1.0))
                  (let ((p2 (* p (rand-real))))
                    (if (> p2 exp-neg-l)
                        (loop (+ k 1) p2)
                        k)))))
            ;; Rejection / Atkinson-style step-wise exponential sum
            (lambda ()
              (let loop ((k 0) (sum 0.0))
                (let ((next (+ sum (- (log (rand-real))))))
                  (if (< next lam)
                      (loop (+ k 1) next)
                      k)))))))

    (define make-zipf-generator
      (case-lambda
        ((N) (make-zipf-generator N 1.0 0.0))
        ((N s) (make-zipf-generator N s 0.0))
        ((N s q)
         (unless (and (exact-integer? N) (>= N 1))
           (error 'make-zipf-generator "N must be a positive exact integer" N))
         (unless (and (real? s) (real? q))
           (error 'make-zipf-generator "s and q must be real numbers" s q))
         (let ((weights (make-vector N 0.0)))
           (let loop ((k 1))
             (when (<= k N)
               (vector-set! weights (- k 1)
                            (/ 1.0 (expt (+ (inexact k) (inexact q)) (inexact s))))
               (loop (+ k 1))))
           (let ((cgen (make-categorical-generator weights)))
             (lambda () (+ 1 (cgen))))))))

    ;; ---- Geometric distributions ----

    (define (make-sphere-generator n)
      (unless (and (exact-integer? n) (>= n 0))
        (error 'make-sphere-generator "expected non-negative exact integer dimension" n))
      (let ((dim (+ n 1))
            (ngen (make-normal-generator 0.0 1.0)))
        (lambda ()
          (let loop ()
            (let ((v (make-vector dim 0.0))
                  (sum2 0.0))
              (let fill ((i 0))
                (when (< i dim)
                  (let ((x (ngen)))
                    (vector-set! v i x)
                    (set! sum2 (+ sum2 (* x x)))
                    (fill (+ i 1)))))
              (if (= sum2 0.0)
                  (loop)
                  (let ((inv (inexact (/ 1.0 (sqrt sum2)))))
                    (let scale ((i 0))
                      (when (< i dim)
                        (vector-set! v i (* (vector-ref v i) inv))
                        (scale (+ i 1))))
                    v)))))))

    (define (make-ellipsoid-generator axes)
      (unless (and (vector? axes) (> (vector-length axes) 0))
        (error 'make-ellipsoid-generator "expected non-empty vector of axes" axes))
      (let* ((dim (vector-length axes))
             (sgen (make-sphere-generator (- dim 1))))
        (lambda ()
          (let ((v (sgen)))
            (let loop ((i 0))
              (when (< i dim)
                (vector-set! v i (* (vector-ref v i) (inexact (vector-ref axes i))))
                (loop (+ i 1))))
            v))))

    (define (make-ball-generator dimensions)
      (let* ((axes (cond
                     ((and (exact-integer? dimensions) (> dimensions 0))
                      (make-vector dimensions 1.0))
                     ((and (vector? dimensions) (> (vector-length dimensions) 0))
                      dimensions)
                     (else
                      (error 'make-ball-generator "expected positive integer or non-empty vector" dimensions))))
             (dim (vector-length axes))
             (egen (make-ellipsoid-generator axes))
             (rand-real (random-source-make-reals (current-random-source)))
             (inv-dim (/ 1.0 (inexact dim))))
        (lambda ()
          (let ((v (egen))
                (r (expt (rand-real) inv-dim)))
            (let loop ((i 0))
              (when (< i dim)
                (vector-set! v i (* (vector-ref v i) r))
                (loop (+ i 1))))
            v))))

    ;; ---- Generator operations ----

    (define (gsampling . gens)
      (let ((active (list->vector gens))
            (count (length gens))
            (rand-int (random-source-make-integers (current-random-source))))
        (lambda ()
          (let loop ()
            (if (= count 0)
                (eof-object)
                (let* ((idx (rand-int count))
                       (val ((vector-ref active idx))))
                  (if (eof-object? val)
                      (begin
                        (set! count (- count 1))
                        (vector-set! active idx (vector-ref active count))
                        (loop))
                      val)))))))))
