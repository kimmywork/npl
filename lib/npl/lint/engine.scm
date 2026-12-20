;; Core execution engine and file discovery for (npl lint).

(define (lint-split-content-lines content)
  (let ((len (string-length content)))
    (if (= len 0)
        (values (vector) #t)
        (let ((ends-nl? (char=? (string-ref content (- len 1)) #\newline)))
          (let loop ((i 0) (start 0) (acc '()))
            (cond
              ((>= i len)
               (let ((final (if (= start len)
                                acc
                                (cons (let ((raw (substring content start len)))
                                        (let ((rlen (string-length raw)))
                                          (if (and (> rlen 0)
                                                   (char=? (string-ref raw (- rlen 1)) #\return))
                                              (substring raw 0 (- rlen 1))
                                              raw)))
                                      acc))))
                 (values (list->vector (reverse final)) ends-nl?)))
              ((char=? (string-ref content i) #\newline)
               (let* ((raw-end (if (and (> i start)
                                        (char=? (string-ref content (- i 1)) #\return))
                                   (- i 1)
                                   i))
                      (line (substring content start raw-end)))
                 (loop (+ i 1) (+ i 1) (cons line acc))))
              (else
               (loop (+ i 1) start acc))))))))

(define (lint-error-message exn)
  (cond
    ((error-object? exn) (error-object-message exn))
    ((string? exn) exn)
    (else "unexpected rule error")))

(define (lint-parse-with-frontend path content)
  (let ((err-msg #f))
    (let ((forms (guard (exn
                          (else
                           (set! err-msg (lint-error-message exn))
                           #f))
                   (call-with-current-continuation
                     (lambda (abort)
                       (with-frontend-error-handler
                         (lambda (msg)
                           (set! err-msg (if (string? msg) msg "syntax error"))
                           (abort #f))
                         (lambda ()
                           (parse-source-text content))))))))
      (if err-msg
          (values #f (make-lint-diagnostic path 1 1 'error 'linter/internal-error
                                           (string-append "frontend parse failed: " err-msg)))
          (values (or forms '()) #f)))))

(define (lint-run-rule rule ctx)
  (guard (exn
           (else
            (list (make-lint-diagnostic
                    (lint-context-path ctx) 1 1 'error 'linter/internal-error
                    (string-append "rule '" (lint-rule-id->string (lint-rule-id rule))
                                   "' threw: " (lint-error-message exn))))))
    ((lint-rule-check rule) ctx)))

(define (lint-file-layer-rule? rule)
  (let ((layer (lint-rule-layer rule)))
    (or (eq? layer 'text) (eq? layer 'syntax))))

(define (lint-project-layer-rule? rule)
  (let ((layer (lint-rule-layer rule)))
    (or (eq? layer 'project) (eq? layer 'package))))

(define (lint-content path abs-path content config rules)
  (let-values (((lines ends-nl?) (lint-split-content-lines content)))
    (let* ((file-rules (filter lint-file-layer-rule? rules))
           (enabled-rules (filter (lambda (r) (lint-rule-enabled? config (lint-rule-id r)))
                                  file-rules))
           (needs-syntax? (any (lambda (r) (eq? (lint-rule-layer r) 'syntax)) enabled-rules))
           (known-ids (map (lambda (r) (lint-rule-id->string (lint-rule-id r))) rules))
           (suppressions (lint-collect-suppressions path lines known-ids))
           (supp-errors (cadddr suppressions)))
      (let-values (((forms parse-err)
                    (if needs-syntax?
                        (lint-parse-with-frontend path content)
                        (values '() #f))))
        (let* ((ctx (make-lint-context path abs-path content lines ends-nl? config (or forms '())))
               (raw-diags
                 (apply append
                        (map (lambda (rule)
                               (if (and (eq? (lint-rule-layer rule) 'syntax) parse-err)
                                   '()
                                   (lint-run-rule rule ctx)))
                             enabled-rules)))
               (all-raw (if parse-err (cons parse-err raw-diags) raw-diags))
               (kept (filter (lambda (d) (not (lint-diagnostic-suppressed? d suppressions)))
                             all-raw)))
          (lint-sort-diagnostics (append kept supp-errors)))))))

(define (lint-file path abs-path config rules)
  (let ((content (read-file-string abs-path)))
    (lint-content path abs-path content config rules)))

(define (lint-strip-trailing-sep p)
  (let ((n (string-length p)))
    (if (and (> n 1) (path-separator? (string-ref p (- n 1))))
        (lint-strip-trailing-sep (substring p 0 (- n 1)))
        p)))

(define (lint-path-under-prefix? path prefix)
  (if (or (not prefix) (string=? prefix ""))
      #f
      (let* ((norm-path (lint-strip-trailing-sep (path-normalize path)))
             (norm-prefix (lint-strip-trailing-sep (path-normalize prefix)))
             (plen (string-length norm-prefix)))
        (and (<= plen (string-length norm-path))
             (string=? (substring norm-path 0 plen) norm-prefix)
             (or (= (string-length norm-path) plen)
                 (path-separator? (string-ref norm-path plen)))))))

(define (lint-path-within-root? candidate root-real)
  (let ((resolved (guard (err (else #f)) (fs-realpath candidate))))
    (and resolved (lint-path-under-prefix? resolved root-real))))

(define (lint-relative-display path root)
  (let* ((np (path-normalize path))
         (nr (path-normalize root))
         (rlen (string-length nr)))
    (cond
      ((string=? np nr) (path-basename np))
      ((and (> (string-length np) rlen)
            (string=? (substring np 0 rlen) nr)
            (path-separator? (string-ref np rlen)))
       (substring np (+ rlen 1) (string-length np)))
      (else np))))

(define (lint-source-file? name)
  (or (string-suffix? ".scm" name)
      (string-suffix? ".sld" name)))

(define (discover-lint-files root-dir excludes npl-home-store)
  (let ((store-lex
          (if (and npl-home-store (not (string=? npl-home-store "")))
              (path-normalize npl-home-store)
              #f))
        (store-real
          (if (and npl-home-store (not (string=? npl-home-store "")))
              (guard (err (else #f))
                (fs-realpath npl-home-store))
              #f))
        (root-real (guard (err (else (path-normalize root-dir))) (fs-realpath root-dir)))
        (visited-dirs '())
        (files '()))
    (define (under-store? full)
      (or (and store-lex (lint-path-under-prefix? full store-lex))
          (and store-real
               (or (lint-path-under-prefix? full store-real)
                   (let ((real (guard (err (else #f)) (fs-realpath full))))
                     (and real (lint-path-under-prefix? real store-real)))))))
    (define (walk dir)
      (let ((dir-real (guard (err (else (path-normalize dir))) (fs-realpath dir))))
        (unless (member dir-real visited-dirs)
          (set! visited-dirs (cons dir-real visited-dirs))
          (let ((entries (list-sort string<? (fs-list-directory dir))))
            (for-each
              (lambda (name)
                (let ((full (path-join dir name)))
                  (cond
                    ((member name excludes) #f)
                    ((under-store? full) #f)
                    ((and (fs-symlink? full) (not (lint-path-within-root? full root-real))) #f)
                    ((fs-directory? full) (walk full))
                    ((and (fs-file? full) (lint-source-file? name))
                     (set! files (cons (cons (lint-relative-display full root-dir) full) files))))))
              entries)))))
    (walk root-dir)
    (list-sort (lambda (a b) (string<? (car a) (car b))) files)))

(define (lint-run-project-rule rule root-dir files config)
  (guard (exn
           (else
            (list (make-lint-diagnostic
                    (path-basename root-dir) 1 1 'error 'linter/internal-error
                    (string-append "rule '" (lint-rule-id->string (lint-rule-id rule))
                                   "' threw: " (lint-error-message exn))))))
    ((lint-rule-check rule) (list root-dir files config))))

(define (lint-directory root-dir config rules npl-home-store)
  (let* ((excludes (lint-config-excludes config))
         (files (discover-lint-files root-dir excludes npl-home-store))
         (file-diags (apply append
                            (map (lambda (entry)
                                   (lint-file (car entry) (cdr entry) config rules))
                                 files)))
         (proj-rules (filter (lambda (r)
                               (and (lint-project-layer-rule? r)
                                    (lint-rule-enabled? config (lint-rule-id r))))
                             rules))
         (proj-diags (apply append
                            (map (lambda (rule)
                                   (lint-run-project-rule rule root-dir files config))
                                 proj-rules))))
    (lint-sort-diagnostics (append file-diags proj-diags))))
