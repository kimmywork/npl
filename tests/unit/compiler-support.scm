; Verify (npl compiler support) capabilities and shared base helpers in
; (scheme internal frontend): define-library, import, define-record-type,
; pattern matching, multiple return values, path helpers, and stdlib subset.
(import (scheme base)
        (scheme internal frontend)
        (npl test)
        (npl compiler support))

(test-begin "compiler-support")

(test-assert "subset-list" (pair? (compiler-bootstrap-stdlib-subset)))

(let ((tbl (make-compiler-name-table)))
  (test-assert "record-pred" (compiler-name-table? tbl))
  (test-equal "empty-count" 0 (compiler-name-table-count tbl))
  (test-assert "missing-ref" (eq? 'none (compiler-name-table-ref tbl "x" 'none)))
  (test-assert "missing-contains" (not (compiler-name-table-contains? tbl "x")))
  (test-assert "set-alpha"
    (begin (compiler-name-table-set! tbl "alpha" 10)
           (= (compiler-name-table-ref tbl "alpha" -1) 10)))
  (test-assert "set-beta"
    (begin (compiler-name-table-set! tbl "beta" 20)
           (compiler-name-table-contains? tbl "beta")))
  (test-equal "count-2" 2 (compiler-name-table-count tbl)))

(test-equal "bit-width" 16 (compiler-bitmask-width))
(test-equal "bit-ior" 15 (compiler-bitmask-ior 5 10))
(test-equal "bit-and" 6 (compiler-bitmask-and 15 6))
(test-equal "bit-clear" 9 (compiler-bitmask-clear 15 6))
(test-assert "bit-set?" (compiler-bitmask-bit? 15 3))
(test-assert "bit-clear?" (not (compiler-bitmask-bit? 9 2)))

(test-equal "list-reverse" '(3 2 1) (compiler-list-reverse '(1 2 3)))
(test-assert "string-member-t" (compiler-string-member? "b" '("a" "b" "c")))
(test-assert "string-member-f" (not (compiler-string-member? "z" '("a" "b" "c"))))
(test-assert "tagged-node-match" (compiler-tagged-node? '(301 x) 301))
(test-assert "tagged-node-mismatch" (not (compiler-tagged-node? '(301 x) 302)))
(test-assert "tagged-node-non-numeric" (not (compiler-tagged-node? '(foo x) 301)))
(test-equal "string-assoc-t" '("b" . 2) (compiler-string-assoc "b" '(("a" . 1) ("b" . 2))))
(test-equal "string-assoc-f" '() (compiler-string-assoc "z" '(("a" . 1))))
(test-assert "number-list=-t" (compiler-number-list=? '(1 2 3) '(1 2 3)))
(test-assert "number-list=-mixed-exactness" (compiler-number-list=? '(1 2) '(1.0 2.0)))
(test-assert "number-list=-f" (not (compiler-number-list=? '(1 2) '(1 3))))

;; Shared base helpers in (scheme internal frontend)
(test-equal "string-assoc-value-hit" 2 (string-assoc-value "b" '(("a" . 1) ("b" . 2))))
(test-assert "string-assoc-value-miss" (not (string-assoc-value "z" '(("a" . 1)))))
(test-assert "assoc-string-hit" (assoc-string? "a" '(("a" . 1))))
(test-assert "assoc-string-miss" (not (assoc-string? "z" '(("a" . 1)))))
(test-assert "ascii-digit-true" (ascii-digit? 53))
(test-assert "ascii-digit-false" (not (ascii-digit? 65)))
(test-assert "ascii-upper-true" (ascii-upper? 65))
(test-assert "ascii-upper-false" (not (ascii-upper? 97)))
(test-assert "ascii-lower-true" (ascii-lower? 97))
(test-assert "ascii-lower-false" (not (ascii-lower? 65)))

(test-equal "path-base-name-nested" "foo.scm" (compiler-path-base-name "a/b/foo.scm"))
(test-equal "path-base-name-plain" "hello.scm" (compiler-path-base-name "hello.scm"))
(test-equal "path-stem-scm" "foo" (compiler-path-stem "a/b/foo.scm"))
(test-equal "path-stem-multi-dot" "foo.bar" (compiler-path-stem "dir/foo.bar.scm"))
(test-equal "path-stem-no-ext" "Makefile" (compiler-path-stem "dir/Makefile"))
(test-equal "path-stem-hidden" ".hidden" (compiler-path-stem "dir/.hidden"))

(test-equal "split-pair"
  '(left right)
  (call-with-values
    (lambda () (compiler-split-pair '(left . right)))
    (lambda (a b) (list a b))))

(test-equal "partition-strings"
  '(("a" "a") ("b" "c"))
  (call-with-values
    (lambda () (compiler-partition-strings (lambda (x) (string=? x "a")) '("a" "b" "a" "c")))
    (lambda (matches rest) (list matches rest))))

(test-end "compiler-support")
(finish-tests "compiler-support")
