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

;;; Walk up from `start-dir` to find `.nplfmt.scm`, stopping at project root (`npl.toml`/`.git`) or FS root.
(define (fmt-find-config-file start-dir)
  (let loop ((dir start-dir))
    (let ((candidate (path-join dir ".nplfmt.scm")))
      (cond
        ((fs-file? candidate) candidate)
        ((or (fs-file? (path-join dir "npl.toml"))
             (fs-directory? (path-join dir ".git")))
         #f)
        (else
         (let ((parent (path-dirname dir)))
           (if (or (not (string? parent))
                   (string=? parent "")
                   (string=? parent dir))
               #f
               (loop parent))))))))

(define (fmt-load-effective-config root-dir config-path no-config? width-override)
  (let* ((cfg-file (cond
                     (no-config? #f)
                     (config-path config-path)
                     (else (fmt-find-config-file root-dir)))))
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

;;; Atomically stage formatted output to an exclusive temp file beside `path`,
;;; preserve permissions, and replace `path` only after flush+close succeed.
(define (fmt-write-file-atomic path content)
  (let* ((target-p (if (fs-symlink? path)
                       (fs-realpath path)
                       path))
         (st (fs-stat target-p))
         (orig-mode (and st (fs-stat-mode st)))
         (opened (%open-exclusive-temp-file (string-append target-p ".fmt.tmp"))))
    (unless (pair? opened)
      (error "cannot create temporary file for fmt" target-p))
    (let ((tmp-p (car opened))
          (port (cdr opened))
          (renamed? #f))
      (dynamic-wind
        (lambda () #f)
        (lambda ()
          (write-string content port)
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
            (guard (e (else #f)) (fs-delete-file tmp-p))))))))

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
                           ;; Phase 1: read & format all files in memory before touching disk,
                           ;; so any parse/IO error in a batch leaves every original file untouched.
                           (let loop ((fs (cdr files-res)) (pending '()) (had-err? #f))
                             (if (null? fs)
                                 (cond
                                   (had-err? 2)
                                   ((null? pending) 0)
                                   (diff?
                                    (for-each
                                      (lambda (entry)
                                        (display (fmt-unified-diff (car entry)
                                                                   (cadr entry)
                                                                   (caddr entry))))
                                      (reverse pending))
                                    (if check? 1 0))
                                   (check?
                                    (for-each
                                      (lambda (entry)
                                        (display (car entry) (current-error-port))
                                        (newline (current-error-port)))
                                      (reverse pending))
                                    1)
                                   (else
                                    ;; Phase 2: atomically stage & replace each changed file
                                    (let wloop ((ws (reverse pending)) (write-err? #f))
                                      (if (null? ws)
                                          (if write-err? 2 0)
                                          (let ((entry (car ws)))
                                            (let ((ok?
                                                   (guard (exn
                                                            (else
                                                             (fmt-report-error "IO error writing" (car entry))
                                                             #f))
                                                     (fmt-write-file-atomic (car entry) (caddr entry))
                                                     #t)))
                                              (wloop (cdr ws) (or write-err? (not ok?)))))))))
                                 (let ((path (car fs)))
                                   (guard (exn
                                            (else
                                             (fmt-report-error "IO error reading" path)
                                             (loop (cdr fs) pending #t)))
                                     (let ((src (read-file-string path)))
                                       (let-values (((clean? formatted err) (fmt-check-string src cfg)))
                                         (cond
                                           (err
                                            (fmt-report-error
                                              (string-append path ":"
                                                             (number->string (+ 1 (cst-error-line err))) ":"
                                                             (number->string (+ 1 (cst-error-col err))) ": "
                                                             (cst-error-message err)))
                                            (loop (cdr fs) pending #t))
                                           (clean?
                                            (loop (cdr fs) pending had-err?))
                                           (else
                                            (loop (cdr fs)
                                                  (cons (list path src formatted) pending)
                                                  had-err?))))))))))))))))))))
