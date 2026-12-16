;; Unit tests for (npl parse peg) and (npl parse lalr).
(import (scheme base)
        (scheme cxr)
        (scheme char)
        (npl test)
        (npl char-set)
        (npl parse peg)
        (npl parse lalr))

(test-begin "npl-parse")

(test-assert "peg-combinators-and-lookahead"
  (let* ((p-ident (peg-capture (peg-seq (peg-not (peg-char-set char-set:digit))
                                        (peg-many1 (peg-char-set char-set:letter+digit)))))
         (p-pair (peg-seq (peg-and (peg-lit "a"))
                          p-ident
                          (peg-opt (peg-lit "="))
                          (peg-many (peg-any))
                          (peg-empty)
                          (peg-eof)))
         (r1 (peg-match p-ident "abc123!"))
         (e1 (peg-match p-ident "9abc"))
         (r2 (peg-parse p-pair "a1=xy")))
    (and (peg-result? r1)
         (string=? (peg-result-value r1) "abc123")
         (= (peg-result-pos r1) 6)
         (peg-error? e1)
         (= (peg-error-pos e1) 0)
         (string? (peg-error-expected e1))
         (list? r2)
         (string=? (cadr r2) "a1"))))

(test-assert "peg-packrat-arithmetic-grammar"
  (let* ((num (peg-map string->number (peg-capture (peg-many1 (peg-char char-numeric?)))))
         (g (make-peg-grammar 'expr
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
                                             (let ((op (caar rs)) (rhs (cadar rs)))
                                               (loop (if (string=? op "*") (* acc rhs) (quotient acc rhs))
                                                     (cdr rs))))))
                                     (peg-seq (peg-ref 'atom)
                                              (peg-many (peg-seq (peg-alt (peg-lit "*") (peg-lit "/"))
                                                                 (peg-ref 'atom))))))
                (cons 'atom (peg-alt num
                                     (peg-map cadr (peg-seq (peg-lit "(")
                                                            (peg-ref 'expr)
                                                            (peg-lit ")")))))))))
    (and (peg-grammar? g)
         (= (peg-parse g "1+2*3") 7)
         (= (peg-parse g "(1+2)*3-4") 5)
         (peg-error? (peg-parse g "1+2+")))))

(test-assert "peg-left-recursion-cycle-guard"
  (let* ((g-direct (make-peg-grammar 'a
                     (list (cons 'a (peg-alt (peg-seq (peg-ref 'a) (peg-lit "+"))
                                             (peg-lit "x"))))))
         (g-indirect (make-peg-grammar 'a
                       (list (cons 'a (peg-ref 'b))
                             (cons 'b (peg-ref 'a)))))
         (r-dir (peg-parse g-direct "x"))
         (r-ind (peg-parse g-indirect "x")))
    (and (string=? r-dir "x")
         (peg-error? r-ind))))

(test-assert "lalr-precedence-and-associativity"
  (let* ((parser
          (make-lalr-parser
            '(num + - * / ^ lparen rparen)
            (list
              (list 'expr '(expr + expr) (lambda (a _ b) (+ a b)))
              (list 'expr '(expr - expr) (lambda (a _ b) (- a b)))
              (list 'expr '(expr * expr) (lambda (a _ b) (* a b)))
              (list 'expr '(expr / expr) (lambda (a _ b) (quotient a b)))
              (list 'expr '(expr ^ expr) (lambda (a _ b) (expt a b)))
              (list 'expr '(lparen expr rparen) (lambda (_ e __) e))
              (list 'expr '(num) (lambda (n) n)))
            '((left + -)
              (left * /)
              (right ^))))
         (run (lambda (toks)
                (let ((rest toks))
                  (lalr-parse parser
                    (lambda ()
                      (if (null? rest)
                          'eof
                          (let ((t (car rest)))
                            (set! rest (cdr rest))
                            t)))))))
         (t1 (make-lalr-token 'num 2))
         (v1 (run (list (make-lalr-token 'num 1) '+ (make-lalr-token 'num 2) '* (make-lalr-token 'num 3))))
         (v2 (run (list (make-lalr-token 'num 10) '- (make-lalr-token 'num 3) '- (make-lalr-token 'num 2))))
         (v3 (run (list (make-lalr-token 'num 2) '^ (make-lalr-token 'num 3) '^ (make-lalr-token 'num 2))))
         (v4 (run (list 'lparen (make-lalr-token 'num 1) '+ (make-lalr-token 'num 2) 'rparen '* (make-lalr-token 'num 4)))))
    (and (lalr-parser? parser)
         (lalr-token? t1)
         (eq? (lalr-token-type t1) 'num)
         (= (lalr-token-value t1) 2)
         (> (lalr-table-states parser) 0)
         (= (lalr-conflicts parser) 0)
         (= v1 7)
         (= v2 5)     ; left-associative: (10 - 3) - 2 = 5
         (= v3 512)   ; right-associative: 2 ^ (3 ^ 2) = 2 ^ 9 = 512
         (= v4 12))))


(test-assert "peg-packrat-memoization-and-empty-input"
  (let* ((hits 0)
         (g (make-peg-grammar 's
              (list
                (cons 's (peg-alt (peg-seq (peg-ref 'a) (peg-lit "b"))
                                  (peg-seq (peg-ref 'a) (peg-lit "c"))))
                (cons 'a (peg-map (lambda (v) (set! hits (+ hits 1)) v)
                           (peg-alt (peg-seq (peg-lit "x") (peg-ref 'a))
                                    (peg-empty)))))))
         (input (string-append (make-string 40 #\x) "c"))
         (res (peg-parse g input))
         (e-empty (peg-parse (peg-many1 (peg-lit "a")) ""))
         (e-trail (peg-parse (peg-lit "ab") "abc")))
    ;; One success per position 0..40. The second alternative reuses position 0.
    (and (pair? res)
         (string=? "c" (cadr res))
         (= hits 41)
         (peg-error? e-empty)
         (= (peg-error-pos e-empty) 0)
         (peg-error? e-trail))))

(test-assert "lalr-empty-production-and-syntax-error"
  (let* ((parser
          (make-lalr-parser
            '(a b)
            (list
              (list 's '(opt b) (lambda (o _) o))
              (list 'opt '(a) (lambda (_) 'some-a))
              (list 'opt '() (lambda () 'none)))
            '()))
         (run (lambda (toks)
                (let ((rest toks))
                  (lalr-parse parser
                    (lambda ()
                      (if (null? rest) 'eof
                          (let ((t (car rest))) (set! rest (cdr rest)) t)))))))
         (v-empty (run '(b)))
         (v-some (run '(a b)))
         (v-err (guard (e (else #t)) (run '(a a)) #f)))
    (and (eq? v-empty 'none)
         (eq? v-some 'some-a)
         v-err)))

(test-end "npl-parse")
(finish-tests "npl-parse")
