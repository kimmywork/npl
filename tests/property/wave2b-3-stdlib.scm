;; Property-based tests for Wave 2B & Wave 3 stdlib libraries:
;;   (srfi 275 *), (srfi 181), (srfi 192),
;;   (npl parse peg), (npl parse lalr), (npl reader).
(import (scheme base)
        (scheme cxr)
        (scheme char)
        (scheme read)
        (npl test)
        (npl test property)
        (srfi 275 path)
        (srfi 275 utils)
        (srfi 275 iri)
        (srfi 275 uri)
        (srfi 275 normalize)
        (srfi 181)
        (srfi 192)
        (npl parse peg)
        (npl parse lalr)
        (npl reader))

(test-begin "pbt-wave2b-3-stdlib")

;; ------------------------------------------------------------------
;; 1. SRFI 275: Percent-encoding roundtrip & dot-segment idempotency
;; ------------------------------------------------------------------
(test-property
  (lambda (s)
    (let ((enc (encode-string s)))
      (string=? (decode-string enc) s)))
  (list (string-generator))
  80)

(test-property
  (lambda (n1 n2 n3 n4)
    (let* ((vocab '#("a" "b" "c" "." ".." "dir" "x"))
           (pick (lambda (k) (vector-ref vocab (modulo (abs k) (vector-length vocab)))))
           (raw (string-append "/" (pick n1) "/" (pick n2) "/" (pick n3) "/" (pick n4)))
           (p (string->path raw))
           (r1 (remove-dot-segments p))
           (r2 (remove-dot-segments r1))
           (segs (path-segments r1)))
      (and (path=? r1 r2)
           (not (member "." segs))
           (not (member ".." segs)))))
  (list (exact-integer-generator)
        (exact-integer-generator)
        (exact-integer-generator)
        (exact-integer-generator))
  80)

(test-property
  (lambda (n)
    (let* ((seg (string-append "café-" (number->string (modulo (abs n) 1000))))
           (i (string->iri (string-append "HTTP://EXAMPLE.COM/a/b/../" seg "?q=%7e1")))
           (u (iri->uri i))
           (i-back (uri->iri u))
           (nc1 (normalize-uri-case u))
           (nc2 (normalize-uri-case nc1))
           (ne1 (normalize-uri-escape u))
           (ne2 (normalize-uri-escape ne1))
           (np1 (normalize-uri-path u))
           (np2 (normalize-uri-path np1)))
      (and (iri=? (normalize-iri-case i-back) (normalize-iri-case i))
           (iri=? (uri->iri (iri->uri i-back)) i-back)
           (uri=? nc1 nc2)
           (uri=? ne1 ne2)
           (uri=? np1 np2))))
  (list (exact-integer-generator))
  60)

;; ------------------------------------------------------------------
;; 2. SRFI 181 / 192: UTF-8 & UTF-16 transcoder roundtrip + random seek
;; ------------------------------------------------------------------
(test-property
  (lambda (s)
    (let* ((t8 (make-transcoder (utf-8-codec) 'none 'raise))
           (t16 (make-transcoder (utf-16-codec) 'none 'raise))
           (b8 (string->bytevector s t8))
           (b16 (string->bytevector s t16)))
      (and (string=? (bytevector->string b8 t8) s)
           (string=? (bytevector->string b16 t16) s))))
  (list (string-generator))
  80)

(test-property
  (lambda (bv raw-pos)
    (let* ((len (bytevector-length bv))
           (pos (modulo (abs raw-pos) (+ len 1)))
           (cur 0)
           (p (make-custom-binary-input-port
                "pbt-mem-in"
                (lambda (dst start count)
                  (let* ((avail (- len cur))
                         (n (min avail count)))
                    (let loop ((i 0))
                      (when (< i n)
                        (bytevector-u8-set! dst (+ start i) (bytevector-u8-ref bv (+ cur i)))
                        (loop (+ i 1))))
                    (set! cur (+ cur n))
                    n))
                (lambda () cur)
                (lambda (np)
                  (if (and (exact-integer? np) (<= 0 np len))
                      (begin (set! cur np) #t)
                      #f))
                #f)))
      (set-port-position! p pos)
      (let* ((got-pos (port-position p))
             (got-byte (read-u8 p)))
        (close-port p)
        (and (= got-pos pos)
             (if (= pos len)
                 (eof-object? got-byte)
                 (= got-byte (bytevector-u8-ref bv pos)))))))
  (list (bytevector-generator)
        (exact-integer-generator))
  80)

;; ------------------------------------------------------------------
;; 3. Wave 3: PEG vs LALR vs Scheme reference differential arithmetic
;; ------------------------------------------------------------------
(define pbt-peg-arith
  (let ((num (peg-map string->number (peg-capture (peg-many1 (peg-char char-numeric?))))))
    (make-peg-grammar 'expr
      (list
        (cons 'expr (peg-map (lambda (v)
                               (let loop ((acc (car v)) (rs (cadr v)))
                                 (if (null? rs) acc
                                     (let ((op (caar rs)) (rhs (cadar rs)))
                                       (loop (if (string=? op "+") (+ acc rhs) (- acc rhs))
                                             (cdr rs))))))
                             (peg-seq (peg-ref 'term)
                                      (peg-many (peg-seq (peg-alt (peg-lit "+") (peg-lit "-"))
                                                         (peg-ref 'term))))))
        (cons 'term (peg-map (lambda (v)
                               (let loop ((acc (car v)) (rs (cadr v)))
                                 (if (null? rs) acc
                                     (loop (* acc (cadar rs)) (cdr rs)))))
                             (peg-seq (peg-ref 'atom)
                                      (peg-many (peg-seq (peg-lit "*") (peg-ref 'atom))))))
        (cons 'atom (peg-alt num
                             (peg-map cadr (peg-seq (peg-lit "(")
                                                    (peg-ref 'expr)
                                                    (peg-lit ")")))))))))

(define pbt-lalr-arith
  (make-lalr-parser
    '(num + - * lparen rparen)
    (list
      (list 'expr '(expr + expr) (lambda (a _ b) (+ a b)))
      (list 'expr '(expr - expr) (lambda (a _ b) (- a b)))
      (list 'expr '(expr * expr) (lambda (a _ b) (* a b)))
      (list 'expr '(lparen expr rparen) (lambda (_ e __) e))
      (list 'expr '(num) (lambda (n) n)))
    '((left + -)
      (left *))))

(define (tokenize-arith str)
  (let ((n (string-length str)))
    (let loop ((i 0) (acc '()))
      (if (>= i n)
          (reverse acc)
          (let ((c (string-ref str i)))
            (cond
              ((char-numeric? c)
               (let dloop ((j i))
                 (if (and (< j n) (char-numeric? (string-ref str j)))
                     (dloop (+ j 1))
                     (loop j (cons (make-lalr-token 'num (string->number (substring str i j))) acc)))))
              ((char=? c #\+) (loop (+ i 1) (cons '+ acc)))
              ((char=? c #\-) (loop (+ i 1) (cons '- acc)))
              ((char=? c #\*) (loop (+ i 1) (cons '* acc)))
              ((char=? c #\() (loop (+ i 1) (cons 'lparen acc)))
              ((char=? c #\)) (loop (+ i 1) (cons 'rparen acc)))
              (else (loop (+ i 1) acc))))))))

(define (run-lalr-arith str)
  (let ((toks (tokenize-arith str)))
    (lalr-parse pbt-lalr-arith
      (lambda ()
        (if (null? toks)
            'eof
            (let ((t (car toks)))
              (set! toks (cdr toks))
              t))))))

(test-property
  (lambda (r1 r2 r3 r4 op1 op2)
    (let* ((a (modulo (abs r1) 50))
           (b (modulo (abs r2) 50))
           (c (modulo (abs r3) 50))
           (d (modulo (abs r4) 50))
           (s1 (if (even? op1) "+" "-"))
           (f1 (if (even? op1) + -))
           (s2 (if (even? op2) "+" "-"))
           (f2 (if (even? op2) + -))
           ;; Expression: (a <op1> b) * c <op2> d * a
           (expr (string-append "(" (number->string a) s1 (number->string b) ")*"
                                (number->string c) s2 (number->string d) "*" (number->string a)))
           (expected (f2 (* (f1 a b) c) (* d a)))
           (v-peg (peg-parse pbt-peg-arith expr))
           (v-lalr (run-lalr-arith expr)))
      (and (= v-peg expected)
           (= v-lalr expected))))
  (list (exact-integer-generator)
        (exact-integer-generator)
        (exact-integer-generator)
        (exact-integer-generator)
        (exact-integer-generator)
        (exact-integer-generator))
  80)

;; ------------------------------------------------------------------
;; 4. Wave 3: Readtable copy isolation invariant
;; ------------------------------------------------------------------
(test-property
  (lambda (n)
    (let* ((k (modulo (abs n) 1000))
           (rt1 (make-readtable)))
      (set-macro-character! rt1 #\@ (lambda (port ch) (list 'orig (read port))))
      (let ((rt2 (copy-readtable rt1)))
        (set-macro-character! rt2 #\@ (lambda (port ch) (list 'copy (read port))))
        (let ((r1 (read-with-readtable rt1 (open-input-string (string-append "@" (number->string k)))))
              (r2 (read-with-readtable rt2 (open-input-string (string-append "@" (number->string k))))))
          (and (equal? r1 (list 'orig k))
               (equal? r2 (list 'copy k)))))))
  (list (exact-integer-generator))
  40)

(test-end "pbt-wave2b-3-stdlib")
(finish-tests "pbt-wave2b-3-stdlib")
