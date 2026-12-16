; Verify (npl compiler support) capabilities:
; define-library, import, define-record-type, pattern matching,
; multiple return values, and bootstrap-safe stdlib subset.
(import (scheme base)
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
(test-equal "string-assoc-t" '("b" . 2) (compiler-string-assoc "b" '(("a" . 1) ("b" . 2))))
(test-equal "string-assoc-f" '() (compiler-string-assoc "z" '(("a" . 1))))
(test-assert "number-list=-t" (compiler-number-list=? '(1 2 3) '(1 2 3)))
(test-assert "number-list=-f" (not (compiler-number-list=? '(1 2) '(1 3))))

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
