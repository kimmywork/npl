; The frontend records source names for hygienically renamed locals.  A name
; that was never renamed falls through unchanged.
(import (scheme base)
        (npl test)
        (only (npl platform) platform-triple)
        (only (npl process) make-temporary-directory)
        (only (npl test util) remove-tree write-text)
        (only (npl util) path-join)
        (only (scheme internal frontend) primitive-row display-name-of
              package-meta-shared-files frontend-set-strict-r7rs!
              frontend-source-bindings))

(test-begin "frontend")
(test-equal "unchanged display name" (lambda () (display-name-of "plain")) "plain")
(test-assert "registered primitive"
             (equal? (primitive-row "npl_segment_mark")
                     '("npl_segment_mark" fixed "npl_segment_mark" 3 0)))
(test-identity "unknown procedure" (lambda () (primitive-row "user-procedure")) #f)
(test-assert "toggle strict r7rs mode"
             (begin (frontend-set-strict-r7rs! #t) (frontend-set-strict-r7rs! #f) #t))
(test-assert "same-spelled parameters have separate declaration and use spans"
  (let* ((rows (frontend-source-bindings "(define (f x) x)\n(define (g x) x)" ""))
         (first (assoc '(11 . 12) rows))
         (second (assoc '(28 . 29) rows)))
    (and first second
         (equal? (cdr first) (cdr (assoc '(14 . 15) rows)))
         (equal? (cdr second) (cdr (assoc '(31 . 32) rows)))
         (not (equal? (cdr first) (cdr second))))))

(let* ((root (make-temporary-directory)) (meta (path-join root "package.meta")))
  (dynamic-wind
    (lambda ()
      (write-text meta
        (string-append "(package (schema-version 2) (native (prebuilt "
                       "(other-platform (shared \"other\")) (" (platform-triple)
                       " (static \"archive\") (shared \"native/core\" \"extension\")))))")))
    (lambda ()
      (test-equal "manifest selects shared files for the host relative to itself"
        (lambda () (package-meta-shared-files meta))
        (list (path-join root "native/core") (path-join root "extension"))))
    (lambda () (remove-tree root))))
(finish-tests "frontend")
