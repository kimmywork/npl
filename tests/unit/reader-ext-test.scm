;; Unit tests for (npl reader) — Dynamically Extensible Reader (including JS-in-Scheme).
(import (scheme base)
        (scheme cxr)
        (scheme eval)
        (scheme read)
        (scheme char)
        (npl keyword)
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

(test-assert "define-reader-directive-extensible"
  (begin
    ;; 1. State-mutating directive: #!strict-mode enables colon-keyword + custom state flag
    (define-reader-directive (strict-mode st port)
      (reader-state-colon-keyword-set! st #t)
      (reader-state-set! st 'strict? #t)
      (reader-skip))
    ;; 2. Value-producing directive: #!magic -> 'abracadabra
    (define-reader-directive (magic st port)
      'abracadabra)
    ;; 3. Parameterized directive: #!(repeat n val) -> list of n copies of val
    (define-reader-directive (repeat st port args)
      (let ((n (car args)) (v (cadr args)))
        (let loop ((i 0) (acc '()))
          (if (= i n) acc (loop (+ i 1) (cons v acc))))))
    (let* ((p (open-input-string "#!strict-mode foo: #!magic #!(repeat 3 x)"))
           (d1 (read p))
           (d2 (read p))
           (d3 (read p))
           (st (port-reader-state p))
           (has-magic (procedure? (reader-directive-ref 'magic)))
           (in-list (and (memq 'magic (reader-directives)) #t))
           (fold-ok (begin (reader-state-fold-case-set! st #t)
                           (let ((v (reader-state-fold-case? st)))
                             (reader-state-fold-case-set! st #f)
                             v)))
           (colon-ok (reader-state-colon-keyword? st))
           (neot-ok (begin (reader-state-neoteric-set! st #t)
                           (let ((v (reader-state-neoteric? st)))
                             (reader-state-neoteric-set! st #f)
                             v)))
           (reg-ok (begin
                     (register-reader-directive! 'direct-reg (lambda (s pt a) 99))
                     (let ((v (read (open-input-string "#!direct-reg"))))
                       (unregister-reader-directive! 'direct-reg)
                       (= v 99)))))
      (unregister-reader-directive! 'strict-mode)
      (unregister-reader-directive! 'magic)
      (unregister-reader-directive! 'repeat)
      (let ((gone (not (reader-directive-ref 'magic)))
            (unknown-fails
              (guard (e ((read-error? e) #t))
                (read (open-input-string "#!magic"))
                #f)))
        (and (keyword? d1)
             (string=? (keyword->string d1) "foo")
             (eq? d2 'abracadabra)
             (equal? d3 '(x x x))
             (reader-state? st)
             (eq? (reader-state-ref st 'strict?) #t)
             fold-ok
             colon-ok
             neot-ok
             reg-ok
             has-magic
             in-list
             gone
             unknown-fails)))))


;; ---- PR #66 review regression tests ----
(test-equal "quote/unquote delimiters"
  '(a (unquote b))
  (read (open-input-string "(a,b)")))

(test-equal "quote/quasiquote delimiters"
  '(a (quote b) (quasiquote c))
  (read (open-input-string "(a'b`c)")))

(test-equal "nul char alias"
  #\null
  (read (open-input-string "#\\nul")))

(test-assert "cyclic datum label"
  (let ((v (read (open-input-string "#1=(a b c #1#)"))))
    (eq? v (car (cdr (cdr (cdr v)))))))

(test-equal "dot char macro in list"
  '(a dot-macro b)
  (let ((rt (make-readtable)))
    (set-macro-character! rt #\. (lambda (p c) 'dot-macro))
    (read-with-readtable rt (open-input-string "(a . b)"))))

(test-equal "dotted tail block comment"
  '(a . b)
  (read (open-input-string "(a . b #|note|#)")))

(test-equal "dotted tail datum comment"
  '(a . b)
  (read (open-input-string "(a . b #;ignored)")))

(test-equal "array prefix comment"
  #(1 2)
  (let ((a (read (open-input-string "#2a #|r2|# ((1 2))"))))
    (vector-ref a 2)))

(test-equal "neoteric paren leading dot"
  '(f . x)
  (read (open-input-string "#!curly-infix f(. x)")))

(test-equal "neoteric bracket leading dot"
  '($bracket-apply$ f . x)
  (read (open-input-string "#!curly-infix f[. x]")))

(test-equal "neoteric empty curly suffix"
  '(f)
  (read (open-input-string "#!curly-infix f{}")))

(test-equal "char macro neoteric suffix"
  '(f 1)
  (let ((rt (make-readtable)))
    (set-macro-character! rt #\@ (lambda (p c) 'f))
    (read-with-readtable rt (open-input-string "#!curly-infix @(1)"))))

(test-equal "curly explicit dot with proper tail"
  '(a b)
  (read (open-input-string "{a . (b)}")))

(test-equal "curly recursion is local without a directive"
  '((+ (f x) (g y)) f (x))
  (let* ((p (open-input-string "{f(x) + g(y)} f(x)"))
         (inside (read p)) (outside (read p)))
    (list inside outside (read p))))

(test-equal "neoteric dotted escape and empty operand"
  '((f ()) x (- a b c) ($nfx$ a + b . c))
  (read (open-input-string
          "#!curly-infix (f{()} (. x) {a - b . (- c)} {a + b . c})")))

(test-equal "curly children recurse through vectors and datum comments"
  '#((f a) (h b) (quote (g c)))
  (read (open-input-string "{#(f(a) #;ignored(x) h(b) 'g(c))}")))

(test-assert "cyclic neoteric label points at the reordered application"
  (let ((datum (read (open-input-string "{#1=f(#1#)}"))))
    (and (eq? (car datum) 'f) (eq? (cadr datum) datum))))

(test-assert "mixed cyclic curly tail"
  (let ((datum (read (open-input-string "#1={a + . #1#}"))))
    (and (eq? (car datum) '$nfx$) (eq? (cdddr datum) datum))))

(test-equal "commented labels do not escape the discarded datum"
  '(+ (g y) z)
  (read (open-input-string "{#;#1=f(x) #1=g(y) + z}")))

(test-equal "directive toggles preserve adjacency inside braces"
  '((f x) (f (x) (g y)) (f x) (f (x)) #:tag |tag:|)
  (let* ((port (open-input-string
                "#!CURLY-INFIX f(x) #!(curly-infix no-neoteric) (f(x) {g(y)}) #!curly-infix f(x) #!no-curly-infix (f(x)) #!colon-keyword tag: #!no-colon-keyword tag:"))
         (on (read port))
         (off (read port))
         (on-again (read port))
         (off-again (read port))
         (keyword (read port))
         (symbol (read port)))
    (list on off on-again off-again keyword symbol)))

(test-assert "whole-datum reader closed port rejected"
  (let ((rt (make-readtable))
        (closed (open-input-string "hello")))
    (set-readtable-reader! rt (lambda (p) 'bad))
    (close-input-port closed)
    (guard (e ((error-object? e) #t) (else #f))
      (read-with-readtable rt closed)
      #f)))

(test-assert "whole-datum reader binary port rejected"
  (let ((rt (make-readtable))
        (bin (open-input-bytevector #u8(1 2 3))))
    (set-readtable-reader! rt (lambda (p) 'bad))
    (guard (e ((error-object? e) #t) (else #f))
      (read-with-readtable rt bin)
      #f)))

(test-equal "char macro mutates port-reader-state"
  '(foo bar)
  (let ((rt (make-readtable)))
    (set-macro-character! rt #\@
      (lambda (p c)
        (reader-state-fold-case-set! (port-reader-state p) #t)
        (reader-skip)))
    (read-with-readtable rt (open-input-string "(@ FOO BAR)"))))

(test-end "npl-reader-ext")
(finish-tests "npl-reader-ext")
