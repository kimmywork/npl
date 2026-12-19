;; Unit tests for (npl lint) core engine, text rules, syntax rules, and project/package rules.
(import (scheme base)
        (scheme file)
        (npl fs)
        (npl json)
        (npl lint)
        (only (npl process) make-temporary-directory)
        (npl test))

(define (diag-rule-ids diags)
  (map lint-diagnostic-rule-id diags))

(define (diag-lines diags)
  (map lint-diagnostic-line diags))

(define (repeat-char ch count)
  (make-string count ch))

(define (make-n-lines count)
  (let loop ((i 0) (acc ""))
    (if (>= i count)
        acc
        (loop (+ i 1) (string-append acc "(+ 1 2)\n")))))

(define (with-temp-dir proc)
  (let ((dir (make-temporary-directory)))
    (dynamic-wind
      (lambda () #f)
      (lambda () (proc dir))
      (lambda () (delete-directory* dir)))))

(define (enable-syntax-rule rule-id . extra)
  (lint-merge-config
    (lint-default-config *default-lint-rules*)
    `((rules (,rule-id (enabled #t) ,@extra)))
    *default-lint-rules*))

(test-begin "npl-lint")

;; --- Positive and negative cases for each built-in text rule ---

(test-equal "line-length-clean"
  '()
  (diag-rule-ids
    (lint-content "a.scm" "/tmp/a.scm"
                  (string-append (repeat-char #\a 100) "\n")
                  (lint-default-config *default-lint-rules*)
                  *default-lint-rules*)))

(test-equal "line-length-exceeds"
  '((style/line-length 1 101))
  (let ((diags (lint-content "a.scm" "/tmp/a.scm"
                             (string-append (repeat-char #\a 101) "\n")
                             (lint-default-config *default-lint-rules*)
                             *default-lint-rules*)))
    (map (lambda (d) (list (lint-diagnostic-rule-id d)
                           (lint-diagnostic-line d)
                           (lint-diagnostic-col d)))
         diags)))

(test-equal "trailing-whitespace-clean"
  '()
  (diag-rule-ids
    (lint-content "a.scm" "/tmp/a.scm"
                  "(define x 1)\n"
                  (lint-default-config *default-lint-rules*)
                  *default-lint-rules*)))

(test-equal "trailing-whitespace-detected"
  '((style/trailing-whitespace 1 13))
  (let ((diags (lint-content "a.scm" "/tmp/a.scm"
                             "(define x 1)  \n"
                             (lint-default-config *default-lint-rules*)
                             *default-lint-rules*)))
    (map (lambda (d) (list (lint-diagnostic-rule-id d)
                           (lint-diagnostic-line d)
                           (lint-diagnostic-col d)))
         diags)))

(test-equal "newline-at-eof-empty-clean"
  '()
  (diag-rule-ids
    (lint-content "empty.scm" "/tmp/empty.scm"
                  ""
                  (lint-default-config *default-lint-rules*)
                  *default-lint-rules*)))

(test-equal "newline-at-eof-missing"
  '(style/newline-at-eof)
  (diag-rule-ids
    (lint-content "a.scm" "/tmp/a.scm"
                  "(define x 1)"
                  (lint-default-config *default-lint-rules*)
                  *default-lint-rules*)))

(test-equal "definition-length-clean"
  '()
  (diag-rule-ids
    (lint-content "a.scm" "/tmp/a.scm"
                  "(define (ok)\n  (+ 1 2))\n"
                  (lint-default-config *default-lint-rules*)
                  *default-lint-rules*)))

(test-equal "definition-length-exceeds-custom"
  '(style/definition-length)
  (let ((cfg (lint-merge-config
               (lint-default-config *default-lint-rules*)
               '((rules (style/definition-length (max-lines 3))))
               *default-lint-rules*)))
    (diag-rule-ids
      (lint-content "a.scm" "/tmp/a.scm"
                    "(define (long-fn)\n  1\n  2\n  3)\n"
                    cfg
                    *default-lint-rules*))))

(test-equal "file-length-clean-and-exceeds"
  '(() (style/file-length))
  (let ((cfg (lint-merge-config
               (lint-default-config *default-lint-rules*)
               '((rules (style/file-length (max-lines 5))))
               *default-lint-rules*)))
    (list
      (diag-rule-ids (lint-content "a.scm" "/tmp/a.scm" (make-n-lines 5) cfg *default-lint-rules*))
      (diag-rule-ids (lint-content "a.scm" "/tmp/a.scm" (make-n-lines 6) cfg *default-lint-rules*)))))

;; --- Rule exception isolation ---

(test-equal "rule-exception-becomes-internal-error"
  '((linter/internal-error error))
  (let* ((boom (make-lint-rule 'custom/boom 'warning '() 'text
                               (lambda (ctx) (error "boom!"))))
         (rules (cons boom *default-lint-rules*))
         (cfg (lint-default-config rules))
         (diags (lint-content "a.scm" "/tmp/a.scm" "(+ 1 2)\n" cfg rules)))
    (map (lambda (d) (list (lint-diagnostic-rule-id d)
                           (lint-diagnostic-severity d)))
         diags)))

;; --- Suppression directives and errors ---

(test-equal "suppress-disable-line-and-next-line"
  '()
  (diag-rule-ids
    (lint-content "a.scm" "/tmp/a.scm"
                  (string-append
                    "(define x 1) ; npl-lint-disable-line style/trailing-whitespace \n"
                    "; npl-lint-disable-next-line style/line-length\n"
                    (repeat-char #\z 120) "\n")
                  (lint-default-config *default-lint-rules*)
                  *default-lint-rules*)))

(test-equal "suppress-region-disable-until-eof"
  '()
  (diag-rule-ids
    (lint-content "a.scm" "/tmp/a.scm"
                  "; npl-lint-disable style/trailing-whitespace\n(define a 1) \n(define b 2) \n"
                  (lint-default-config *default-lint-rules*)
                  *default-lint-rules*)))

(test-equal "suppress-region-re-enabled"
  '(4)
  (let ((diags (lint-content "a.scm" "/tmp/a.scm"
                             (string-append
                               "; npl-lint-disable style/trailing-whitespace\n"
                               "(define a 1) \n"
                               "; npl-lint-enable style/trailing-whitespace\n"
                               "(define b 2) \n")
                             (lint-default-config *default-lint-rules*)
                             *default-lint-rules*)))
    (diag-lines diags)))

(test-equal "suppress-errors-missing-unknown-unpaired"
  '((linter/suppression error 1)
    (linter/suppression error 2)
    (linter/suppression error 3))
  (let ((diags (lint-content "a.scm" "/tmp/a.scm"
                             (string-append
                               "; npl-lint-disable-line\n"
                               "; npl-lint-disable-line style/does-not-exist\n"
                               "; npl-lint-enable style/line-length\n")
                             (lint-default-config *default-lint-rules*)
                             *default-lint-rules*)))
    (map (lambda (d) (list (lint-diagnostic-rule-id d)
                           (lint-diagnostic-severity d)
                           (lint-diagnostic-line d)))
         diags)))

(test-assert "suppress-errors-cannot-be-suppressed"
  (let ((diags (lint-content "a.scm" "/tmp/a.scm"
                             "; npl-lint-disable linter/suppression\n; npl-lint-enable style/line-length\n"
                             (lint-default-config *default-lint-rules*)
                             *default-lint-rules*)))
    (and (= (length diags) 2)
         (eq? (lint-diagnostic-rule-id (car diags)) 'linter/suppression)
         (eq? (lint-diagnostic-rule-id (cadr diags)) 'linter/suppression))))

;; --- Config merge & validation ---

(test-equal "config-merge-and-disable"
  '()
  (let ((cfg (lint-merge-config
               (lint-default-config *default-lint-rules*)
               '((exclude "generated")
                 (rules (style/line-length (enabled #f))))
               *default-lint-rules*)))
    (diag-rule-ids
      (lint-content "a.scm" "/tmp/a.scm"
                    (string-append (repeat-char #\x 140) "\n")
                    cfg
                    *default-lint-rules*))))

(test-assert "config-syntax-rules-opt-in-by-default"
  (let ((cfg (lint-default-config *default-lint-rules*)))
    (and (not (lint-rule-enabled? cfg 'style/sexpr-depth))
         (not (lint-rule-enabled? cfg 'style/import-sort))
         (not (lint-rule-enabled? cfg 'style/export-sort))
         (not (lint-rule-enabled? cfg 'definition/unused))
         (not (lint-rule-enabled? cfg 'reachability/unused-import))
         (lint-rule-enabled? cfg 'module/circular-dependency)
         (lint-rule-enabled? cfg 'package/boundary))))

(test-assert "config-rejects-unknown-key"
  (guard (exn ((lint-config-error? exn) #t) (else #f))
    (lint-merge-config (lint-default-config *default-lint-rules*)
                       '((bogus 123))
                       *default-lint-rules*)
    #f))

(test-assert "config-rejects-unknown-rule"
  (guard (exn ((lint-config-error? exn) #t) (else #f))
    (lint-merge-config (lint-default-config *default-lint-rules*)
                       '((rules (style/nonexistent (enabled #f))))
                       *default-lint-rules*)
    #f))

(test-assert "config-rejects-bad-value-type"
  (guard (exn ((lint-config-error? exn) #t) (else #f))
    (lint-merge-config (lint-default-config *default-lint-rules*)
                       '((rules (style/line-length (max-length "100"))))
                       *default-lint-rules*)
    #f))

;; --- Syntax-layer rules (opt-in, shared frontend) ---

(test-equal "syntax-sexpr-depth"
  '(() (style/sexpr-depth))
  (let ((cfg (enable-syntax-rule 'style/sexpr-depth '(max-depth 3))))
    (list
      (diag-rule-ids (lint-content "a.scm" "/tmp/a.scm" "(a (b (c)))\n" cfg *default-lint-rules*))
      (diag-rule-ids (lint-content "a.scm" "/tmp/a.scm" "(a (b (c (d))))\n" cfg *default-lint-rules*)))))

(test-equal "syntax-import-sort"
  '(() (style/import-sort))
  (let ((cfg (enable-syntax-rule 'style/import-sort)))
    (list
      (diag-rule-ids
        (lint-content "a.scm" "/tmp/a.scm"
                      "(import (npl fs) (scheme base) (scheme write))\n"
                      cfg *default-lint-rules*))
      (diag-rule-ids
        (lint-content "a.scm" "/tmp/a.scm"
                      "(import (scheme write) (scheme base))\n"
                      cfg *default-lint-rules*)))))

(test-equal "syntax-export-sort"
  '(() (style/export-sort))
  (let ((cfg (enable-syntax-rule 'style/export-sort)))
    (list
      (diag-rule-ids
        (lint-content "a.sld" "/tmp/a.sld"
                      "(define-library (demo)\n  (export alpha beta)\n  (import (scheme base)))\n"
                      cfg *default-lint-rules*))
      (diag-rule-ids
        (lint-content "a.sld" "/tmp/a.sld"
                      "(define-library (demo)\n  (export beta alpha)\n  (import (scheme base)))\n"
                      cfg *default-lint-rules*)))))

(test-equal "syntax-unused-definition"
  '(() (definition/unused))
  (let ((cfg (enable-syntax-rule 'definition/unused)))
    (list
      (diag-rule-ids
        (lint-content "a.sld" "/tmp/a.sld"
                      "(define-library (demo)\n  (export pub)\n  (import (scheme base))\n  (begin\n    (define (helper x) x)\n    (define (pub x) (helper x))))\n"
                      cfg *default-lint-rules*))
      (diag-rule-ids
        (lint-content "a.sld" "/tmp/a.sld"
                      "(define-library (demo)\n  (export pub)\n  (import (scheme base))\n  (begin\n    (define (dead x) x)\n    (define (pub x) x)))\n"
                      cfg *default-lint-rules*)))))

(test-equal "syntax-unused-import"
  '(() (reachability/unused-import))
  (let ((cfg (enable-syntax-rule 'reachability/unused-import)))
    (list
      (diag-rule-ids
        (lint-content "a.sld" "/tmp/a.sld"
                      "(define-library (demo)\n  (export pub)\n  (import (only (scheme base) define +))\n  (begin (define (pub x) (+ x 1))))\n"
                      cfg *default-lint-rules*))
      (diag-rule-ids
        (lint-content "a.sld" "/tmp/a.sld"
                      "(define-library (demo)\n  (export pub)\n  (import (only (scheme base) define +))\n  (begin (define (pub x) x)))\n"
                      cfg *default-lint-rules*)))))

;; --- Project & package rules ---

(test-equal "project-circular-dependency-detected"
  '(module/circular-dependency)
  (with-temp-dir
    (lambda (root)
      (write-file-string (path-join root "a.sld")
                         "(define-library (demo a)\n  (import (demo b)))\n")
      (write-file-string (path-join root "b.sld")
                         "(define-library (demo b)\n  (import (demo a)))\n")
      (diag-rule-ids
        (lint-directory root (lint-default-config *default-lint-rules*) *default-lint-rules* #f)))))

(test-equal "project-acyclic-clean"
  '()
  (with-temp-dir
    (lambda (root)
      (write-file-string (path-join root "a.sld")
                         "(define-library (demo a)\n  (import (demo b)))\n")
      (write-file-string (path-join root "b.sld")
                         "(define-library (demo b)\n  (import (scheme base)))\n")
      (diag-rule-ids
        (lint-directory root (lint-default-config *default-lint-rules*) *default-lint-rules* #f)))))

(test-equal "package-boundary-mismatch"
  '(package/boundary)
  (with-temp-dir
    (lambda (root)
      (write-file-string (path-join root "package.meta")
                         "(package (schema-version 3) (name demo) (version \"0.1.0\") (libraries ((demo foo) \"foo.sld\")))\n")
      (write-file-string (path-join root "foo.sld")
                         "(define-library (demo bar)\n  (import (scheme base)))\n")
      (diag-rule-ids
        (lint-directory root (lint-default-config *default-lint-rules*) *default-lint-rules* #f)))))

;; --- Deterministic sorting & JSON output schema ---

(test-equal "json-output-schema"
  '((version . 1)
    ("a.scm" 1 11 "warning" "style/line-length"))
  (let* ((cfg (lint-merge-config
                (lint-default-config *default-lint-rules*)
                '((rules (style/line-length (max-length 10))))
                *default-lint-rules*))
         (diags (lint-content "a.scm" "/tmp/a.scm"
                              (string-append (repeat-char #\a 12) "\n")
                              cfg
                              *default-lint-rules*))
         (parsed (string->json (lint-format-json diags)))
         (arr (cdr (assq 'diagnostics parsed)))
         (first-d (vector-ref arr 0)))
    (list (assq 'version parsed)
          (list (cdr (assq 'path first-d))
                (cdr (assq 'line first-d))
                (cdr (assq 'col first-d))
                (cdr (assq 'severity first-d))
                (cdr (assq 'rule-id first-d))))))

;; --- Directory discovery excludes ---

(test-equal "discover-lint-files-excludes-dirs"
  '("src/ok.scm")
  (with-temp-dir
    (lambda (root)
      (make-directory* (path-join root "src"))
      (make-directory* (path-join root "build"))
      (make-directory* (path-join root "ignored"))
      (write-file-string (path-join root "src/ok.scm") "(+ 1 2)\n")
      (write-file-string (path-join root "build/gen.scm") "(+ 1 2)\n")
      (write-file-string (path-join root "ignored/skip.scm") "(+ 1 2)\n")
      (map car (discover-lint-files root
                                    (cons "ignored" *default-lint-excludes*)
                                    #f)))))


;; --- Public API export coverage ---

(test-assert "lint-diagnostic-record-and-formatters"
  (let* ((d1 (make-lint-diagnostic "a.scm" 1 1 'warning 'style/line-length "too long"))
         (d2 (make-lint-diagnostic "b.scm" 2 3 'error 'linter/suppression "bad directive"))
         (sorted (lint-sort-diagnostics (list d2 d1)))
         (line-txt (lint-format-diagnostic-text d1))
         (all-txt (lint-format-text sorted)))
    (and (lint-diagnostic? d1)
         (string=? (lint-diagnostic-path d1) "a.scm")
         (string=? (lint-diagnostic-message d1) "too long")
         (lint-diagnostic<? d1 d2)
         (equal? sorted (list d1 d2))
         (string? line-txt)
         (string? all-txt)
         (> (string-length all-txt) (string-length line-txt)))))

(test-assert "lint-rule-context-and-default-sets"
  (let* ((r (car *default-text-rules*))
         (cfg (lint-default-config *default-lint-rules*))
         (cfg2 (lint-with-extra-excludes cfg '("custom-skip")))
         (ctx (make-lint-context "x.scm" "/tmp/x.scm" "(+ 1 2)\n" #("(+ 1 2)") #t cfg '((+ 1 2)))))
    (and (lint-rule? r)
         (symbol? (lint-rule-id r))
         (symbol? (lint-rule-severity r))
         (list? (lint-rule-config-keys r))
         (eq? (lint-rule-layer r) 'text)
         (procedure? (lint-rule-check r))
         (pair? *default-syntax-rules*)
         (pair? *default-project-rules*)
         (member "custom-skip" (lint-config-excludes cfg2))
         (= (lint-rule-option cfg 'style/line-length 'max-length 0) 100)
         (lint-context? ctx)
         (string=? (lint-context-path ctx) "x.scm")
         (string=? (lint-context-abs-path ctx) "/tmp/x.scm")
         (string=? (lint-context-content ctx) "(+ 1 2)\n")
         (= (vector-length (lint-context-lines ctx)) 1)
         (lint-context-ends-with-newline? ctx)
         (eq? (lint-context-rule-config ctx) cfg)
         (pair? (lint-context-forms ctx)))))

(test-assert "lint-config-file-and-error-accessors"
  (with-temp-dir
    (lambda (root)
      (let ((cfg-path (path-join root ".npl-lint.scm"))
            (bad-path (path-join root "bad-lint.scm"))
            (src-path (path-join root "sample.scm")))
        (write-file-string cfg-path "((exclude \"gen\"))\n")
        (write-file-string bad-path "((unknown-key 1))\n")
        (write-file-string src-path "(define x 1)\n")
        (let* ((loaded (lint-read-config-file cfg-path *default-lint-rules*))
               (diags (lint-file "sample.scm" src-path loaded *default-lint-rules*))
               (err-ok (guard (exn
                                ((lint-config-error? exn)
                                 (and (string? (lint-config-error-message exn))
                                      (list? (lint-config-error-irritants exn)))))
                         (lint-read-config-file bad-path *default-lint-rules*)
                         #f)))
          (and (member "gen" (lint-config-excludes loaded))
               (null? diags)
               err-ok))))))

(test-assert "lint-suppression-helpers"
  (let* ((supp (lint-collect-suppressions
                 "s.scm"
                 #(";; npl-lint-disable-next-line style/line-length"
                   "(define x 1)")
                 '("style/line-length")))
         (d (make-lint-diagnostic "s.scm" 2 1 'warning 'style/line-length "long")))
    (lint-diagnostic-suppressed? d supp)))

(test-end "npl-lint")
(finish-tests "npl-lint")
