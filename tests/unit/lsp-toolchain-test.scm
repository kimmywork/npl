;; Joint Toolchain + LSP unit tests: fmt parity, lint diagnostics,
;; semanticTokens/full (UTF-16), onTypeFormatting, folding/selection ranges, and snippets.
(import (scheme base)
        (npl test)
        (npl fmt)
        (npl lsp toolchain))

(test-begin "npl-lsp-toolchain")

;; 1. Byte-for-byte parity between `npl fmt` and LSP `textDocument/formatting`
(let* ((dirty "(define (f x)\n  (if (> x 0)\n      x\n      (- x)))\n")
       (edits (lsp-format-document dirty ""))
       (cli-formatted (call-with-values (lambda () (fmt-string dirty))
                        (lambda (out err) out))))
  (test-equal "lsp-fmt-returns-1-edit" 1 (vector-length edits))
  (test-equal "lsp-fmt-parity-with-npl-fmt"
    cli-formatted
    (cdr (assq 'newText (vector-ref edits 0))))
  (let ((second (lsp-format-document cli-formatted "")))
    (test-equal "lsp-fmt-idempotent"
      cli-formatted
      (cdr (assq 'newText (vector-ref second 0))))))

;; 2. Syntax error does not corrupt buffer in LSP formatting
(test-equal "lsp-fmt-syntax-error-empty-edits"
  0
  (vector-length (lsp-format-document "(define (broken x" "")))

;; 3. `textDocument/onTypeFormatting` reuses shared `npl fmt` indent engine
;;    and never mutates lines inside multiline string literals
(let* ((buf "(define (foo x)\n(if (> x 0)\n")
       (edits (lsp-on-type-format buf 1 "\n" "")))
  (test-equal "lsp-ontype-returns-1-edit" 1 (vector-length edits))
  (test-equal "lsp-ontype-indents-define-body-2"
    "  "
    (cdr (assq 'newText (vector-ref edits 0)))))

(test-equal "lsp-ontype-preserves-multiline-string"
  0
  (vector-length (lsp-on-type-format "(define s \"a\n     b)\")" 1 ")" "")))

;; 4. `textDocument/semanticTokens/full` encodes CST tokens in UTF-16 5-tuples
(let* ((src "; header\n(define x 42)\n")
       (res (lsp-semantic-tokens-full src))
       (data (cdr (assq 'data res))))
  (test-assert "lsp-semantic-tokens-nonempty" (> (vector-length data) 0))
  (test-equal "lsp-semantic-tokens-5-tuples" 0 (modulo (vector-length data) 5)))

;; UTF-16 check: `(list "😀" x)` -> `"😀"` has UTF-16 length 4, `x` is at UTF-16 col 11
(let* ((src (string-append "(list \"" (string (integer->char #x1F600)) "\" x)\n"))
       (res (lsp-semantic-tokens-full src))
       (data (cdr (assq 'data res))))
  ;; tokens: `list` (col 1, len 4), `"😀"` (col 6 -> dc 5, len 4), `x` (col 11 -> dc 5, len 1)
  (test-equal "lsp-semantic-tokens-utf16-emoji-len" 4 (vector-ref data 7))
  (test-equal "lsp-semantic-tokens-utf16-after-emoji-dc" 5 (vector-ref data 11)))

;; 5. `npl lint` diagnostics integration (trailing whitespace triggers npl-lint)
(let ((diags (lsp-lint-diagnostics "sample.scm" "." "(define x 1)   \n")))
  (test-assert "lsp-lint-detects-trailing-ws" (> (length diags) 0))
  (test-equal "lsp-lint-source-tag" "npl-lint" (cdr (assq 'source (car diags)))))

;; 6. S-expression folding, selection ranges (no sibling chaining), and merged snippet completions
(let* ((src "(define (demo x)\n  (+ x 1))\n")
       (folds (lsp-folding-ranges src))
       (sels (lsp-selection-ranges src (list (list (cons 'line 1) (cons 'character 4)))))
       (snips (lsp-snippet-completions "def")))
  (test-assert "lsp-folding-ranges-nonempty" (>= (vector-length folds) 1))
  (test-equal "lsp-selection-ranges-count" 1 (vector-length sels))
  (test-assert "lsp-snippet-completions-nonempty" (>= (length snips) 1)))

(let* ((sels (lsp-selection-ranges "(a)(b)" (list (list (cons 'line 0) (cons 'character 3)))))
       (sel (vector-ref sels 0))
       (rng (cdr (assq 'range sel))))
  (test-equal "lsp-selection-sibling-boundary-start"
    3
    (cdr (assq 'character (cdr (assq 'start rng)))))
  (test-equal "lsp-selection-sibling-boundary-no-sibling-parent"
    #f
    (assq 'parent sel)))

(let* ((base (vector (list (cons 'label "define") (cons 'kind 14))))
       (merged (lsp-merge-completions base "(def" 0 4))
       (first (vector-ref merged 0)))
  (test-equal "lsp-merge-completions-preserves-snippet-format"
    2
    (cdr (assq 'insertTextFormat first))))

(test-end "npl-lsp-toolchain")
(finish-tests "npl-lsp-toolchain")
