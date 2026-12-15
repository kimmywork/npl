;; (npl ascii) — SRFI 175 ASCII character library.
(define-library (npl ascii)
  (export ascii-codepoint?
          ascii-char?
          ascii-bytevector?
          ascii-string?
          ascii-control?
          ascii-non-control?
          ascii-whitespace?
          ascii-space-or-tab?
          ascii-other-graphic?
          ascii-upper-case?
          ascii-lower-case?
          ascii-alphabetic?
          ascii-alphanumeric?
          ascii-numeric?
          ascii-digit-value
          ascii-upper-case-value
          ascii-lower-case-value
          ascii-nth-digit
          ascii-nth-upper-case
          ascii-nth-lower-case
          ascii-upcase
          ascii-downcase
          ascii-control->graphic
          ascii-graphic->control
          ascii-mirror-bracket
          ascii-ci=?
          ascii-ci<?
          ascii-ci>?
          ascii-ci<=?
          ascii-ci>=?
          ascii-string-ci=?
          ascii-string-ci<?
          ascii-string-ci>?
          ascii-string-ci<=?
          ascii-string-ci>=?)
  (import (scheme base))
  (begin
    (define (ensure-int x)
      (if (char? x) (char->integer x) x))

    (define (ascii-codepoint? x)
      (and (exact-integer? x) (<= 0 x #x7F)))

    (define (ascii-char? x)
      (and (char? x) (<= 0 (char->integer x) #x7F)))

    (define (ascii-bytevector? x)
      (and (bytevector? x)
           (let ((len (bytevector-length x)))
             (let loop ((i 0))
               (or (= i len)
                   (and (< (bytevector-u8-ref x i) #x80)
                        (loop (+ i 1))))))))

    (define (ascii-string? x)
      (and (string? x)
           (let ((len (string-length x)))
             (let loop ((i 0))
               (or (= i len)
                   (and (< (char->integer (string-ref x i)) #x80)
                        (loop (+ i 1))))))))

    (define (ascii-control? x)
      (let ((cc (ensure-int x)))
        (and (exact-integer? cc)
             (or (<= 0 cc #x1F) (= cc #x7F)))))

    (define (ascii-non-control? x)
      (let ((cc (ensure-int x)))
        (and (exact-integer? cc) (<= #x20 cc #x7E))))

    (define (ascii-whitespace? x)
      (let ((cc (ensure-int x)))
        (and (exact-integer? cc)
             (or (= cc #x20) (<= #x09 cc #x0D)))))

    (define (ascii-space-or-tab? x)
      (let ((cc (ensure-int x)))
        (and (exact-integer? cc)
             (or (= cc #x20) (= cc #x09)))))

    (define (ascii-upper-case? x)
      (let ((cc (ensure-int x)))
        (and (exact-integer? cc) (<= #x41 cc #x5A))))

    (define (ascii-lower-case? x)
      (let ((cc (ensure-int x)))
        (and (exact-integer? cc) (<= #x61 cc #x7A))))

    (define (ascii-alphabetic? x)
      (or (ascii-upper-case? x) (ascii-lower-case? x)))

    (define (ascii-numeric? x)
      (let ((cc (ensure-int x)))
        (and (exact-integer? cc) (<= #x30 cc #x39))))

    (define (ascii-alphanumeric? x)
      (or (ascii-alphabetic? x) (ascii-numeric? x)))

    (define (ascii-other-graphic? x)
      (let ((cc (ensure-int x)))
        (and (exact-integer? cc)
             (<= #x21 cc #x7E)
             (not (ascii-alphanumeric? cc)))))

    (define (ascii-digit-value x limit)
      (let ((cc (ensure-int x)))
        (and (exact-integer? cc)
             (<= #x30 cc #x39)
             (let ((v (- cc #x30)))
               (and (< v limit) v)))))

    (define (ascii-upper-case-value x offset limit)
      (let ((cc (ensure-int x)))
        (and (exact-integer? cc)
             (<= #x41 cc #x5A)
             (let ((v (- cc #x41)))
               (and (< v limit) (+ v offset))))))

    (define (ascii-lower-case-value x offset limit)
      (let ((cc (ensure-int x)))
        (and (exact-integer? cc)
             (<= #x61 cc #x7A)
             (let ((v (- cc #x61)))
               (and (< v limit) (+ v offset))))))

    (define (ascii-nth-digit n)
      (and (exact-integer? n) (<= 0 n 9) (integer->char (+ #x30 n))))

    (define (ascii-nth-upper-case n)
      (integer->char (+ #x41 (modulo n 26))))

    (define (ascii-nth-lower-case n)
      (integer->char (+ #x61 (modulo n 26))))

    (define (ascii-upcase x)
      (if (char? x)
          (if (ascii-lower-case? x) (integer->char (- (char->integer x) 32)) x)
          (if (ascii-lower-case? x) (- x 32) x)))

    (define (ascii-downcase x)
      (if (char? x)
          (if (ascii-upper-case? x) (integer->char (+ (char->integer x) 32)) x)
          (if (ascii-upper-case? x) (+ x 32) x)))

    (define (ascii-control->graphic x)
      (let* ((is-ch (char? x))
             (cc (ensure-int x)))
        (cond
          ((not (exact-integer? cc)) #f)
          ((<= 0 cc #x1F) (if is-ch (integer->char (+ cc #x40)) (+ cc #x40)))
          ((= cc #x7F) (if is-ch #\? #x3F))
          (else #f))))

    (define (ascii-graphic->control x)
      (let* ((is-ch (char? x))
             (cc (ensure-int x)))
        (cond
          ((not (exact-integer? cc)) #f)
          ((<= #x40 cc #x5F) (if is-ch (integer->char (- cc #x40)) (- cc #x40)))
          ((= cc #x3F) (if is-ch (integer->char #x7F) #x7F))
          (else #f))))

    (define (ascii-mirror-bracket x)
      (let* ((is-ch (char? x))
             (cc (ensure-int x))
             (m (case cc
                  ((#x28) #x29) ((#x29) #x28)
                  ((#x3C) #x3E) ((#x3E) #x3C)
                  ((#x5B) #x5D) ((#x5D) #x5B)
                  ((#x7B) #x7D) ((#x7D) #x7B)
                  (else #f))))
        (and m (if is-ch (integer->char m) m))))

    (define (ci-norm x)
      (ascii-downcase (ensure-int x)))

    (define (ascii-ci=? a b) (= (ci-norm a) (ci-norm b)))
    (define (ascii-ci<? a b) (< (ci-norm a) (ci-norm b)))
    (define (ascii-ci>? a b) (> (ci-norm a) (ci-norm b)))
    (define (ascii-ci<=? a b) (<= (ci-norm a) (ci-norm b)))
    (define (ascii-ci>=? a b) (>= (ci-norm a) (ci-norm b)))

    (define (ascii-string-cmp a b)
      (let ((la (string-length a))
            (lb (string-length b)))
        (let loop ((i 0))
          (cond
            ((and (= i la) (= i lb)) 0)
            ((= i la) -1)
            ((= i lb) 1)
            (else
             (let ((ca (ci-norm (string-ref a i)))
                   (cb (ci-norm (string-ref b i))))
               (cond
                 ((< ca cb) -1)
                 ((> ca cb) 1)
                 (else (loop (+ i 1))))))))))

    (define (ascii-string-ci=? a b) (= (ascii-string-cmp a b) 0))
    (define (ascii-string-ci<? a b) (< (ascii-string-cmp a b) 0))
    (define (ascii-string-ci>? a b) (> (ascii-string-cmp a b) 0))
    (define (ascii-string-ci<=? a b) (<= (ascii-string-cmp a b) 0))
    (define (ascii-string-ci>=? a b) (>= (ascii-string-cmp a b) 0))))
