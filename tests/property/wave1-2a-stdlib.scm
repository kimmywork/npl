;; Property-based tests for Wave 1 & Wave 2A stdlib libraries:
;;   (npl random) / (srfi 27), (npl random generator) / (srfi 194),
;;   (npl json) / (srfi 180), (npl char-set) / (srfi 14),
;;   (npl ascii) / (srfi 175), (npl regexp) / (srfi 115).
(import (scheme base)
        (scheme inexact)
        (npl test)
        (npl test property)
        (srfi 27)
        (srfi 194)
        (srfi 180)
        (srfi 14)
        (srfi 175)
        (srfi 115))

(test-begin "pbt-wave1-2a-stdlib")

;; ------------------------------------------------------------------
;; 1. SRFI 27 / 194: PRNG state save/restore determinism & range bounds
;; ------------------------------------------------------------------
(test-property
  (lambda (seed-i seed-j raw-lo raw-width)
    (let* ((lo (- (modulo (abs raw-lo) 500) 250))
           (width (+ 1 (modulo (abs raw-width) 200)))
           (hi (+ lo width))
           (s1 (make-random-source))
           (s2 (make-random-source)))
      (random-source-pseudo-randomize! s1 (abs seed-i) (abs seed-j))
      (random-source-pseudo-randomize! s2 (abs seed-i) (abs seed-j))
      (let* ((saved (random-source-state-ref s1))
             (gen1 (with-random-source s1 (lambda () (make-random-integer-generator lo hi))))
             (gen2 (with-random-source s2 (lambda () (make-random-integer-generator lo hi))))
             (xs1 (let loop ((k 0) (acc '()))
                    (if (= k 12) (reverse acc) (loop (+ k 1) (cons (gen1) acc)))))
             (xs2 (let loop ((k 0) (acc '()))
                    (if (= k 12) (reverse acc) (loop (+ k 1) (cons (gen2) acc))))))
        ;; Restore s1 to saved state and replay
        (random-source-state-set! s1 saved)
        (let* ((gen1b (with-random-source s1 (lambda () (make-random-integer-generator lo hi))))
               (xs1b (let loop ((k 0) (acc '()))
                       (if (= k 12) (reverse acc) (loop (+ k 1) (cons (gen1b) acc)))))
               (all-in-range
                 (let loop ((xs xs1))
                   (or (null? xs)
                       (and (<= lo (car xs)) (< (car xs) hi) (loop (cdr xs)))))))
          (and all-in-range
               (equal? xs1 xs2)
               (equal? xs1 xs1b))))))
  (list (exact-integer-generator)
        (exact-integer-generator)
        (exact-integer-generator)
        (exact-integer-generator))
  80)

;; ------------------------------------------------------------------
;; 2. SRFI 194: clamp-real-number bounds/idempotency + sphere/ball norms
;; ------------------------------------------------------------------
(test-property
  (lambda (a b x seed)
    (let* ((lo (inexact (min a b)))
           (hi (inexact (+ (max a b) 1)))
           (xv (inexact x))
           (c1 (clamp-real-number lo hi xv))
           (c2 (clamp-real-number lo hi c1))
           (s (make-random-source)))
      (random-source-pseudo-randomize! s 7 (abs seed))
      (let* ((sp (with-random-source s (lambda () ((make-sphere-generator 2)))))
             (bl (with-random-source s (lambda () ((make-ball-generator 3)))))
             (sp-norm2 (+ (* (vector-ref sp 0) (vector-ref sp 0))
                          (* (vector-ref sp 1) (vector-ref sp 1))
                          (* (vector-ref sp 2) (vector-ref sp 2))))
             (bl-norm2 (+ (* (vector-ref bl 0) (vector-ref bl 0))
                          (* (vector-ref bl 1) (vector-ref bl 1))
                          (* (vector-ref bl 2) (vector-ref bl 2)))))
        (and (<= lo c1 hi)
             (= c1 c2)
             (if (and (<= lo xv) (<= xv hi)) (= c1 xv) #t)
             (< (abs (- sp-norm2 1.0)) 1e-6)
             (<= bl-norm2 (+ 1.0 1e-6))))))
  (list (exact-integer-generator)
        (exact-integer-generator)
        (exact-integer-generator)
        (exact-integer-generator))
  80)

;; ------------------------------------------------------------------
;; 3. SRFI 14: Char-set boolean algebra laws
;; ------------------------------------------------------------------
(test-property
  (lambda (s1 s2)
    (let* ((a (string->char-set s1))
           (b (string->char-set s2))
           (u-ab (char-set-union a b))
           (u-ba (char-set-union b a))
           (i-ab (char-set-intersection a b))
           (i-ba (char-set-intersection b a))
           (abs-a (char-set-intersection u-ab a))
           (dbl-comp (char-set-complement (char-set-complement a))))
      (let-values (((diff inter) (char-set-diff+intersection a b)))
        (and (char-set= u-ab u-ba)
             (char-set= i-ab i-ba)
             (char-set= abs-a a)
             (char-set= dbl-comp a)
             (char-set= (char-set-union diff inter) a)
             (char-set= (char-set-intersection diff inter) char-set:empty)
             (= (+ (char-set-size diff) (char-set-size inter))
                (char-set-size a))))))
  (list (string-generator)
        (string-generator))
  80)

;; ------------------------------------------------------------------
;; 4. SRFI 175: ASCII case folding, bracket involution, control/graphic
;; ------------------------------------------------------------------
(test-property
  (lambda (n)
    (let* ((cp (modulo (abs n) 128))
           (ch (integer->char cp))
           (up (ascii-upcase ch))
           (dn (ascii-downcase ch))
           (m1 (ascii-mirror-bracket ch)))
      (and (ascii-codepoint? cp)
           (ascii-char? ch)
           (char=? (ascii-upcase up) up)
           (char=? (ascii-downcase dn) dn)
           (ascii-ci=? ch up)
           (ascii-ci=? ch dn)
           (if m1
               (let ((m2 (ascii-mirror-bracket m1)))
                 (and (char? m2) (char=? m2 ch)))
               #t)
           (if (ascii-control? ch)
               (let ((g (ascii-control->graphic ch)))
                 (and (char? g)
                      (char=? (ascii-graphic->control g) ch)))
               #t))))
  (list (exact-integer-generator))
  128)

;; ------------------------------------------------------------------
;; 5. SRFI 115: Literal self-match & regexp-partition reconstruction
;; ------------------------------------------------------------------
(test-property
  (lambda (s)
    (let* ((re-lit (regexp s))
           (parts (regexp-partition '(+ numeric) s))
           (rebuilt (apply string-append parts)))
      (and (regexp-matches? re-lit s)
           (string=? rebuilt s))))
  (list (string-generator))
  80)

;; ------------------------------------------------------------------
;; 6. SRFI 180: JSON structured roundtrip
;; ------------------------------------------------------------------
(test-property
  (lambda (s n b)
    (let* ((obj (list (cons 'str s)
                      (cons 'num n)
                      (cons 'flag b)
                      (cons 'empty 'null)
                      (cons 'arr (vector n s (not b)))))
           (out (open-output-string)))
      (json-write obj out)
      (let ((back (json-read (open-input-string (get-output-string out)))))
        (equal? back obj))))
  (list (string-generator)
        (exact-integer-generator)
        (boolean-generator))
  80)

(test-end "pbt-wave1-2a-stdlib")
(finish-tests "pbt-wave1-2a-stdlib")
