; Unit tests for (npl repl), (npl readline) S-expression Tab completion,
; and evaluator environment-name inspection powering npli.
(import (scheme base)
        (scheme internal evaluator)
        (npl test)
        (npl readline)
        (npl repl)
        (npl repl main))

(test-begin "npli-readline")

(define (make-byte-feeder bytes)
  (let ((idx 0) (n (bytevector-length bytes)))
    (lambda ()
      (if (>= idx n)
          #f
          (let ((b (bytevector-u8-ref bytes idx)))
            (set! idx (+ idx 1))
            b)))))

;; Multiline S-expression completeness detection
(test-assert "complete-atom" (repl-input-complete? "42"))
(test-assert "complete-call" (repl-input-complete? "(+ 1 2)"))
(test-assert "complete-brackets" (repl-input-complete? "(let ([x 1]) (+ x 2))"))
(test-assert "incomplete-open-paren" (not (repl-input-complete? "(+ 1")))
(test-assert "incomplete-nested-paren" (not (repl-input-complete? "(let ((x 1)\n  (+ x")))
(test-assert "incomplete-string" (not (repl-input-complete? "(display \"hello")))
(test-assert "complete-escaped-quote-string"
  (repl-input-complete? "(display \"a\\\"b)\")"))
(test-assert "complete-char-literal-paren"
  (repl-input-complete? "(list #\\( #\\) #\\\")"))
(test-assert "complete-line-comment-paren"
  (repl-input-complete? "(+ 1 ; unclosed ( in comment\n 2)"))
(test-assert "incomplete-block-comment"
  (not (repl-input-complete? "#| outer #| inner |# still open")))
(test-assert "complete-nested-block-comment"
  (repl-input-complete? "#| outer #| inner |# done |# (+ 1 2)"))
(test-assert "extra-close-paren-complete-for-error"
  (repl-input-complete? ")"))

;; Blank / comment-only detection
(test-assert "blank-empty" (repl-blank-or-comment? ""))
(test-assert "blank-spaces" (repl-blank-or-comment? "   \t\n  "))
(test-assert "blank-line-comment" (repl-blank-or-comment? "  ; just a comment"))
(test-assert "blank-block-comment" (repl-blank-or-comment? "#| block |#"))
(test-assert "non-blank-expr" (not (repl-blank-or-comment? "  42")))

;; Multiline entry accumulator with primary & continuation prompts
(let* ((lines (list "(define (add a b)" "  (+ a" "     b))"))
       (prompts '())
       (reader (lambda (prompt)
                 (set! prompts (cons prompt prompts))
                 (if (null? lines)
                     (eof-object)
                     (let ((head (car lines)))
                       (set! lines (cdr lines))
                       head)))))
  (test-equal "multiline-entry-joined"
    "(define (add a b)\n  (+ a\n     b))"
    (repl-read-entry reader "> " "... "))
  (test-equal "multiline-prompts"
    '("> " "... " "... ")
    (reverse prompts)))

;; EOF on initial prompt returns eof-object
(test-assert "read-entry-eof"
  (eof-object? (repl-read-entry (lambda (_p) (eof-object)) "> " "... ")))

;; Core syntax names & completer over live evaluator environment
(test-assert "core-syntax-includes-define"
  (and (member "define" (repl-core-syntax-names) string=?) #t))

(let ((env (make-eval-environment)))
  (eval-in-environment '(define repl-test-alpha 10) env)
  (eval-in-environment '(define repl-test-alpine 20) env)
  (test-assert "env-names-includes-defined"
    (and (member "repl-test-alpha" (eval-environment-names env) string=?) #t))
  (test-equal "completer-sorted-matches"
    '("repl-test-alpha" "repl-test-alpine")
    ((repl-make-completer (lambda () (eval-environment-names env))) "repl-test-a"))
  (test-equal "completer-empty-prefix"
    '()
    ((repl-make-completer (lambda () (eval-environment-names env))) ""))
  ;; S-expression word-boundary Tab completion via readline-edit:
  ;; Type "(+ repl-test-alph" + Tab -> completes to "(+ repl-test-alpha"
  (readline-set-completer! (repl-make-completer (lambda () (eval-environment-names env))))
  (let* ((out (open-output-string))
         (text "(+ repl-test-alph")
         (n (string-length text))
         (bv (make-bytevector (+ n 2) 0)))
    (let loop ((i 0))
      (when (< i n)
        (bytevector-u8-set! bv i (char->integer (string-ref text i)))
        (loop (+ i 1))))
    (bytevector-u8-set! bv n 9)   ; Tab
    (bytevector-u8-set! bv (+ n 1) 13) ; Enter
    (let ((edited (readline-edit "> " (make-byte-feeder bv) out)))
      (readline-set-completer! #f)
      (test-equal "sexpr-tab-completion" "(+ repl-test-alpha" edited))))

;; History path resolution returns string or #f
(test-assert "history-path-valid-type"
  (let ((hp (repl-default-history-path)))
    (or (not hp) (string? hp))))

;; npli-main --version returns 0 without exiting
(test-equal "npli-main-version"
  0
  (parameterize ((current-output-port (open-output-string)))
    (npli-main '("--version") "lib")))

(test-end "npli-readline")
