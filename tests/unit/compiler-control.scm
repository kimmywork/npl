; Unit tests for (npl compiler control): Core-AST variable analysis,
; control-flow helpers, arity specialization, direct-call analysis,
; and .nplm direct-entry/interface helpers.
(import (scheme base)
        (scheme internal frontend)
        (npl test)
        (npl compiler control))

(test-begin "compiler-control")

;; Core-AST variable reference & assignment analysis
(let ((sym-x (cons 100 "x"))
      (sym-y (cons 100 "y"))
      (set-x (list 217 (cons 100 "x") (cons 100 "z"))))
  (test-assert "core-names-collects-refs"
    (and (member "z" (core-names set-x #t '()) string=?) #t))
  (test-assert "collect-assigned-finds-set!"
    (and (member "x" (collect-assigned set-x '()) string=?) #t))
  (test-assert "core-names-list-both"
    (let ((list-refs (core-names-list (list sym-x sym-y) #t '())))
      (and (member "x" list-refs string=?)
           (member "y" list-refs string=?)
           #t))))

;; Control-flow symbols, predicates, and fresh-name generation
(test-assert "control-entry-name-nonempty"
  (and (string? CONTROL-ENTRY-NAME) (> (string-length CONTROL-ENTRY-NAME) 0)))
(test-assert "control-next-name-cell" (pair? CONTROL-NEXT-NAME))
(test-assert "mir-stack-ops-cell" (pair? MIR-STACK-OPS-ACTIVE))
(test-equal "control-symbol-shape" (cons 100 "k") (control-symbol "k"))
(test-assert "control-tagged-true" (control-tagged? (list 211 (cons 100 "f") '()) 211))
(test-assert "control-tagged-false" (not (control-tagged? (list 211) 212)))
(test-assert "control-fresh-name-distinct"
  (let ((a (control-fresh-name "k"))
        (b (control-fresh-name "k")))
    (and (string? a) (string? b) (not (string=? a b)))))
(test-assert "control-transfer-callcc"
  (control-transfer-name? "call/cc"))
(test-assert "control-transfer-plain-false"
  (not (control-transfer-name? "cons")))
(test-assert "stack-op-pred"
  (boolean? (stack-op-name? "cons")))
(test-assert "stack-intrinsic-active-bool"
  (boolean? (stack-intrinsic-active? "cons" "cons")))

;; Control application & function-form helpers
(let ((fn-form (list 211 (list (cons 100 "foo") (cons 100 "x"))
                     (list (cons 100 "x")))))
  (test-equal "control-application-shape"
    (list (cons 100 "f") (cons 100 "x"))
    (control-application "f" (list (control-symbol "x"))))
  (test-assert "control-function-form-true" (control-function-form? fn-form))
  (test-equal "control-function-name-foo" "foo" (control-function-name fn-form))
  (test-assert "control-transform-function-preserves-pair"
    (pair? (control-transform-function fn-form "foo_cps" '())))
  (test-assert "control-program-definitions-list"
    (list? (control-program-definitions (list fn-form))))
  (test-assert "control-program-steps-list"
    (list? (control-program-steps (list fn-form (cons 100 "foo")))))
  (test-assert "control-program-nonempty"
    (pair? (control-program (list fn-form (cons 100 "foo"))))))

;; Arity specialization pass on a simple program
(let ((fn-form (list 211 (list (cons 100 "id") (cons 100 "x"))
                     (list (cons 100 "x")))))
  (test-assert "arity-specialize-returns-list"
    (pair? (arity-specialize-program (list fn-form)))))

;; Direct-call entries & analysis
(let ((fn-form (list 211 (list (cons 100 "add1") (cons 100 "x"))
                     (list (list (cons 100 "+") (cons 100 "x") 1)))))
  (test-assert "direct-calls-analyze-and-lookup"
    (begin
      (direct-calls-analyze! (list fn-form))
      (and (direct-entry-for "add1" 1) #t)))
  (test-assert "direct-target-add1" (and (direct-target "add1" 1) #t))
  (test-assert "direct-rest-count-fixed" (not (direct-rest-count "add1" 1)))
  (test-assert "direct-unsafe-rejects-lookup"
    (let ((de (direct-entry-for "add1" 1)))
      (and de
           (begin
             (direct-unsafe! de "test-reason")
             (and (not (direct-entry-for "add1" 1))
                  (not (direct-target "add1" 1)))))))
  (test-equal "direct-entry-ctor-and-idempotent-unsafe"
    0
    (let ((de (direct-entry "my-fn" 2 #f)))
      (direct-unsafe! de "first-reason")
      (direct-unsafe! de "second-reason")))
  (test-equal "nplm-direct-entries-only-fn"
    1
    (length (nplm-direct-entries
              (list (list "ext_fn" "fn" 1 #f #t)
                    (list "ext_val" "val" 0 #f #f))))))

;; .nplm interface writer smoke test
(test-assert "nplm-write-produces-output"
  (let ((p (open-output-string)))
    (nplm-write-interface "test/mod" "npl__Mtest__mod__" '() '() '() '() p)
    (> (string-length (get-output-string p)) 0)))

(test-end "compiler-control")
(finish-tests "compiler-control")
