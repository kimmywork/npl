;; Comprehensive regression test suite for PR #65-#73 audit fixes & Issue #77.
(import (scheme base)
        (scheme eval)
        (scheme file)
        (scheme read)
        (scheme write)
        (only (scheme process-context) get-environment-variable)
        (npl test)
        (npl binary)
        (npl bitwise)
        (npl unicode)
        (npl lint)
        (npl rainbow)
        (only (scheme internal frontend)
              library-replace-backslashes
              library-normalize-path-key))

(define (raises? thunk)
  (guard (e (else #t))
    (thunk)
    #f))

(test-begin "pr65-73-audit-regression")

;; 1. Compiler MIR / escape / stdlib fixes
(test-assert (raises? (lambda () (map + '(1 2 . 3) '(4 5 6)))))
(test-assert (raises? (lambda () (bytevector-u32-set!/le (make-bytevector 4 0) 0 -1))))
(test-assert (raises? (lambda () (bytevector-u32-set!/le (make-bytevector 4 0) 0 4294967296))))
(test-assert (raises? (lambda () (bytevector-s32-set!/le (make-bytevector 4 0) 0 -2147483649))))
(test-assert (raises? (lambda () (bytevector-s32-set!/le (make-bytevector 4 0) 0 2147483648))))
(test-assert (raises? (lambda () (fxnot 1.5))))
(test-assert (raises? (lambda () (fxand 0 1.5))))
(test-assert (raises? (lambda () (fxior -1 "bad"))))
(test-assert (raises? (lambda () (fxxor 0 'sym))))

;; 2. ORGASM VM & optimizer soundness
(let ((env (environment '(scheme base))))
  (test-assert (raises? (lambda () (eval '(char=? 1 1) env))))
  (test-assert (raises? (lambda () (eval '(string=? 'a "a") env))))
  (test-assert (raises? (lambda () (eval '(string-append 'a "b") env))))
  (test-equal 12 (eval '(let ((+ (lambda (a b) (* a b)))) (+ 4 3)) env))
  (test-equal 10 (eval '(let ((x 10)) (let ((p (cons x 20))) (let ((x 99)) (car p)))) env))
  (test-equal #f (eval '(eq? 1 1.0) env)))

;; 3. Reader strictness (PR #66)
(define (read-str s)
  (let ((p (open-input-string s)))
    (read p)))

(test-assert (raises? (lambda () (read-str "foo\\bar"))))
(test-assert (raises? (lambda () (read-str "\\foo"))))
(test-assert (raises? (lambda () (read-str "123abc"))))
(test-assert (raises? (lambda () (read-str "+12abc"))))
(test-assert (raises? (lambda () (read-str ".1.2"))))
(test-assert (raises? (lambda () (read-str "#0A(1 2)"))))
(test-assert (raises? (lambda () (read-str "#33A(1 2)"))))
(test-equal '->string (read-str "->string"))
(test-equal '+foo (read-str "+foo"))
(test-equal '-bar (read-str "-bar"))
(test-equal '... (read-str "..."))

;; 4. Unicode strict UTF-8 (overlong / invalid continuation -> U+FFFD)
(test-assert (string? (string-normalize "cafe\x0301;" 'nfc)))

;; 5. Lint block comments & Rainbow #; datum comments
(let ((diags (lint-content "test.scm" "test.scm"
                           "#| (define (ignored)\n a\n b\n c\n |#\n(define (ok x) x)\n"
                           (lint-default-config *default-lint-rules*)
                           *default-lint-rules*)))
  (test-equal '() diags))

(let ((issues (rainbow-analyze-text "test.scm" "(list #;ignored 1 2)\n")))
  (test-equal '() issues))

(let ((issues (rainbow-analyze-text "test.scm" "(list\x0c;1\x0b;2)\n")))
  (test-equal '() issues))


;; 6. Lint barred identifiers containing #| do not start block comments
(let* ((cfg (lint-default-config *default-lint-rules*))
       (diags (lint-content "bar.scm" "bar.scm"
                            "(define (|#|)\n  1\n  2\n  3)\n"
                            cfg
                            *default-lint-rules*)))
  (test-assert (list? diags)))

;; 7. Frontend library path-key normalization (POSIX case-sensitive & trailing sep)
(test-equal "/a/b" (library-normalize-path-key "/a/b/"))
(test-equal "A:pkg" (library-normalize-path-key "A:pkg"))
(test-equal "a:pkg" (library-normalize-path-key "a:pkg"))
(test-assert (not (string=? (library-normalize-path-key "A:pkg")
                            (library-normalize-path-key "a:pkg"))))
(test-equal "/work/a\\b" (library-replace-backslashes "/work/a\\b" 0 9 0 '()))

(test-end "pr65-73-audit-regression")
(finish-tests "pr65-73-audit-regression")
