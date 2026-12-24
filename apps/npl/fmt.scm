;; `npl fmt` subcommand implementation (issue #80).
;; Exit codes:
;;   0: success (formatted or already clean under --check)
;;   1: formatting differences found (with --check)
;;   2: parse / config / IO error (original files untouched)

(define (fmt-usage)
  (display
    (string-append
      "usage: npl fmt [options] [PATH...]\n"
      "options:\n"
      "  --check            do not modify files; exit 1 if any file would change\n"
      "  --diff             print unified diff without modifying files\n"
      "  --stdin            read from stdin, write formatted output to stdout\n"
      "  --width N          override target line width (default: 80)\n"
      "  --config FILE      read pure-data fmt config from FILE (default: .nplfmt.scm)\n"
      "  --no-config        ignore .nplfmt.scm and use defaults\n"
      "  -h, --help         show this help and exit\n")))

(define (fmt-report-error message . irritants)
  (let ((port (current-error-port)))
    (display "npl fmt: " port)
    (display message port)
    (for-each (lambda (item) (display " " port) (write item port)) irritants)
    (newline port))
  2)

(define (fmt-read-port-all port)
  (let ((out (open-output-string)))
    (let loop ()
      (let ((ch (read-char port)))
        (if (eof-object? ch)
            (get-output-string out)
            (begin
              (write-char ch out)
              (loop)))))))

(define (fmt-source-file? name)
  (or (string-suffix? ".scm" name)
      (string-suffix? ".sld" name)
      (string-suffix? ".npl" name)))

(define *fmt-default-excludes*
  '(".git" "build" "external" "node_modules" ".npl"))

(define (fmt-collect-files targets)
  (let ((acc '()))
    (define (walk path)
      (cond
        ((fs-directory? path)
         (for-each
           (lambda (name)
             (unless (member name *fmt-default-excludes*)
               (let ((full (path-join path name)))
                 (cond
                   ((fs-symlink? full) #f)
                   ((fs-directory? full) (walk full))
                   ((and (fs-file? full) (fmt-source-file? name))
                    (set! acc (cons full acc)))))))
           (list-sort string<? (fs-list-directory path))))
        ((fs-file? path)
         (set! acc (cons path acc)))
        (else
         (error "target path does not exist" path))))
    (for-each walk targets)
    (list-sort string<? acc)))

(define (fmt-load-effective-config root-dir config-path no-config? width-override)
  (let* ((auto-cfg (path-join root-dir ".nplfmt.scm"))
         (cfg-file (cond
                     (no-config? #f)
                     (config-path config-path)
                     ((fs-file? auto-cfg) auto-cfg)
                     (else #f))))
    (let-values (((cfg err)
                  (if cfg-file
                      (fmt-load-config cfg-file)
                      (values (default-fmt-config) #f))))
      (if err
          (values #f err)
          (values (if width-override
                      (fmt-config-with-width cfg width-override)
                      cfg)
                  #f)))))

(define (fmt-command args manifest)
  (let ((check? #f)
        (diff? #f)
        (stdin? #f)
        (width-override #f)
        (config-path #f)
        (no-config? #f)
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
        (option '("check") #f #f
          (lambda (opt name arg) (set! check? #t) (values)))
        (option '("diff") #f #f
          (lambda (opt name arg) (set! diff? #t) (values)))
        (option '("stdin") #f #f
          (lambda (opt name arg) (set! stdin? #t) (values)))
        (option '("no-config") #f #f
          (lambda (opt name arg) (set! no-config? #t) (values)))
        (option '("width") #t #f
          (lambda (opt name arg)
            (let ((n (and arg (string->number arg))))
              (if (and (exact-integer? n) (>= n 20))
                  (set! width-override n)
                  (record-err "--width requires an exact integer >= 20" arg)))
            (values)))
        (option '("config") #t #f
          (lambda (opt name arg)
            (if (or (not arg) (string=? arg ""))
                (record-err "--config requires a file path")
                (set! config-path (absolute arg)))
            (values))))
      (lambda (opt name arg . seeds)
        (record-err "unknown fmt option" name)
        (values))
      (lambda (operand . seeds)
        (set! operands (cons operand operands))
        (values)))
    (cond
      (show-help? (fmt-usage) 0)
      (parse-err (apply fmt-report-error parse-err))
      ((and config-path no-config?)
       (fmt-report-error "cannot combine --config and --no-config"))
      (else
       (let* ((cwd (fs-current-directory))
              (root-dir (if manifest (path-dirname (absolute manifest)) cwd)))
         (let-values (((cfg cfg-err)
                       (fmt-load-effective-config root-dir config-path no-config? width-override)))
           (if cfg-err
               (fmt-report-error cfg-err)
               (if stdin?
                   (let ((src (fmt-read-port-all (current-input-port))))
                     (let-values (((clean? formatted err) (fmt-check-string src cfg)))
                       (cond
                         (err
                          (fmt-report-error
                            (string-append "<stdin>:"
                                           (number->string (+ 1 (cst-error-line err))) ":"
                                           (number->string (+ 1 (cst-error-col err))) ": "
                                           (cst-error-message err))))
                         (diff?
                          (display (fmt-unified-diff "<stdin>" src formatted))
                          (if (and check? (not clean?)) 1 0))
                         (check?
                          (if clean? 0 1))
                         (else
                          (display formatted)
                          0))))
                   (let ((targets (if (null? operands)
                                      (list root-dir)
                                      (map absolute (reverse operands)))))
                     (let ((files-res
                            (guard (exn
                                     (else
                                      (cons 'err (if (error-object? exn)
                                                     (error-object-message exn)
                                                     "failed to collect files"))))
                              (cons 'ok (fmt-collect-files targets)))))
                       (if (eq? (car files-res) 'err)
                           (fmt-report-error (cdr files-res))
                           (let loop ((fs (cdr files-res)) (had-diff? #f) (had-err? #f))
                             (if (null? fs)
                                 (cond
                                   (had-err? 2)
                                   ((and check? had-diff?) 1)
                                   (else 0))
                                 (let ((path (car fs)))
                                   (guard (exn
                                            (else
                                             (fmt-report-error "IO error on" path)
                                             (loop (cdr fs) had-diff? #t)))
                                     (let ((src (read-file-string path)))
                                       (let-values (((clean? formatted err) (fmt-check-string src cfg)))
                                         (cond
                                           (err
                                            (fmt-report-error
                                              (string-append path ":"
                                                             (number->string (+ 1 (cst-error-line err))) ":"
                                                             (number->string (+ 1 (cst-error-col err))) ": "
                                                             (cst-error-message err)))
                                            (loop (cdr fs) had-diff? #t))
                                           (clean?
                                            (loop (cdr fs) had-diff? had-err?))
                                           (else
                                            (cond
                                              (diff?
                                               (display (fmt-unified-diff path src formatted)))
                                              (check?
                                               (display path (current-error-port))
                                               (newline (current-error-port)))
                                              (else
                                               (write-file-string path formatted)))
                                            (loop (cdr fs) #t had-err?))))))))))))))))))))
