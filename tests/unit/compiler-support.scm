; Verify (npl internal compiler-support) capabilities:
; define-library, import, define-record-type, pattern matching,
; multiple return values, and bootstrap-safe stdlib subset.
(import (scheme base)
        (scheme write)
        (scheme process-context)
        (npl internal compiler-support))

(define (check name cond)
  (if (not cond)
      (begin
        (display "compiler-support FAIL: ")
        (display name)
        (newline)
        (exit 1))))

; 1. Record type + hash table + set
(define tbl (make-compiler-name-table))
(check "record-pred" (compiler-name-table? tbl))
(check "empty-count" (= (compiler-name-table-count tbl) 0))
(check "missing-ref" (eq? (compiler-name-table-ref tbl "x" 'none) 'none))
(check "missing-contains" (not (compiler-name-table-contains? tbl "x")))
(compiler-name-table-set! tbl "alpha" 10)
(compiler-name-table-set! tbl "beta" 20)
(check "hit-ref" (= (compiler-name-table-ref tbl "alpha" -1) 10))
(check "hit-contains" (compiler-name-table-contains? tbl "beta"))
(check "count-2" (= (compiler-name-table-count tbl) 2))

; 2. Bitmask operations (SRFI 178)
(check "bit-ior" (= (compiler-bitmask-ior 5 10) 15))
(check "bit-and" (= (compiler-bitmask-and 14 7) 6))
(check "bit-clear" (= (compiler-bitmask-clear 15 6) 9))
(check "bit-test-true" (compiler-bitmask-bit? 10 2))
(check "bit-test-false" (not (compiler-bitmask-bit? 10 4)))
(check "bit-test-high" (compiler-bitmask-bit? 128 128))

; 3. List & vector helpers (SRFI 1, SRFI 133)
(check "list-reverse" (equal? (compiler-list-reverse '(1 2 3)) '(3 2 1)))
(check "string-member-t" (compiler-string-member? "b" '("a" "b" "c")))
(check "string-member-f" (not (compiler-string-member? "z" '("a" "b"))))
(check "string-assoc-hit" (equal? (compiler-string-assoc "k" '(("a" . 1) ("k" . 2))) '("k" . 2)))
(check "string-assoc-miss" (null? (compiler-string-assoc "z" '(("a" . 1)))))
(check "number-list-eq" (compiler-number-list=? '(1 2 3) '(1 2 3)))
(check "number-list-neq" (not (compiler-number-list=? '(1 2) '(1 2 3))))
(check "vector-index" (= (compiler-vector-index (lambda (x) (> x 5)) #(1 3 7 2)) 2))

; 4. Pattern matching + multiple return values
(call-with-values
  (lambda () (compiler-split-pair '(tag . 42)))
  (lambda (h t)
    (check "split-pair-head" (eq? h 'tag))
    (check "split-pair-tail" (= t 42))))

(call-with-values
  (lambda () (compiler-split-pair 99))
  (lambda (h t)
    (check "split-atom-head" (not h))
    (check "split-atom-tail" (= t 99))))

(call-with-values
  (lambda () (compiler-partition-strings (lambda (s) (> (string-length s) 2))
                                         '("a" "foo" "b" "bar")))
  (lambda (yes no)
    (check "partition-yes" (equal? yes '("foo" "bar")))
    (check "partition-no" (equal? no '("a" "b")))))

; 5. Vetted stdlib subset list is non-empty
(check "subset-list" (>= (length (compiler-bootstrap-stdlib-subset)) 7))

(display "compiler-support: PASS")
(newline)
(exit 0)
