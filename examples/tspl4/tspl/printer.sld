; TSPL4 Section 12.5, ported from (rnrs) to R7RS/NPL.
;
; R6RS put-string/put-char put the port first; R7RS write-string/write-char
; put it last.  R6RS bytevector literals print as #vu8(...); R7RS uses
; #u8(...).  The R6RS character names #\esc, #\page and #\vtab are spelled
; here with hexadecimal scalar values, since R7RS does not name them.
(define-library (tspl printer)
  (export put-datum write display)
  (import (scheme base) (scheme case-lambda))
  (begin
    ; Define these here to avoid confusing paren-balancers.
    (define lparen #\()
    (define rparen #\))

    ; wr is the driver, dispatching on the type of x.
    (define (wr x d? p)
      (cond
        ((symbol? x) (write-string (symbol->string x) p))
        ((pair? x) (wrpair x d? p))
        ((number? x) (write-string (number->string x) p))
        ((null? x) (write-string "()" p))
        ((boolean? x) (write-string (if x "#t" "#f") p))
        ((char? x) (if d? (write-char x p) (wrchar x p)))
        ((string? x) (if d? (write-string x p) (wrstring x p)))
        ((vector? x) (wrvector x d? p))
        ((bytevector? x) (wrbytevector x d? p))
        ((eof-object? x) (write-string "#<eof>" p))
        ((port? x) (write-string "#<port>" p))
        ((procedure? x) (write-string "#<procedure>" p))
        (else (write-string "#<unknown>" p))))

    ; wrpair handles pairs and nonempty lists.
    (define (wrpair x d? p)
      (write-char lparen p)
      (let loop ((x x))
        (wr (car x) d? p)
        (cond
          ((pair? (cdr x)) (write-char #\space p) (loop (cdr x)))
          ((null? (cdr x)))
          (else (write-string " . " p) (wr (cdr x) d? p))))
      (write-char rparen p))

    ; wrchar handles characters. Used only when d? is #f.
    (define (wrchar x p)
      (write-string "#\\" p)
      (cond
        ((assq x (list (cons #\alarm "alarm")
                       (cons #\backspace "backspace")
                       (cons #\delete "delete")
                       (cons #\x1b "esc")
                       (cons #\newline "newline")
                       (cons #\nul "nul")
                       (cons #\xc "page")
                       (cons #\return "return")
                       (cons #\space "space")
                       (cons #\tab "tab")
                       (cons #\xb "vtab")))
         => (lambda (a) (write-string (cdr a) p)))
        (else (write-char x p))))

    ; wrstring handles strings. Used only when d? is #f.
    (define (wrstring x p)
      (write-char #\" p)
      (let ((n (string-length x)))
        (do ((i 0 (+ i 1)))
            ((= i n))
          (let ((c (string-ref x i)))
            (case c
              ((#\alarm) (write-string "\\a" p))
              ((#\backspace) (write-string "\\b" p))
              ((#\newline) (write-string "\\n" p))
              ((#\xc) (write-string "\\f" p))
              ((#\return) (write-string "\\r" p))
              ((#\tab) (write-string "\\t" p))
              ((#\xb) (write-string "\\v" p))
              ((#\") (write-string "\\\"" p))
              ((#\\) (write-string "\\\\" p))
              (else (write-char c p))))))
      (write-char #\" p))

    (define (wrvector x d? p)
      (write-char #\# p)
      (let ((n (vector-length x)))
        (do ((i 0 (+ i 1)) (sep lparen #\space))
            ((= i n))
          (write-char sep p)
          (wr (vector-ref x i) d? p)))
      (write-char rparen p))

    (define (wrbytevector x d? p)
      (write-string "#u8" p)
      (let ((n (bytevector-length x)))
        (do ((i 0 (+ i 1)) (sep lparen #\space))
            ((= i n))
          (write-char sep p)
          (wr (bytevector-u8-ref x i) d? p)))
      (write-char rparen p))

    ; check-and-wr is called when the port is supplied.
    (define (check-and-wr who x d? p)
      (unless (and (output-port? p) (textual-port? p))
        (error (string-append (symbol->string who) ": invalid argument") p))
      (wr x d? p))

    ; put-datum calls wr with d? set to #f.
    (define (put-datum p x)
      (check-and-wr 'put-datum x #f p))

    ; write calls wr with d? set to #f.
    (define write
      (case-lambda
        ((x) (wr x #f (current-output-port)))
        ((x p) (check-and-wr 'write x #f p))))

    ; display calls wr with d? set to #t.
    (define display
      (case-lambda
        ((x) (wr x #t (current-output-port)))
        ((x p) (check-and-wr 'display x #t p))))))
