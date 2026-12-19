;; Project and package-layer graph rules for (npl lint).
;;
;; Implements:
;;   - module/circular-dependency (project layer, default enabled, error)
;;   - package/boundary           (package layer, default enabled, warning)

(define (lint-extract-lib-key-datum name)
  (and (list? name) (pair? name)
       (let loop ((xs name) (acc '()))
         (if (null? xs)
             (string-join (reverse acc) "/")
             (let ((p (car xs)))
               (cond
                 ((symbol? p) (loop (cdr xs) (cons (symbol->string p) acc)))
                 ((and (exact-integer? p) (not (negative? p)))
                  (loop (cdr xs) (cons (number->string p) acc)))
                 (else #f)))))))

(define (lint-unwrap-import-lib spec)
  (cond
    ((and (list? spec) (pair? spec)
          (memq (car spec) '(only except prefix rename))
          (pair? (cdr spec)))
     (lint-unwrap-import-lib (cadr spec)))
    (else spec)))

(define (lint-read-single-datum path)
  (guard (exn (else #f))
    (call-with-input-file path
      (lambda (port)
        (let ((d (read port)))
          (if (eof-object? d) #f d))))))

(define (lint-parse-library-imports path)
  (let ((datum (lint-read-single-datum path)))
    (and (list? datum) (pair? datum) (eq? (car datum) 'define-library)
         (pair? (cdr datum))
         (let ((lib-key (lint-extract-lib-key-datum (cadr datum))))
           (and lib-key
                (let ((deps
                        (apply append
                               (map (lambda (cl)
                                      (if (and (list? cl) (pair? cl) (eq? (car cl) 'import))
                                          (let loop ((xs (cdr cl)) (acc '()))
                                            (if (null? xs)
                                                (reverse acc)
                                                (let ((k (lint-extract-lib-key-datum
                                                           (lint-unwrap-import-lib (car xs)))))
                                                  (loop (cdr xs)
                                                        (if (and k (not (member k acc)))
                                                            (cons k acc)
                                                            acc)))))
                                          '()))
                                    (cddr datum)))))
                  (list lib-key path (list-sort string<? deps))))))))

(define (lint-format-cycle-path cycle-keys)
  (string-join (map (lambda (k) (string-append "(" k ")")) cycle-keys) " -> "))

(define (lint-check-circular-dependency root-dir files config)
  (let* ((sev (lint-rule-option config 'module/circular-dependency 'severity 'error))
         (sld-files (filter (lambda (entry) (string-suffix? ".sld" (car entry))) files))
         (parsed (let loop ((xs sld-files) (acc '()))
                   (if (null? xs)
                       (reverse acc)
                       (let ((info (lint-parse-library-imports (cdar xs))))
                         (loop (cdr xs)
                               (if info
                                   (cons (list (car info) (caar xs) (caddr info)) acc)
                                   acc))))))
         (graph (list-sort (lambda (a b) (string<? (car a) (car b))) parsed))
         (visited '())
         (reported-cycles '())
         (diags '()))
    (define (node-entry key) (assoc key graph))
    (define (canonical-cycle cyc)
      (let* ((body (if (and (pair? cyc) (string=? (car cyc) (car (reverse cyc))))
                       (reverse (cdr (reverse cyc)))
                       cyc))
             (smallest (let loop ((xs body) (best #f))
                         (if (null? xs)
                             best
                             (loop (cdr xs)
                                   (if (or (not best) (string<? (car xs) best))
                                       (car xs)
                                       best))))))
        (let rot ((xs body) (prefix '()))
          (cond
            ((null? xs) body)
            ((string=? (car xs) smallest) (append xs (reverse prefix)))
            (else (rot (cdr xs) (cons (car xs) prefix)))))))
    (define (dfs key stack)
      (let ((entry (node-entry key)))
        (when entry
          (for-each
            (lambda (dep)
              (cond
                ((member dep stack)
                 (let* ((idx-tail (member dep (reverse stack)))
                        (cyc (if idx-tail (append idx-tail (list dep)) (list dep)))
                        (canon (canonical-cycle cyc)))
                   (unless (member canon reported-cycles)
                     (set! reported-cycles (cons canon reported-cycles))
                     (let ((start-entry (node-entry (car canon))))
                       (set! diags
                             (cons (make-lint-diagnostic
                                     (if start-entry (cadr start-entry) (cadr entry))
                                     1 1 sev 'module/circular-dependency
                                     (string-append
                                       "circular library dependency: "
                                       (lint-format-cycle-path (append canon (list (car canon))))))
                                   diags))))))
                ((not (member dep visited))
                 (dfs dep (cons dep stack)))))
            (caddr entry))
          (unless (member key visited)
            (set! visited (cons key visited))))))
    (for-each
      (lambda (entry)
        (let ((key (car entry)))
          (unless (member key visited)
            (dfs key (list key)))))
      graph)
    (reverse diags)))

(define (lint-relative-if-under path root-dir)
  (let ((norm (path-normalize path))
        (rnorm (path-normalize root-dir)))
    (let ((rlen (string-length rnorm)))
      (if (and (> (string-length norm) rlen)
               (string=? (substring norm 0 rlen) rnorm)
               (path-separator? (string-ref norm rlen)))
          (substring norm (+ rlen 1) (string-length norm))
          (path-basename norm)))))

(define (lint-check-package-boundary root-dir files config)
  (let* ((sev (lint-rule-option config 'package/boundary 'severity 'warning))
         (meta-path (path-join root-dir "package.meta")))
    (if (not (fs-file? meta-path))
        '()
        (let ((datum (lint-read-single-datum meta-path)))
          (if (not (and (list? datum) (pair? datum) (eq? (car datum) 'package)))
              (list (make-lint-diagnostic
                      "package.meta" 1 1 sev 'package/boundary
                      "invalid package.meta format: expected (package ...)"))
              (let* ((fields (cdr datum))
                     (libs-field (assq 'libraries fields))
                     (libs (if libs-field (cdr libs-field) '()))
                     (root-real (guard (e (else (path-normalize root-dir)))
                                  (fs-realpath root-dir)))
                     (diags '()))
                (for-each
                  (lambda (row)
                    (when (and (list? row) (= (length row) 2) (string? (cadr row)))
                      (let* ((declared-key (lint-extract-lib-key-datum (car row)))
                             (rel-path (cadr row))
                             (full-path (path-join root-dir rel-path)))
                        (cond
                          ((not declared-key)
                           (set! diags
                                 (cons (make-lint-diagnostic
                                         "package.meta" 1 1 sev 'package/boundary
                                         "invalid library name in package.meta")
                                       diags)))
                          ((not (fs-file? full-path))
                           (set! diags
                                 (cons (make-lint-diagnostic
                                         "package.meta" 1 1 sev 'package/boundary
                                         (string-append "declared library source missing: "
                                                        rel-path))
                                       diags)))
                          ((not (lint-path-within-root? full-path root-real))
                           (set! diags
                                 (cons (make-lint-diagnostic
                                         "package.meta" 1 1 sev 'package/boundary
                                         (string-append "declared library source escapes package: "
                                                        rel-path))
                                       diags)))
                          (else
                           (let ((def (lint-read-single-datum full-path)))
                             (when (and (list? def) (pair? def)
                                        (eq? (car def) 'define-library)
                                        (pair? (cdr def)))
                               (let ((actual-key (lint-extract-lib-key-datum (cadr def))))
                                 (when (and actual-key
                                            (not (string=? actual-key declared-key)))
                                   (set! diags
                                         (cons (make-lint-diagnostic
                                                 (lint-relative-if-under full-path root-dir)
                                                 1 1 sev 'package/boundary
                                                 (string-append
                                                   "library name mismatch: package.meta declares ("
                                                   declared-key ") but file defines ("
                                                   actual-key ")"))
                                               diags)))))))))))
                  libs)
                (reverse diags)))))))

(define *default-project-rules*
  (list
    (make-lint-rule 'module/circular-dependency 'error '() 'project
                    (lambda (ctx)
                      (lint-check-circular-dependency (car ctx) (cadr ctx) (caddr ctx))))
    (make-lint-rule 'package/boundary 'warning '() 'package
                    (lambda (ctx)
                      (lint-check-package-boundary (car ctx) (cadr ctx) (caddr ctx))))))
