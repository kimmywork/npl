;; Unit tests for (npl lsp), (npl lsp transport), and (npl lsp analyzer).
(import (scheme base)
        (npl test)
        (npl lsp)
        (npl lsp transport)
        (npl lsp analyzer))

(test-begin "npl-lsp")

(test-assert "lsp-main-exported" (procedure? lsp-main))

(test-equal "lsp-alist-ref-hit-and-miss"
  '(42 fallback)
  (list (lsp-alist-ref 'a '((a . 42) (b . 7)) 'fallback)
        (lsp-alist-ref 'z '((a . 42) (b . 7)) 'fallback)))

(test-equal "lsp-transport-roundtrip"
  '("2.0" 1 "ok" -32601 "missing" "text/ping")
  (let ((out (open-output-bytevector)))
    (lsp-write-message out '((jsonrpc . "2.0") (id . 1) (result . "ok")))
    (lsp-reply out 1 "ok")
    (lsp-reply-error out 2 -32601 "missing")
    (lsp-notify out "text/ping" '((x . 9)))
    (let* ((bv (get-output-bytevector out))
           (in (open-input-bytevector bv))
           (m1 (lsp-read-message in))
           (m2 (lsp-read-message in))
           (m3 (lsp-read-message in))
           (m4 (lsp-read-message in)))
      (list (lsp-alist-ref 'jsonrpc m1 #f)
            (lsp-alist-ref 'id m2 #f)
            (lsp-alist-ref 'result m2 #f)
            (lsp-alist-ref 'code (lsp-alist-ref 'error m3 '()) #f)
            (lsp-alist-ref 'message (lsp-alist-ref 'error m3 '()) #f)
            (lsp-alist-ref 'method m4 #f)))))

(test-equal "lsp-uri-path-roundtrip"
  '("/tmp/a.scm" "file:///tmp/a.scm")
  (list (uri->path "file:///tmp/a.scm")
        (path->uri "/tmp/a.scm")))

(let* ((uri "file:///tmp/sample.scm")
       (src "(define (add x y)\n(+ x y))\n(add 1 2)\n")
       (docs (list (cons uri src))))
  (test-equal "lsp-diagnostics-clean"
    0
    (vector-length (lsp-analyze-diagnostics src)))
  (test-assert "lsp-diagnostics-unclosed"
    (> (vector-length (lsp-analyze-diagnostics "(define x 1")) 0))
  (test-assert "lsp-document-symbols-found"
    (> (vector-length (lsp-document-symbols src)) 0))
  (test-assert "lsp-workspace-symbols-found"
    (> (vector-length (lsp-workspace-symbols docs "add")) 0))
  (test-assert "lsp-definition-found"
    (pair? (lsp-definition "." uri src 2 2)))
  (test-assert "lsp-references-found"
    (>= (vector-length (lsp-references docs uri src 2 2)) 2))
  (test-assert "lsp-hover-found"
    (pair? (lsp-hover "." src 2 2)))
  (test-assert "lsp-completion-nonempty"
    (> (vector-length (lsp-completion "." src 2 2)) 0))
  (test-assert "lsp-rename-edits"
    (pair? (lsp-rename uri src 2 2 "sum")))
  (test-assert "lsp-format-text-edits"
    (> (vector-length (lsp-format-text src)) 0)))

(test-end "npl-lsp")
(finish-tests "npl-lsp")
