;; Shared-frontend syntax-layer lint rules for (npl lint).
;;
;; All syntax rules reuse (scheme internal frontend)'s parse-source-text and
;; datum accessors so no duplicate Scheme reader is introduced. Rules in this
;; module are opt-in (disabled by default) and can be enabled in .npl-lint.scm.

(define (lint-datum->sym-string d)
  (cond
    ((datum-symbol? d) (datum-symbol-name d))
    ((symbol? d) (symbol->string d))
    (else #f)))

(define (lint-datum-head-is? form name)
  (and (pair? form)
       (let ((h (lint-datum->sym-string (car form))))
         (and h (string=? h name)))))

(define (lint-datum-text d)
  (cond
    ((datum-symbol? d) (datum-symbol-name d))
    ((datum-string? d) (string-append "\"" (datum-string-text d) "\""))
    ((symbol? d) (symbol->string d))
    ((number? d) (number->string d))
    ((string? d) (string-append "\"" d "\""))
    ((pair? d)
     (string-append "("
       (string-join (lint-proper-map lint-datum-text d) " ")
       ")"))
    (else "")))

(define (lint-proper-map proc lst)
  (let loop ((xs lst) (acc '()))
    (if (pair? xs)
        (loop (cdr xs) (cons (proc (car xs)) acc))
        (reverse acc))))

(define (lint-import-spec-key spec)
  (cond
    ((and (pair? spec)
          (let ((h (lint-datum->sym-string (car spec))))
            (and h (member h '("only" "except" "prefix" "rename"))))
          (pair? (cdr spec)))
     (lint-import-spec-key (cadr spec)))
    (else (lint-datum-text spec))))

(define (lint-export-spec-key spec)
  (cond
    ((and (lint-datum-head-is? spec "rename")
          (pair? (cdr spec)) (pair? (cddr spec)))
     (lint-datum-text (caddr spec)))
    (else (lint-datum-text spec))))

(define (lint-collect-form-symbols form acc)
  (cond
    ((datum-symbol? form) (cons (datum-symbol-name form) acc))
    ((symbol? form) (cons (symbol->string form) acc))
    ((pair? form)
     (lint-collect-form-symbols (cdr form)
       (lint-collect-form-symbols (car form) acc)))
    (else acc)))

(define (lint-datum-atom? d)
  (or (datum-symbol? d)
      (datum-keyword? d)
      (datum-string? d)
      (datum-char? d)
      (datum-bytevector? d)
      (datum-true? d)
      (datum-false? d)))

(define (lint-form-max-depth form)
  (cond
    ((lint-datum-atom? form) 0)
    ((datum-vector? form)
     (+ 1 (let loop ((xs (datum-vector-items form)) (best 0))
            (if (pair? xs)
                (loop (cdr xs) (max best (lint-form-max-depth (car xs))))
                best))))
    ((pair? form)
     (+ 1 (let loop ((xs form) (best 0))
            (if (pair? xs)
                (loop (cdr xs) (max best (lint-form-max-depth (car xs))))
                best))))
    (else 0)))

(define (lint-forms-from-ctx ctx)
  (lint-context-forms ctx))

(define (lint-check-sexpr-depth ctx)
  (let* ((path (lint-context-path ctx))
         (cfg (lint-context-rule-config ctx))
         (sev (lint-rule-option cfg 'style/sexpr-depth 'severity 'warning))
         (max-depth (lint-rule-option cfg 'style/sexpr-depth 'max-depth 8))
         (forms (lint-forms-from-ctx ctx)))
    (let loop ((rest forms) (idx 1) (acc '()))
      (if (null? rest)
          (reverse acc)
          (let ((d (lint-form-max-depth (car rest))))
            (if (> d max-depth)
                (loop (cdr rest) (+ idx 1)
                      (cons (make-lint-diagnostic
                              path idx 1 sev 'style/sexpr-depth
                              (string-append "s-expression nesting depth "
                                             (number->string d)
                                             " exceeds maximum "
                                             (number->string max-depth)))
                            acc))
                (loop (cdr rest) (+ idx 1) acc)))))))

(define (lint-check-sorted-specs path sev rule-id label specs key-fn)
  (let loop ((rest specs) (prev #f) (acc '()))
    (if (null? rest)
        (reverse acc)
        (let ((cur (key-fn (car rest))))
          (if (and prev (string<? cur prev))
              (loop (cdr rest) cur
                    (cons (make-lint-diagnostic
                            path 1 1 sev rule-id
                            (string-append label " '" cur
                                           "' is out of sorted order after '"
                                           prev "'"))
                          acc))
              (loop (cdr rest) cur acc))))))

(define (lint-library-clauses form)
  (if (and (lint-datum-head-is? form "define-library")
           (pair? (cdr form)) (pair? (cddr form)))
      (cddr form)
      '()))

(define (lint-check-import-sort ctx)
  (let* ((path (lint-context-path ctx))
         (cfg (lint-context-rule-config ctx))
         (sev (lint-rule-option cfg 'style/import-sort 'severity 'warning))
         (forms (lint-forms-from-ctx ctx)))
    (apply append
           (map (lambda (form)
                  (cond
                    ((lint-datum-head-is? form "import")
                     (lint-check-sorted-specs
                       path sev 'style/import-sort "import"
                       (cdr form) lint-import-spec-key))
                    ((lint-datum-head-is? form "define-library")
                     (apply append
                            (map (lambda (cl)
                                   (if (lint-datum-head-is? cl "import")
                                       (lint-check-sorted-specs
                                         path sev 'style/import-sort "import"
                                         (cdr cl) lint-import-spec-key)
                                       '()))
                                 (lint-library-clauses form))))
                    (else '())))
                forms))))

(define (lint-check-export-sort ctx)
  (let* ((path (lint-context-path ctx))
         (cfg (lint-context-rule-config ctx))
         (sev (lint-rule-option cfg 'style/export-sort 'severity 'warning))
         (forms (lint-forms-from-ctx ctx)))
    (apply append
           (map (lambda (form)
                  (if (lint-datum-head-is? form "define-library")
                      (apply append
                             (map (lambda (cl)
                                    (if (lint-datum-head-is? cl "export")
                                        (lint-check-sorted-specs
                                          path sev 'style/export-sort "export"
                                          (cdr cl) lint-export-spec-key)
                                        '()))
                                  (lint-library-clauses form)))
                      '()))
                forms))))

(define (lint-define-name form)
  (and (lint-datum-head-is? form "define")
       (pair? (cdr form))
       (let ((target (cadr form)))
         (cond
           ((pair? target) (lint-datum->sym-string (car target)))
           (else (lint-datum->sym-string target))))))

(define (lint-contains-macro-or-eval? forms)
  (let ((syms (apply append (map (lambda (f) (lint-collect-form-symbols f '())) forms))))
    (and (any (lambda (s) (member s '("define-syntax" "syntax-rules" "eval"))) syms)
         #t)))

(define (lint-count-symbol-occurrences target forms)
  (let ((count 0))
    (define (walk f)
      (cond
        ((datum-symbol? f)
         (when (string=? (datum-symbol-name f) target)
           (set! count (+ count 1))))
        ((symbol? f)
         (when (string=? (symbol->string f) target)
           (set! count (+ count 1))))
        ((pair? f)
         (walk (car f))
         (walk (cdr f)))))
    (for-each walk forms)
    count))

(define (lint-export-names-of-library form)
  (apply append
         (map (lambda (cl)
                (if (lint-datum-head-is? cl "export")
                    (let loop ((xs (cdr cl)) (acc '()))
                      (if (null? xs)
                          acc
                          (let ((s (car xs)))
                            (cond
                              ((and (lint-datum-head-is? s "rename")
                                    (pair? (cdr s)))
                               (let ((orig (lint-datum->sym-string (cadr s))))
                                 (loop (cdr xs) (if orig (cons orig acc) acc))))
                              (else
                               (let ((nm (lint-datum->sym-string s)))
                                 (loop (cdr xs) (if nm (cons nm acc) acc))))))))
                    '()))
              (lint-library-clauses form))))

(define (lint-check-unused-definitions ctx)
  (let* ((path (lint-context-path ctx))
         (cfg (lint-context-rule-config ctx))
         (sev (lint-rule-option cfg 'definition/unused 'severity 'warning))
         (forms (lint-forms-from-ctx ctx)))
    (apply append
           (map (lambda (form)
                  (if (lint-datum-head-is? form "define-library")
                      (let* ((clauses (lint-library-clauses form))
                             (exports (lint-export-names-of-library form))
                             (bodies (apply append
                                            (map (lambda (cl)
                                                   (if (lint-datum-head-is? cl "begin")
                                                       (cdr cl)
                                                       '()))
                                                 clauses))))
                        (if (lint-contains-macro-or-eval? bodies)
                            '()
                            (let loop ((rest bodies) (acc '()))
                              (if (null? rest)
                                  (reverse acc)
                                  (let ((name (lint-define-name (car rest))))
                                    (if (and name
                                             (not (string-prefix? "_" name))
                                             (not (member name exports))
                                             (<= (lint-count-symbol-occurrences name bodies) 1))
                                        (loop (cdr rest)
                                              (cons (make-lint-diagnostic
                                                      path 1 1 sev 'definition/unused
                                                      (string-append "unused internal definition: "
                                                                     name))
                                                    acc))
                                        (loop (cdr rest) acc)))))))
                      '()))
                forms))))

(define (lint-only-imported-names spec)
  (cond
    ((and (lint-datum-head-is? spec "only")
          (pair? (cdr spec)) (pair? (cddr spec)))
     (let loop ((xs (cddr spec)) (acc '()))
       (if (null? xs)
           (reverse acc)
           (let ((nm (lint-datum->sym-string (car xs))))
             (loop (cdr xs) (if nm (cons nm acc) acc))))))
    (else '())))

(define (lint-check-unused-imports ctx)
  (let* ((path (lint-context-path ctx))
         (cfg (lint-context-rule-config ctx))
         (sev (lint-rule-option cfg 'reachability/unused-import 'severity 'warning))
         (forms (lint-forms-from-ctx ctx)))
    (apply append
           (map (lambda (form)
                  (if (lint-datum-head-is? form "define-library")
                      (let* ((clauses (lint-library-clauses form))
                             (bodies (apply append
                                            (map (lambda (cl)
                                                   (if (lint-datum-head-is? cl "begin")
                                                       (cdr cl)
                                                       '()))
                                                 clauses)))
                             (imports (apply append
                                             (map (lambda (cl)
                                                    (if (lint-datum-head-is? cl "import")
                                                        (cdr cl)
                                                        '()))
                                                  clauses))))
                        (if (lint-contains-macro-or-eval? bodies)
                            '()
                            (apply append
                                   (map (lambda (spec)
                                          (let ((names (lint-only-imported-names spec)))
                                            (let loop ((ns names) (acc '()))
                                              (if (null? ns)
                                                  (reverse acc)
                                                  (let ((nm (car ns)))
                                                    (if (= (lint-count-symbol-occurrences nm bodies) 0)
                                                        (loop (cdr ns)
                                                              (cons (make-lint-diagnostic
                                                                      path 1 1 sev
                                                                      'reachability/unused-import
                                                                      (string-append
                                                                        "unused imported binding '"
                                                                        nm "' from "
                                                                        (lint-import-spec-key spec)))
                                                                    acc))
                                                        (loop (cdr ns) acc)))))))
                                        imports))))
                      '()))
                forms))))

(define *default-syntax-rules*
  (list
    (make-lint-rule 'style/sexpr-depth 'warning '(max-depth) 'syntax lint-check-sexpr-depth)
    (make-lint-rule 'style/import-sort 'warning '() 'syntax lint-check-import-sort)
    (make-lint-rule 'style/export-sort 'warning '() 'syntax lint-check-export-sort)
    (make-lint-rule 'definition/unused 'warning '() 'syntax lint-check-unused-definitions)
    (make-lint-rule 'reachability/unused-import 'warning '() 'syntax lint-check-unused-imports)))
