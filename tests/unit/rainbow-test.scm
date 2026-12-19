;; Unit tests for (npl rainbow) paren pinpointing and verified --fix.
(import (scheme base)
        (npl json)
        (npl rainbow)
        (only (npl string) string-contains)
        (npl test))

(test-begin "npl-rainbow")

;; --- Balanced code (zero false positives) ---

(test-equal "balanced-clean-with-tricky-lexemes"
  '()
  (rainbow-analyze-text
    "ok.scm"
    (string-append
      "; comment with ( unmatched\n"
      "#| nested #| ( |# block comment |#\n"
      "(define (f x)\n"
      "  (let ([a \"(\"] [b #\\(] [c '|(|])\n"
      "    (list a b c x)))\n")))

(test-equal "balanced-weird-indentation-no-false-positive"
  '()
  (rainbow-analyze-text
    "weird.scm"
    "(define (foo x)\n  (list\n  x\n  1))\n"))

;; --- Pinpointing missing close between two defines ---

(test-equal "missing-close-between-defines-before-comment"
  '((missing-close 2 10 ")" 1 1 "define" high))
  (let ((issues
          (rainbow-analyze-text
            "defs.scm"
            (string-append
              "(define (foo x)\n"
              "  (+ x 1) ; trailing comment\n"
              "\n"
              "(define (bar y)\n"
              "  (* y 2))\n"))))
    (map (lambda (i)
           (list (rainbow-issue-kind i)
                 (rainbow-issue-line i)
                 (rainbow-issue-col i)
                 (rainbow-issue-expected i)
                 (rainbow-issue-open-line i)
                 (rainbow-issue-open-col i)
                 (rainbow-issue-open-head i)
                 (rainbow-issue-confidence i)))
         issues)))

;; --- Missing multiple closes in nested let before next define ---

(test-equal "missing-multiple-closes-between-defines"
  '((missing-close 3 12 ")" 2 3 "let")
    (missing-close 3 12 ")" 1 1 "define"))
  (let ((issues
          (rainbow-analyze-text
            "nested.scm"
            (string-append
              "(define (foo x)\n"
              "  (let ((y (+ x 1)))\n"
              "    (+ y 2)\n"
              "\n"
              "(define (bar z)\n"
              "  z)\n"))))
    (map (lambda (i)
           (list (rainbow-issue-kind i)
                 (rainbow-issue-line i)
                 (rainbow-issue-col i)
                 (rainbow-issue-expected i)
                 (rainbow-issue-open-line i)
                 (rainbow-issue-open-col i)
                 (rainbow-issue-open-head i)))
         issues)))

;; --- Missing close inside inner let before dedented sibling ---

(test-equal "missing-close-inside-let-before-sibling"
  '((missing-close 4 16 ")" 2 3 "let"))
  (let ((issues
          (rainbow-analyze-text
            "inner.scm"
            (string-append
              "(define (foo x)\n"
              "  (let ((a 1)\n"
              "        (b 2))\n"
              "    (display a)\n"
              "  (display x))\n"))))
    (map (lambda (i)
           (list (rainbow-issue-kind i)
                 (rainbow-issue-line i)
                 (rainbow-issue-col i)
                 (rainbow-issue-expected i)
                 (rainbow-issue-open-line i)
                 (rainbow-issue-open-col i)
                 (rainbow-issue-open-head i)))
         issues)))

;; --- Retraction avoids false positive on earlier dedented arg ---

(test-equal "retraction-pinpoints-real-missing-close"
  '((missing-close 7 10 ")" 6 1 "define"))
  (let ((issues
          (rainbow-analyze-text
            "retract.scm"
            (string-append
              "(define (foo x)\n"
              "  (list\n"
              "  x\n"
              "  1))\n"
              "\n"
              "(define (bar y)\n"
              "  (+ y 1)\n"))))
    (map (lambda (i)
           (list (rainbow-issue-kind i)
                 (rainbow-issue-line i)
                 (rainbow-issue-col i)
                 (rainbow-issue-expected i)
                 (rainbow-issue-open-line i)
                 (rainbow-issue-open-col i)
                 (rainbow-issue-open-head i)))
         issues)))

;; --- Extra close & mismatched bracket ---

(test-equal "extra-close-detected"
  '((extra-close 2 11))
  (let ((issues (rainbow-analyze-text "extra.scm" "(define (f x)\n  (+ x 1)))\n")))
    (map (lambda (i) (list (rainbow-issue-kind i)
                           (rainbow-issue-line i)
                           (rainbow-issue-col i)))
         issues)))

(test-equal "mismatched-bracket-detected"
  '((mismatch 1 13 "]"))
  (let ((issues (rainbow-analyze-text "mis.scm" "(let ([x 1))\n  x)\n")))
    (map (lambda (i) (list (rainbow-issue-kind i)
                           (rainbow-issue-line i)
                           (rainbow-issue-col i)
                           (rainbow-issue-expected i)))
         issues)))

