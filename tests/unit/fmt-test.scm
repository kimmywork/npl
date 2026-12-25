;; Unit tests for `(npl fmt)` — idempotency, 2/2 vs 4/4 if style, comments,
;; NPL reader syntax, define-indent-spec pure-data config, and syntax-error safety.
(import (scheme base)
        (npl test)
        (npl fmt)
        (only (npl string) string-contains))

(test-begin "npl-fmt")

(define (fmt-ok src . maybe-cfg)
  (call-with-values
    (lambda ()
      (if (pair? maybe-cfg)
          (fmt-string src (car maybe-cfg))
          (fmt-string src)))
    (lambda (out err)
      (if err
          (error "unexpected fmt error" (cst-error-message err))
          out))))

;; 1. Idempotency & canonical whitespace / LF / top-level blank line
(let* ((sample "(define (add x y)\n\t(+ x y)   )\n\n\n(define (mul x y) (* x y))\r\n")
       (once (fmt-ok sample))
       (twice (fmt-ok once)))
  (test-equal "fmt-idempotent" once twice)
  (test-equal "fmt-canonical-whitespace"
    "(define (add x y)\n  (+ x y))\n\n(define (mul x y) (* x y))\n"
    once))

;; 2. `if` alignment: default modern 2/2, configurable to Scheme standard 4/4
(let* ((src "(if (very-long-predicate-name? x)\n    (then-branch x)\n    (else-branch x))\n")
       (modern (fmt-ok src))
       (standard (fmt-ok src (fmt-config-with-if-style (default-fmt-config) 'standard))))
  (test-equal "fmt-if-modern-2-2-default"
    "(if (very-long-predicate-name? x)\n  (then-branch x)\n  (else-branch x))\n"
    modern)
  (test-equal "fmt-if-standard-4-4-configurable"
    "(if (very-long-predicate-name? x)\n    (then-branch x)\n    (else-branch x))\n"
    standard))

;; 3. Comment preservation (;, ;;, ;;;, ;;;;, #|...|#, #;) and inline >= 2 spaces
(let* ((src ";;;; File header\n;;; Section\n(define x 1); inline comment   \n#| block\n   comment |#\n#;(ignored-form 1 2)\n(define y 2)\n")
       (out (fmt-ok src)))
  (test-equal "fmt-comments-idempotent" out (fmt-ok out))
  (test-assert "fmt-inline-comment-2-spaces-trimmed"
    (string-contains out "(define x 1)  ; inline comment\n"))
  (test-assert "fmt-block-comment-preserved"
    (string-contains out "#| block\n   comment |#"))
  (test-assert "fmt-datum-comment-preserved"
    (string-contains out "#;(ignored-form 1 2)")))

;; 3b. Inline block comments retained in flat output & pending line comment before closing paren
(test-equal "fmt-flat-block-comment-retained"
  "(f #| keep |# x)\n"
  (fmt-ok "(f #| keep |# x)\n"))

(test-equal "fmt-line-comment-before-close-paren"
  "(f x  ; note\n)\n"
  (fmt-ok "(f x ; note\n)\n"))

;; 4. NPL reader syntax lossless round-trip (vectors, bytevectors, quasiquote,
;;    barred identifier segments, datum labels #n=/#n#, #!curly-infix neoteric calls,
;;    literal CR inside strings, CRLF detection)
(let* ((src "(define v #(1 2 3))\n(define bv #u8(0 255))\n(define q `(a ,b ,@c 'd))\n")
       (out (fmt-ok src)))
  (test-equal "fmt-reader-syntax-roundtrip"
    "(define v #(1 2 3))\n\n(define bv #u8(0 255))\n\n(define q `(a ,b ,@c 'd))\n"
    out))

(test-equal "fmt-barred-identifier-segment-preserved"
  "(list |a|b)\n"
  (fmt-ok "(list |a|b)\n"))

(test-equal "fmt-datum-label-preserved"
  "(define v '#1=#(#1#))\n"
  (fmt-ok "(define v '#1=#(#1#))\n"))

(test-equal "fmt-curly-infix-neoteric-adjacency"
  "#!curly-infix\n\n(display f(41))\n"
  (fmt-ok "#!curly-infix\n(display f(41))\n"))

(let ((src-with-cr (string-append "(display  \"a" (string #\return) "b\")\n"))
      (expected-cr (string-append "(display \"a" (string #\return) "b\")\n")))
  (test-equal "fmt-preserves-cr-inside-string-literal"
    expected-cr
    (fmt-ok src-with-cr)))

(call-with-values
  (lambda () (fmt-check-string "(f)\r\n"))
  (lambda (clean? formatted err)
    (test-equal "fmt-check-detects-crlf-dirty" #f clean?)
    (test-equal "fmt-check-normalizes-crlf-to-lf" "(f)\n" formatted)))

;; 5. Pure-data config with `define-indent-spec` and distinct `if-style` aliases
(call-with-values
  (lambda ()
    (fmt-parse-config-forms
      '((line-width 80)
        (if-style "2/2")
        (define-indent-spec with-tx 1))))
  (lambda (cfg err)
    (test-equal "fmt-config-valid-no-error" #f err)
    (test-equal "fmt-config-custom-indent-spec" 1 (lookup-indent-spec 'with-tx cfg))
    (test-equal "fmt-config-if-style-2-2-is-modern" 'modern (fmt-config-if-style cfg))))

(call-with-values
  (lambda () (fmt-parse-config-forms '((if-style "4/4"))))
  (lambda (cfg err)
    (test-equal "fmt-config-if-style-4-4-is-standard" 'standard (fmt-config-if-style cfg))))

;; 6. Invalid config rejected strictly
(call-with-values
  (lambda () (fmt-parse-config-forms '((unknown-key 123))))
  (lambda (cfg err)
    (test-equal "fmt-config-invalid-returns-false" #f cfg)
    (test-assert "fmt-config-invalid-has-message" (string? err))))

;; 7. Syntax error safety: unbalanced, invalid dotted list, invalid bytevector
(call-with-values
  (lambda () (fmt-string "(define (broken x (+ x 1)"))
  (lambda (out err)
    (test-equal "fmt-syntax-error-no-output" #f out)
    (test-assert "fmt-syntax-error-record" (cst-error? err))))

(call-with-values
  (lambda () (fmt-string "(a . b c)"))
  (lambda (out err)
    (test-equal "fmt-invalid-dotted-list-rejected" #f out)
    (test-assert "fmt-invalid-dotted-list-error" (cst-error? err))))

(call-with-values
  (lambda () (fmt-string "#u8(0 300)"))
  (lambda (out err)
    (test-equal "fmt-invalid-bytevector-rejected" #f out)
    (test-assert "fmt-invalid-bytevector-error" (cst-error? err))))

;; 8. Shared indent calculator: compound first arg & prefixed datum counting
(test-equal "fmt-indent-compound-first-arg"
  6
  (fmt-compute-line-indent "(list (foo)\nbar)" 1 (default-fmt-config)))

(let ((cfg (fmt-config-with-indent-spec (default-fmt-config) 'with-two 2)))
  (test-equal "fmt-indent-prefixed-datum-counts-once"
    10
    (fmt-compute-line-indent "(with-two 'a\nb\nc)" 1 cfg)))

;; 9. Unified diff uses physical line counts (no bogus trailing empty sentinel line)
(let ((diff (fmt-unified-diff "a.scm" "(f   x)\n" "(f x)\n")))
  (test-assert "fmt-diff-hunk-1-line"
    (string-contains diff "@@ -1,1 +1,1 @@\n")))

(test-end "npl-fmt")
(finish-tests "npl-fmt")
