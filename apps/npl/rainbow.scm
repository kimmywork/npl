;; `npl rainbow` subcommand — locate and optionally auto-fix missing/mismatched parens.

(define (rainbow-usage)
  (display
    (string-append
      "usage: npl rainbow [options] [PATH]\n"
      "options:\n"
      "  --fix              apply verified parenthesis fixes in place\n"
      "  --fix-preview      show proposed fixes without modifying files\n"
      "  --output FORMAT    output format: text (default) or json\n"
      "  --color MODE       ANSI coloring: auto (default), always, or never\n"
      "  --exclude DIR      exclude directory name (repeatable)\n"
      "  -h, --help         show this help and exit\n")))

(define (rainbow-report-error message . irritants)
  (let ((port (current-error-port)))
    (display "npl rainbow: " port)
    (display message port)
    (for-each (lambda (item) (display " " port) (write item port)) irritants)
    (newline port))
  2)

(define (rainbow-ansi-auto?)
  (let ((no-color (environment "NO_COLOR" #f))
        (force-color (or (environment "FORCE_COLOR" #f)
                         (environment "CLICOLOR_FORCE" #f)))
        (term (environment "TERM" "")))
    (cond
      ((and force-color (not (string=? force-color "0"))) #t)
      (no-color #f)
      ((string=? (string-downcase term) "dumb") #f)
      ((windows-host?)
       ;; Enable ANSI on Windows terminals known to support VT100 sequences
       ;; (Windows Terminal, VS Code, MSYS2/mintty, ConEmu, ANSICON); stay plain on legacy cmd.exe.
       (or (and (environment "WT_SESSION" #f) #t)
           (and (environment "ANSICON" #f) #t)
           (and (environment "TERM_PROGRAM" #f) #t)
           (let ((conemu (environment "ConEmuANSI" "")))
             (string=? (string-upcase conemu) "ON"))
           (let ((t (string-downcase term)))
             (or (string-contains t "xterm")
                 (string-contains t "ansi")
                 (string-contains t "color")
                 (string-contains t "cygwin")
                 (string-contains t "msys")))))
      (else #t))))

(define (rainbow-resolve-color mode)
  (cond
    ((eq? mode 'always) #t)
    ((eq? mode 'never) #f)
    (else (rainbow-ansi-auto?))))

(define (rainbow-command args manifest)
  (let ((fix? #f)
        (preview? #f)
        (output-format 'text)
        (color-mode 'auto)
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
        (option '("fix") #f #f
          (lambda (opt name arg) (set! fix? #t) (values)))
        (option '("fix-preview") #f #f
          (lambda (opt name arg) (set! preview? #t) (values)))
        (option '("output") #t #f
          (lambda (opt name arg)
            (cond
              ((and arg (string=? arg "text")) (set! output-format 'text))
              ((and arg (string=? arg "json")) (set! output-format 'json))
              (else (record-err "--output must be 'text' or 'json'" arg)))
            (values)))
        (option '("color") #t #f
          (lambda (opt name arg)
            (cond
              ((and arg (string=? arg "auto")) (set! color-mode 'auto))
              ((and arg (string=? arg "always")) (set! color-mode 'always))
              ((and arg (string=? arg "never")) (set! color-mode 'never))
              (else (record-err "--color must be 'auto', 'always', or 'never'" arg)))
            (values)))
        (option '("exclude") #t #f
          (lambda (opt name arg)
            (if (or (not arg) (string=? arg ""))
                (record-err "--exclude requires a directory name")
                (set! extra-excludes (cons arg extra-excludes)))
            (values))))
      (lambda (opt name arg . seeds)
        (record-err "unknown rainbow option" name)
        (values))
      (lambda (operand . seeds)
        (set! operands (cons operand operands))
        (values)))
    (cond
      (show-help? (rainbow-usage) 0)
      (parse-err (apply rainbow-report-error parse-err))
      ((and fix? preview?)
       (rainbow-report-error "cannot combine --fix and --fix-preview"))
      ((> (length operands) 1)
       (rainbow-report-error "usage: npl rainbow [options] [PATH]"))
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
              (rainbow-report-error "failed to read target" target (cdr exists-res)))
             ((not (cdr exists-res))
              (rainbow-report-error "target path does not exist" target))
             (else
              (let* ((excludes (append *default-lint-excludes* (reverse extra-excludes)))
                     (npl-store (guard (exn (else #f)) (path-join (npl-home) "store")))
                     (files-res
                      (guard (exn
                               (else
                                (cons 'err (if (error-object? exn)
                                               (error-object-message exn)
                                               exn))))
                        (cons 'ok (if (fs-directory? target)
                                      (discover-lint-files target excludes npl-store)
                                      (list (cons (path-basename target) target))))))
                     (files (if (eq? (car files-res) 'ok) (cdr files-res) '())))
                (if (eq? (car files-res) 'err)
                    (rainbow-report-error "failed to read target" target (cdr files-res))
                    (let* ((use-color? (and (eq? output-format 'text) (rainbow-resolve-color color-mode)))
                    (all-issues '())
                    (remaining-issues '())
                    (fixed-files 0)
                    (source-map '()))
               (let ((io-err #f))
               (for-each
                 (lambda (entry)
                   (unless io-err
                   (guard (exn
                            (else
                             (set! io-err
                                   (list (car entry)
                                         (if (error-object? exn)
                                             (error-object-message exn)
                                             exn)))))
                   (let* ((disp (car entry))
                          (abs-p (cdr entry))
                          (text (read-file-string abs-p)))
                     (cond
                       (fix?
                        (let-values (((ok? patched issues) (rainbow-fix-text disp text)))
                          (when (pair? issues)
                            (set! source-map
                                  (cons (cons disp (cons (rainbow-split-lines text)
                                                         (rainbow-compute-bracket-depths disp text)))
                                        source-map))
                            (set! all-issues (append all-issues issues))
                            (if ok?
                                (begin
                                  (let* ((target-p (if (fs-symlink? abs-p)
                                                       (fs-realpath abs-p)
                                                       abs-p))
                                         (st (fs-stat target-p))
                                         (orig-mode (and st (fs-stat-mode st)))
                                         (opened (%open-exclusive-temp-file
                                                   (string-append target-p ".rainbow.tmp"))))
                                    (unless (pair? opened)
                                      (error "cannot create temporary file for fix" target-p))
                                    (let ((tmp-p (car opened))
                                          (port (cdr opened))
                                          (renamed? #f))
                                      (dynamic-wind
                                        (lambda () #f)
                                        (lambda ()
                                          (write-string patched port)
                                          (flush-output-port port)
                                          (close-output-port port)
                                          (set! port #f)
                                          (when orig-mode
                                            (fs-chmod tmp-p orig-mode))
                                          (fs-rename tmp-p target-p)
                                          (set! renamed? #t))
                                        (lambda ()
                                          (when port
                                            (let ((p port))
                                              (set! port #f)
                                              (guard (e (else #f)) (close-output-port p))))
                                          (unless renamed?
                                            (guard (e (else #f)) (fs-delete-file tmp-p)))))))
                                  (set! fixed-files (+ fixed-files 1)))
                                (set! remaining-issues (append remaining-issues issues))))))
                       (else
                        (let ((issues (rainbow-analyze-text disp text)))
                          (when (pair? issues)
                            (set! source-map
                                  (cons (cons disp (cons (rainbow-split-lines text)
                                                         (rainbow-compute-bracket-depths disp text)))
                                        source-map))
                            (set! all-issues (append all-issues issues))
                            (set! remaining-issues (append remaining-issues issues))))))))))
                 files)
               (if io-err
                   (rainbow-report-error "failed to process file" (car io-err) (cadr io-err))
               (begin
               (cond
                 ((eq? output-format 'json)
                  (display (rainbow-format-json (if fix? remaining-issues all-issues))))
                 (else
                  (when (pair? all-issues)
                    (display (rainbow-format-text all-issues source-map use-color?)))
                  (when (and fix? (> fixed-files 0))
                    (display (string-append "npl rainbow: fixed "
                                            (number->string fixed-files)
                                            " file(s)\n")))
                  (when (and preview? (pair? all-issues))
                    (display "npl rainbow: preview only (no files modified)\n"))))
               (if (null? remaining-issues) 0 1)))))))))))))))