;; --- Verified --fix & idempotence ---

(test-assert "fix-inserts-missing-close-before-comment-and-is-idempotent"
  (let ((src (string-append
               "(define (foo x)\n"
               "  (+ x 1) ; add one\n"
               "\n"
               "(define (bar y)\n"
               "  (* y 2))\n")))
    (let-values (((ok? patched issues) (rainbow-fix-text "defs.scm" src)))
      (and ok?
           (= (length issues) 1)
           (string=? patched
                     (string-append
                       "(define (foo x)\n"
                       "  (+ x 1)) ; add one\n"
                       "\n"
                       "(define (bar y)\n"
                       "  (* y 2))\n"))
           (rainbow-text-balanced? "defs.scm" patched)
           (null? (rainbow-analyze-text "defs.scm" patched))))))

(test-assert "fix-removes-extra-close-and-fixes-mismatch"
  (let-values (((ok1 p1 _) (rainbow-fix-text "e.scm" "(define (f x)\n  (+ x 1)))\n"))
               ((ok2 p2 _) (rainbow-fix-text "m.scm" "(let ([x 1))\n  x)\n")))
    (and ok1 (string=? p1 "(define (f x)\n  (+ x 1))\n")
         ok2 (string=? p2 "(let ([x 1])\n  x)\n"))))

;; --- Unclosed string is reported and never blindly modified ---

(test-assert "unclosed-string-not-auto-fixed"
  (let ((src "(define s \"hello)\n"))
    (let-values (((ok? patched issues) (rainbow-fix-text "str.scm" src)))
      (and (not ok?)
           (string=? patched src)
           (= (length issues) 1)
           (eq? (rainbow-issue-kind (car issues)) 'unclosed-string)))))

;; --- JSON schema ---

(test-equal "rainbow-json-schema"
  '((version . 1) ("defs.scm" 2 10 "missing-close" ")"))
  (let* ((issues (rainbow-analyze-text
                   "defs.scm"
                   "(define (foo x)\n  (+ x 1)\n(define (bar y) y)\n"))
         (parsed (string->json (rainbow-format-json issues)))
         (arr (cdr (assq 'issues parsed)))
         (first-i (vector-ref arr 0)))
    (list (assq 'version parsed)
          (list (cdr (assq 'path first-i))
                (cdr (assq 'line first-i))
                (cdr (assq 'col first-i))
                (cdr (assq 'kind first-i))
                (cdr (assq 'expected first-i))))))


;; --- CRLF preservation on Windows ---

(test-assert "fix-preserves-crlf-line-endings"
  (let ((src "(define (foo x)\r\n  (+ x 1)\r\n(define (bar y) y)\r\n"))
    (let-values (((ok? patched _) (rainbow-fix-text "win.scm" src)))
      (and ok?
           (string=? patched "(define (foo x)\r\n  (+ x 1))\r\n(define (bar y) y)\r\n")
           (rainbow-text-balanced? "win.scm" patched)))))

;; --- Rust-style formatting & ANSI depth coloring ---

(test-assert "rust-style-plain-and-ansi-output"
  (let* ((src "(define (foo x)\n  (+ x 1)\n\n(define (bar y) y)\n")
         (issues (rainbow-analyze-text "defs.scm" src))
         (smap (list (cons "defs.scm"
                           (cons (rainbow-split-lines src)
                                 (rainbow-compute-bracket-depths "defs.scm" src)))))
         (plain (rainbow-format-text issues smap #f))
         (colored (rainbow-format-text issues smap #t))
         (esc (string (integer->char 27))))
    (and (not (string-contains plain esc))
         (string-contains plain "error[rainbow/missing-close]:")
         (string-contains plain "--> defs.scm:2:10")
         (string-contains plain "^ unclosed opener here")
         (string-contains plain "^ insert ')' here")
         (string-contains colored esc)
         (string-contains colored "[1;36m"))))


;; --- Public API export coverage ---

(test-assert "rainbow-issue-and-lexer-exports"
  (let* ((src "(+ 1 2")
         (issues (rainbow-analyze-text "tok.scm" src))
         (iss (car issues))
         (colored (rainbow-colorize-line "(+ 1 2)" '((1 . 0) (7 . 0)) #t)))
    (let-values (((tokens _last lex-err) (rainbow-tokenize "tok.scm" src)))
      (and (not lex-err)
           (= (length tokens) 4)
           (rainbow-issue? iss)
           (string=? (rainbow-issue-path iss) "tok.scm")
           (eq? (rainbow-issue-severity iss) 'error)
           (exact-integer? (rainbow-issue-offset iss))
           (string? (rainbow-issue-message iss))
           (string-contains colored (string (integer->char 27)))))))

(test-end "npl-rainbow")
(finish-tests "npl-rainbow")
