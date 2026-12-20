;; `npl lint` subcommand implementation (issue #49 PR 1).

(define (lint-usage)
  (display
    (string-append
      "usage: npl lint [options] [PATH]\n"
      "options:\n"
      "  --config FILE      read lint configuration from FILE\n"
      "  --no-config        ignore .npl-lint.scm and use defaults\n"
      "  --output FORMAT    output format: text (default) or json\n"
      "  --exclude DIR      exclude directory name (repeatable)\n"
      "  -h, --help         show this help and exit\n")))

(define (lint-report-error message . irritants)
  (let ((port (current-error-port)))
    (display "npl lint: " port)
    (display message port)
    (for-each (lambda (item) (display " " port) (write item port)) irritants)
    (newline port))
  2)

(define (lint-default-root manifest)
  (let* ((cwd (fs-current-directory))
         (candidate (or manifest (manifest-find cwd))))
    (if candidate
        (path-dirname (absolute candidate))
        cwd)))

(define (lint-command args manifest)
  (let ((config-path #f)
        (no-config? #f)
        (output-format 'text)
        (extra-excludes '())
        (operands '())
        (show-help? #f)
        (parse-err #f))
    (define (record-err msg . irritants)
      (unless parse-err
        (set! parse-err (cons msg irritants))))
    (args-fold args
      (list
        (option '(#\h "help") #f #f
          (lambda (opt name arg) (set! show-help? #t) (values)))
        (option '("config") #t #f
          (lambda (opt name arg)
            (if (or (not arg) (string=? arg ""))
                (record-err "--config requires a file path")
                (set! config-path (absolute arg)))
            (values)))
        (option '("no-config") #f #f
          (lambda (opt name arg) (set! no-config? #t) (values)))
        (option '("output") #t #f
          (lambda (opt name arg)
            (cond
              ((and arg (string=? arg "text")) (set! output-format 'text))
              ((and arg (string=? arg "json")) (set! output-format 'json))
              (else (record-err "--output must be 'text' or 'json'" arg)))
            (values)))
        (option '("exclude") #t #f
          (lambda (opt name arg)
            (if (or (not arg) (string=? arg ""))
                (record-err "--exclude requires a directory name")
                (set! extra-excludes (cons arg extra-excludes)))
            (values))))
      (lambda (opt name arg . seeds)
        (record-err "unknown lint option" name)
        (values))
      (lambda (operand . seeds)
        (set! operands (cons operand operands))
        (values)))
    (cond
      (show-help? (lint-usage) 0)
      (parse-err (apply lint-report-error parse-err))
      ((and config-path no-config?)
       (lint-report-error "cannot combine --config and --no-config"))
      ((> (length operands) 1)
       (lint-report-error "usage: npl lint [options] [PATH]"))
      (else
       (let* ((target-arg (and (pair? operands) (car operands)))
              (target (if target-arg (absolute target-arg) (lint-default-root manifest))))
         (let ((exists-res
                (guard (exn
                         (else
                          (cons 'err (if (error-object? exn)
                                         (error-object-message exn)
                                         exn))))
                  (cons 'ok (fs-exists? target)))))
           (cond
             ((eq? (car exists-res) 'err)
              (lint-report-error "failed to read target" target (cdr exists-res)))
             ((not (cdr exists-res))
              (lint-report-error "target path does not exist" target))
           (else
            (let* ((is-dir? (guard (exn (else #f)) (fs-directory? target)))
                   (root-for-cfg (if is-dir? target (path-dirname target)))
                   (auto-cfg (path-join root-for-cfg ".npl-lint.scm"))
                   (auto-cfg-res
                    (if (or no-config? config-path)
                        (cons 'ok #f)
                        (guard (exn
                                 (else
                                  (cons 'err (list "failed to inspect lint config"
                                                   auto-cfg
                                                   (if (error-object? exn)
                                                       (error-object-message exn)
                                                       exn)))))
                          (cons 'ok (if (fs-file? auto-cfg) auto-cfg #f)))))
                   (cfg-file (cond
                               (no-config? #f)
                               (config-path config-path)
                               ((eq? (car auto-cfg-res) 'ok) (cdr auto-cfg-res))
                               (else #f)))
                   (config-res
                    (if (eq? (car auto-cfg-res) 'err)
                        auto-cfg-res
                        (guard (exn
                                 ((lint-config-error? exn)
                                  (cons 'err (cons (lint-config-error-message exn)
                                                   (lint-config-error-irritants exn))))
                                 (else
                                  (cons 'err (list "failed to load lint config"
                                                   (if (error-object? exn)
                                                       (error-object-message exn)
                                                       exn)))))
                          (let ((base (if cfg-file
                                          (lint-read-config-file cfg-file *default-lint-rules*)
                                          (lint-default-config *default-lint-rules*))))
                            (cons 'ok (lint-with-extra-excludes base (reverse extra-excludes))))))))
              (if (eq? (car config-res) 'err)
                  (apply lint-report-error (cdr config-res))
                  (let* ((config (cdr config-res))
                         (npl-store (guard (exn (else #f)) (path-join (npl-home) "store")))
                         (lint-res
                          (guard (exn
                                   (else
                                    (cons 'err (list "failed to read target" target
                                                     (if (error-object? exn)
                                                         (error-object-message exn)
                                                         exn)))))
                            (cons 'ok
                                  (if (fs-directory? target)
                                      (lint-directory target config *default-lint-rules* npl-store)
                                      (lint-file (path-basename target) target config *default-lint-rules*))))))
                    (if (eq? (car lint-res) 'err)
                        (apply lint-report-error (cdr lint-res))
                        (let ((diags (cdr lint-res)))
                          (if (eq? output-format 'json)
                              (display (lint-format-json diags))
                              (display (lint-format-text diags)))
                          (if (null? diags) 0 1))))))))))))))
