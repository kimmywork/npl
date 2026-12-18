;; (npl decimal) — Arbitrary-precision exact decimal (BigDecimal) arithmetic.
;;
;; Representation: exact integer coefficient * 10^(-scale), with scale >= 0.
;; Zero inexact / floating-point operations are ever used; all inexact
;; inputs are rejected. <decimal> values are immutable and thread-safe.
(define-library (npl decimal)
  (export decimal? make-decimal decimal-coefficient decimal-scale
          string->decimal decimal->string
          decimal-add decimal-sub decimal-mul
          decimal-negate decimal-abs
          decimal-compare decimal=? decimal-zero? decimal-sign
          decimal-quantize decimal-divide
          decimal->exact-rational rational->decimal
          decimal->exact-integer integer->decimal)
  (import (scheme base)
          (scheme case-lambda))
  (begin
    (define MAX-EXPONENT 10000)

    (define-record-type <decimal>
      (%make-decimal coeff scale)
      decimal?
      (coeff decimal-coefficient)
      (scale decimal-scale))

    (define (check-decimal d who)
      (unless (decimal? d)
        (error (string-append who ": expected decimal") d)))

    (define (check-exact-int n who)
      (unless (exact-integer? n)
        (error (string-append who ": expected exact integer (inexact rejected)") n)))

    (define (check-scale s who)
      (unless (and (exact-integer? s) (>= s 0))
        (error (string-append who ": expected non-negative exact integer scale") s)))

    (define (make-decimal coeff scale)
      (check-exact-int coeff "make-decimal")
      (check-scale scale "make-decimal")
      (%make-decimal coeff scale))

    (define (integer->decimal n)
      (check-exact-int n "integer->decimal")
      (%make-decimal n 0))

    (define (check-rounding-mode mode who)
      (unless (memq mode '(half-even half-up half-down floor ceiling truncate unnecessary))
        (error (string-append who ": unknown rounding mode") mode)))

    ;; Exact integer division with 7 rounding modes:
    ;; Computes round(num / den) where den > 0, num exact integer.
    (define (round-quotient num den mode who)
      (check-rounding-mode mode who)
      (let* ((neg? (< num 0))
             (anum (if neg? (- num) num))
             (q (quotient anum den))
             (r (remainder anum den)))
        (if (= r 0)
            (if neg? (- q) q)
            (let ((inc?
                    (cond
                      ((eq? mode 'unnecessary)
                       (error (string-append who ": rounding required under 'unnecessary mode") num den))
                      ((eq? mode 'truncate) #f)
                      ((eq? mode 'floor)    neg?)
                      ((eq? mode 'ceiling)  (not neg?))
                      ((eq? mode 'half-up)  (>= (* r 2) den))
                      ((eq? mode 'half-down) (> (* r 2) den))
                      ((eq? mode 'half-even)
                       (let ((cmp (- (* r 2) den)))
                         (or (> cmp 0) (and (= cmp 0) (odd? q)))))
                      (else
                       (error (string-append who ": unknown rounding mode") mode)))))
              (let ((mag (if inc? (+ q 1) q)))
                (if neg? (- mag) mag))))))

    ;; ---- Strict Parser & Formatter ----
    (define (digit-val c)
      (let ((cp (char->integer c)))
        (if (and (>= cp 48) (<= cp 57)) (- cp 48) -1)))

    (define (string->decimal str)
      (unless (string? str)
        (error "string->decimal: expected string" str))
      (let ((len (string-length str)))
        (when (= len 0)
          (error "string->decimal: empty string"))
        (let ((i 0) (sign 1) (coeff 0) (frac-digits 0) (has-digits #f) (exp-val 0))
          ;; Optional leading sign
          (let ((c0 (string-ref str 0)))
            (cond
              ((char=? c0 #\+) (set! i 1))
              ((char=? c0 #\-) (set! sign -1) (set! i 1))))
          ;; Integer part
          (let iloop ()
            (when (< i len)
              (let ((d (digit-val (string-ref str i))))
                (when (>= d 0)
                  (set! has-digits #t)
                  (set! coeff (+ (* coeff 10) d))
                  (set! i (+ i 1))
                  (iloop)))))
          ;; Optional fractional part
          (when (and (< i len) (char=? (string-ref str i) #\.))
            (set! i (+ i 1))
            (let floop ()
              (when (< i len)
                (let ((d (digit-val (string-ref str i))))
                  (when (>= d 0)
                    (set! has-digits #t)
                    (set! coeff (+ (* coeff 10) d))
                    (set! frac-digits (+ frac-digits 1))
                    (set! i (+ i 1))
                    (floop))))))
          (unless has-digits
            (error "string->decimal: invalid decimal syntax" str))
          ;; Optional exponent
          (when (and (< i len)
                     (or (char=? (string-ref str i) #\e)
                         (char=? (string-ref str i) #\E)))
            (set! i (+ i 1))
            (let ((esign 1) (ehas #f))
              (when (< i len)
                (cond
                  ((char=? (string-ref str i) #\+) (set! i (+ i 1)))
                  ((char=? (string-ref str i) #\-) (set! esign -1) (set! i (+ i 1)))))
              (let eloop ()
                (when (< i len)
                  (let ((d (digit-val (string-ref str i))))
                    (when (>= d 0)
                      (set! ehas #t)
                      (set! exp-val (+ (* exp-val 10) d))
                      (when (> exp-val MAX-EXPONENT)
                        (error "string->decimal: exponent exceeds safety bound" str))
                      (set! i (+ i 1))
                      (eloop)))))
              (unless ehas
                (error "string->decimal: missing exponent digits" str))
              (set! exp-val (* esign exp-val))))
          (unless (= i len)
            (error "string->decimal: trailing invalid characters" str))
          ;; Net scale = frac-digits - exp-val
          (let ((net-scale (- frac-digits exp-val)))
            (when (> (abs net-scale) MAX-EXPONENT)
              (error "string->decimal: resulting scale exceeds safety bound" str))
            (if (>= net-scale 0)
                (%make-decimal (* sign coeff) net-scale)
                (%make-decimal (* sign coeff (expt 10 (- net-scale))) 0))))))

    (define (format-decimal-plain d)
      (let* ((c (decimal-coefficient d))
             (s (decimal-scale d))
             (neg? (< c 0))
             (digits (number->string (if neg? (- c) c)))
             (dlen (string-length digits))
             (prefix (if neg? "-" "")))
        (cond
          ((= s 0)
           (string-append prefix digits))
          ((<= dlen s)
           (string-append prefix "0." (make-string (- s dlen) #\0) digits))
          (else
           (let ((split (- dlen s)))
             (string-append prefix
                            (substring digits 0 split)
                            "."
                            (substring digits split dlen)))))))

    (define decimal->string
      (case-lambda
        ((d)
         (check-decimal d "decimal->string")
         (format-decimal-plain d))
        ((d scale)
         (decimal->string d scale 'unnecessary))
        ((d scale mode)
         (check-decimal d "decimal->string")
         (format-decimal-plain (decimal-quantize d scale mode)))))

    ;; ---- Arithmetic & Comparisons ----
    (define (decimal-add a b)
      (check-decimal a "decimal-add")
      (check-decimal b "decimal-add")
      (let ((sa (decimal-scale a))
            (sb (decimal-scale b)))
        (cond
          ((= sa sb)
           (%make-decimal (+ (decimal-coefficient a) (decimal-coefficient b)) sa))
          ((> sa sb)
           (%make-decimal (+ (decimal-coefficient a)
                             (* (decimal-coefficient b) (expt 10 (- sa sb))))
                          sa))
          (else
           (%make-decimal (+ (* (decimal-coefficient a) (expt 10 (- sb sa)))
                             (decimal-coefficient b))
                          sb)))))

    (define (decimal-negate a)
      (check-decimal a "decimal-negate")
      (%make-decimal (- (decimal-coefficient a)) (decimal-scale a)))

    (define (decimal-sub a b)
      (check-decimal a "decimal-sub")
      (check-decimal b "decimal-sub")
      (decimal-add a (decimal-negate b)))

    (define (decimal-abs a)
      (check-decimal a "decimal-abs")
      (%make-decimal (abs (decimal-coefficient a)) (decimal-scale a)))

    (define (decimal-mul a b)
      (check-decimal a "decimal-mul")
      (check-decimal b "decimal-mul")
      (%make-decimal (* (decimal-coefficient a) (decimal-coefficient b))
                     (+ (decimal-scale a) (decimal-scale b))))

    (define (decimal-zero? a)
      (check-decimal a "decimal-zero?")
      (= (decimal-coefficient a) 0))

    (define (decimal-sign a)
      (check-decimal a "decimal-sign")
      (let ((c (decimal-coefficient a)))
        (cond ((< c 0) -1) ((> c 0) 1) (else 0))))

    (define (decimal-compare a b)
      (check-decimal a "decimal-compare")
      (check-decimal b "decimal-compare")
      (let* ((sa (decimal-scale a))
             (sb (decimal-scale b))
             (ca (if (< sa sb) (* (decimal-coefficient a) (expt 10 (- sb sa))) (decimal-coefficient a)))
             (cb (if (< sb sa) (* (decimal-coefficient b) (expt 10 (- sa sb))) (decimal-coefficient b))))
        (cond ((< ca cb) -1) ((> ca cb) 1) (else 0))))

    (define (decimal=? a b)
      (= (decimal-compare a b) 0))

    (define decimal-quantize
      (case-lambda
        ((d target-scale) (decimal-quantize d target-scale 'half-even))
        ((d target-scale mode)
         (check-decimal d "decimal-quantize")
         (check-scale target-scale "decimal-quantize")
         (check-rounding-mode mode "decimal-quantize")
         (let ((s (decimal-scale d))
               (c (decimal-coefficient d)))
           (cond
             ((= s target-scale) d)
             ((< s target-scale)
              (%make-decimal (* c (expt 10 (- target-scale s))) target-scale))
             (else
              (%make-decimal (round-quotient c (expt 10 (- s target-scale)) mode "decimal-quantize")
                             target-scale)))))))

    (define decimal-divide
      (case-lambda
        ((a b scale) (decimal-divide a b scale 'half-even))
        ((a b scale mode)
         (check-decimal a "decimal-divide")
         (check-decimal b "decimal-divide")
         (check-scale scale "decimal-divide")
         (check-rounding-mode mode "decimal-divide")
         (when (= (decimal-coefficient b) 0)
           (error "decimal-divide: division by zero"))
         ;; (ca * 10^-sa) / (cb * 10^-sb) = (ca * 10^(scale + sb - sa)) / cb * 10^-scale
         (let* ((ca (decimal-coefficient a))
                (cb (decimal-coefficient b))
                (shift (+ scale (- (decimal-scale b) (decimal-scale a))))
                (num (if (>= shift 0) (* ca (expt 10 shift)) ca))
                (den (if (>= shift 0) cb (* cb (expt 10 (- shift))))))
           (if (< den 0)
               (%make-decimal (round-quotient (- num) (- den) mode "decimal-divide") scale)
               (%make-decimal (round-quotient num den mode "decimal-divide") scale))))))

    ;; ---- Exact Rational / Integer Conversions ----
    (define (decimal->exact-rational d)
      (check-decimal d "decimal->exact-rational")
      (/ (decimal-coefficient d) (expt 10 (decimal-scale d))))

    (define rational->decimal
      (case-lambda
        ((r scale) (rational->decimal r scale 'half-even))
        ((r scale mode)
         (unless (and (rational? r) (exact? r))
           (error "rational->decimal: expected exact rational (inexact rejected)" r))
         (check-scale scale "rational->decimal")
         (check-rounding-mode mode "rational->decimal")
         (let* ((num (* (numerator r) (expt 10 scale)))
                (den (denominator r)))
           (%make-decimal (round-quotient num den mode "rational->decimal") scale)))))

    (define decimal->exact-integer
      (case-lambda
        ((d) (decimal->exact-integer d 'unnecessary))
        ((d mode)
         (check-decimal d "decimal->exact-integer")
         (decimal-coefficient (decimal-quantize d 0 mode)))))))
