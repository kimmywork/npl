;; Unit tests for (npl reader) — Dynamically Extensible Reader (including JS-in-Scheme).
(import (scheme base)
        (scheme eval)
        (scheme read)
        (scheme char)
        (npl test)
        (npl reader)
        (npl parse peg))

(test-begin "npl-reader-ext")

(test-assert "char-macro-and-scoping"
  (let ((rt (make-readtable)))
    (set-macro-character! rt #\@
      (lambda (port ch)
        (list 'at (read port))))
    (let* ((rt2 (copy-readtable rt))
           (got (read-with-readtable rt (open-input-string "(@foo 1 2)")))
           (has-m (procedure? (get-macro-character rt #\@)))
           (_ (remove-macro-character! rt2 #\@))
           (removed (not (get-macro-character rt2 #\@)))
           (plain (read (open-input-string "@foo"))))
      (and (readtable? rt)
           has-m
           removed
           (equal? got '((at foo) 1 2))
           (eq? plain '@foo)))))

(test-assert "hash-dispatch-js-in-scheme"
  ;; Build a real mini-JS parser using (npl parse peg) and attach it as #j{ ... }!
  ;; Supports: let <id> = <expr>; ... return <expr>; with + - * / and parens.
  (let* ((ws (peg-many (peg-char char-whitespace?)))
         (tok (lambda (p) (peg-map cadr (peg-seq ws p ws))))
         (ident (tok (peg-map string->symbol
                              (peg-capture (peg-seq (peg-char char-alphabetic?)
                                                    (peg-many (peg-char char-alphabetic?)))))))
         (num (tok (peg-map string->number
                            (peg-capture (peg-many1 (peg-char char-numeric?))))))
         (fold-ops
          (lambda (v)
            (let loop ((acc (car v)) (rest (cadr v)))
              (if (null? rest)
                  acc
                  (let* ((pair (car rest))
                         (op (string->symbol (car pair)))
                         (rhs (cadr pair)))
                    (loop (list op acc rhs) (cdr rest)))))))
         (js-grammar
          (make-peg-grammar 'prog
            (list
              (cons 'prog (peg-map (lambda (v) (list 'let* (car v) (cadr v)))
                                   (peg-seq (peg-many (peg-ref 'let-stmt))
                                            (peg-ref 'ret-stmt)
                                            ws (peg-eof))))
              (cons 'let-stmt (peg-map (lambda (v) (list (cadr v) (list-ref v 3)))
                                       (peg-seq (tok (peg-lit "let"))
                                                ident
                                                (tok (peg-lit "="))
                                                (peg-ref 'expr)
                                                (tok (peg-lit ";")))))
              (cons 'ret-stmt (peg-map (lambda (v) (cadr v))
                                       (peg-seq (tok (peg-lit "return"))
                                                (peg-ref 'expr)
                                                (tok (peg-lit ";")))))
              (cons 'expr (peg-map fold-ops
                                   (peg-seq (peg-ref 'term)
                                            (peg-many (peg-seq (tok (peg-alt (peg-lit "+") (peg-lit "-")))
                                                               (peg-ref 'term))))))
              (cons 'term (peg-map fold-ops
                                   (peg-seq (peg-ref 'atom)
                                            (peg-many (peg-seq (tok (peg-alt (peg-lit "*") (peg-lit "/")))
                                                               (peg-ref 'atom))))))
              (cons 'atom (peg-alt num
                                   ident
                                   (peg-map cadr (peg-seq (tok (peg-lit "("))
                                                          (peg-ref 'expr)
                                                          (tok (peg-lit ")")))))))))
         (read-braced
          (lambda (port)
            (let ((open (read-char port)))
              (unless (eqv? open #\{)
                (error 'js-reader "expected '{' after #j" open))
              (let ((out (open-output-string)))
                (let loop ((depth 1))
                  (let ((c (read-char port)))
                    (cond
                      ((eof-object? c) (error 'js-reader "unterminated #j{...}"))
                      ((char=? c #\{) (write-char c out) (loop (+ depth 1)))
                      ((char=? c #\})
                       (if (= depth 1)
                           (get-output-string out)
                           (begin (write-char c out) (loop (- depth 1)))))
                      (else (write-char c out) (loop depth)))))))))
         (rt (make-readtable)))
    (set-dispatch-macro-character! rt #\j
      (lambda (port ch)
        (let* ((src (read-braced port))
               (ast (peg-parse js-grammar src)))
          (if (peg-error? ast)
              (error 'js-reader "JS syntax error" (peg-error-pos ast) (peg-error-expected ast))
              ast))))
    (let* ((has-dm (procedure? (get-dispatch-macro-character rt #\j)))
           (form (with-readtable rt
                   (lambda ()
                     (read (open-input-string
                             "(+ 1 #j{ let x = 10; let y = x * 4 + 1; return y; })")))))
           (val (eval form (environment '(scheme base))))
           (_ (remove-dispatch-macro-character! rt #\j))
           (removed (not (get-dispatch-macro-character rt #\j))))
      (and has-dm
           removed
           (equal? form '(+ 1 (let* ((x 10) (y (+ (* x 4) 1))) y)))
           (= val 42)))))

(test-assert "custom-whole-datum-reader-and-current-readtable"
  (let ((rt (make-readtable)))
    (set-readtable-reader! rt
      (lambda (port)
        (let ((line (read-line port)))
          (if (eof-object? line) line (list 'raw-line line)))))
    (let ((prev (current-readtable)))
      (current-readtable rt)
      (let* ((has-r (procedure? (readtable-reader rt)))
             (res (read (open-input-string "hello custom world"))))
        (current-readtable prev)
        (and has-r
             (equal? res '(raw-line "hello custom world")))))))


(test-assert "with-readtable-dynamic-unwind-and-nesting"
  (let ((rt1 (make-readtable))
        (rt2 (make-readtable))
        (before (current-readtable)))
    (set-macro-character! rt1 #\@ (lambda (p c) (list 'outer (read p))))
    (set-macro-character! rt2 #\@ (lambda (p c) (list 'inner (read p))))
    (let* ((nested
             (with-readtable rt1
               (lambda ()
                 (let ((a (read (open-input-string "@1")))
                       (b (with-readtable rt2
                            (lambda () (read (open-input-string "@2")))))
                       (c (read (open-input-string "@3"))))
                   (list a b c)))))
           (caught
             (guard (e (else #t))
               (with-readtable rt1
                 (lambda () (error "reader-unwind")))
               #f)))
      (and (equal? nested '((outer 1) (inner 2) (outer 3)))
           caught
           (eq? (current-readtable) before)))))

(test-assert "reader-type-error-guards"
  (and (guard (e (else #t)) (current-readtable 123) #f)
       (guard (e (else #t)) (copy-readtable "not-rt") #f)
       (guard (e (else #t)) (set-macro-character! 'bad #\@ (lambda (p c) c)) #f)))

(test-end "npl-reader-ext")
(finish-tests "npl-reader-ext")
