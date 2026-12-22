; npli: persistent REPL and program runner over the shared NPL evaluator.
;
;   npli [--no-prompt]            interactive loop on standard input
;   npli FILE [ARG ...]           run FILE, then exit
;   npli -e EXPR ... [FILE ...]   evaluate expressions (then run FILE)
;   npli -l LIBRARY ...           first load a shared library of C functions
;   npli -h | --help
;
; A program sees (command-line) as (FILE ARG ...), like other R7RS runners.

(define NPLI-USAGE
"usage: npli [--no-prompt]
       npli [--stdlib-root DIR] FILE [ARG ...]
       npli [--stdlib-root DIR] -e EXPR [-e EXPR ...] [FILE [ARG ...]]
Options:
  --package-meta FILE  load shared prebuilt libraries for this platform
  --profile         instrument file execution for execution counts
  -l LIBRARY        load a shared library of C functions (docs/ffi.md)
  --version         show the NPL release version
")

(define (repl-exit-form? expression)
  (if (pair? expression)
      (if (if (symbol? (car expression))
              (string=? (symbol->string (car expression)) "exit") #f)
          (null? (cdr expression))
          #f)
      #f))

; Each value of a form is printed on its own line, except the unspecified
; value.
(define (repl-print-value value)
  (if (eval-unspecified? value)
      #f
      (begin (write value) (newline))))

(define (repl-print-values values)
  (if (pair? values)
      (begin
        (repl-print-value (car values))
        (repl-print-values (cdr values)))
      #f))

(define (repl-report-error condition)
  (display "error: " (current-error-port))
  (display (eval-condition-text condition) (current-error-port))
  (newline (current-error-port)))

; Any raise that reaches the top level of a form is reported; the session
; continues with the next form.
(define (repl-evaluate expression environment)
  (guard (condition (#t (repl-report-error condition)))
    (call-with-values
      (lambda () (eval-in-environment expression environment))
      (lambda values (repl-print-values values)))))

(define (repl-report-read-error message)
  (display "read error: " (current-error-port))
  (display message (current-error-port))
  (newline (current-error-port)))

(define (repl-read-result . maybe-port)
  (guard (exn
          ((error-object? exn) (vector #f (error-object-message exn)))
          (else (vector #f "read error")))
    (apply read-result maybe-port)))

; Evaluate every datum read from PORT until EOF, (exit), or a read error.
; Returns #t when the user evaluated (exit), #f to continue the REPL loop.
(define (repl-eval-port port environment)
  (let loop ()
    (let ((result (repl-read-result port)))
      (if (not (vector-ref result 0))
          (begin
            (repl-report-read-error (vector-ref result 1))
            #f)
          (let ((expression (vector-ref result 1)))
            (cond
              ((eof-object? expression) #f)
              ((repl-exit-form? expression) #t)
              (else
               (repl-evaluate expression environment)
               (loop))))))))

; Interactive TTY REPL powered by (npl readline) and (npl repl):
; line editing, multiline S-expression continuation, Tab completion over
; live environment bindings, and history persistence.
(define-c-primitive (npli-port-mid-line? (port any)) any
  "npl_port_mid_line_p")

(define (repl-readline-loop environment)
  (let ((history-path (repl-default-history-path)))
    (when history-path
      (guard (condition (#t #f))
        (readline-load-history! history-path)))
    (readline-set-completer!
      (repl-make-completer (lambda () (eval-environment-names environment))))
    (dynamic-wind
      (lambda () #f)
      (lambda ()
        (let loop ()
          (let ((entry (repl-read-entry readline "> " "... ")))
            (cond
              ((eof-object? entry) 0)
              ((repl-blank-or-comment? entry) (loop))
              (else
               (readline-add-history! entry)
               (if (repl-eval-port (open-input-string entry) environment)
                   0
                   (begin
                     (let ((out (current-output-port)))
                       (flush-output-port out)
                       (when (npli-port-mid-line? out)
                         (newline out)
                         (flush-output-port out)))
                     (loop))))))))
      (lambda ()
        (readline-set-completer! #f)
        (when history-path
          (guard (condition (#t #f))
            (readline-save-history! history-path)))))))

; Non-TTY / --no-prompt stream loop: reads directly from current-input-port so
; reader directives (e.g. #!fold-case) persist across lines in piped input.
(define (repl-stream-loop environment prompt?)
  (if prompt?
      (begin
        (display "> ")
        (flush-output-port (current-output-port))))
  (let ((result (repl-read-result)))
    (if (not (vector-ref result 0))
        (begin
          (repl-report-read-error (vector-ref result 1))
          (repl-stream-loop environment prompt?))
        (let ((expression (vector-ref result 1)))
          (if (eof-object? expression)
              0
              (if (repl-exit-form? expression)
                  0
                  (begin
                    (repl-evaluate expression environment)
                    (repl-stream-loop environment prompt?))))))))

(define (repl-loop environment prompt?)
  (if (and prompt? (readline-tty?))
      (repl-readline-loop environment)
      (repl-stream-loop environment prompt?)))

; ---------------- program runner ----------------

(define (npli-usage-error message)
  (display "npli: " (current-error-port))
  (display message (current-error-port))
  (newline (current-error-port))
  (display NPLI-USAGE (current-error-port))
  (exit 2))

; Evaluation errors terminate a program with status 70 (EX_SOFTWARE); a
; program's own (exit n) exits with n.
(define (npli-fail condition)
  (repl-report-error condition)
  (exit 70))

(define (npli-evaluate form environment)
  (guard (condition (#t (npli-fail condition)))
    (eval-in-environment form environment)))

(define (npli-evaluate-source source environment)
  (let ((port (open-input-string source)))
    (let loop ()
      (let ((form (read port)))
        (if (eof-object? form)
            0
            (begin
              (npli-evaluate form environment)
              (loop)))))))

; A shebang is a Unix script convention, not an R7RS datum.  It is accepted
; only at the start of a file run by npli; #!fold-case/other directives stay
; with the reader.  Replacing the line with spaces preserves line numbers.
(define (shebang-length text)
  (if (if (>= (string-length text) 2)
          (if (char=? (string-ref text 0) #\#)
              (char=? (string-ref text 1) #\!)
              #f)
          #f)
      (if (>= (string-length text) 3)
          (let ((third (string-ref text 2)))
            (if (if (char=? third #\/) #t (char=? third #\space))
                (let loop ((index 2))
                  (if (if (< index (string-length text))
                          (char=? (string-ref text index) #\newline)
                          #f)
                      index
                      (if (< index (string-length text))
                          (loop (+ index 1))
                          (string-length text))))
                #f))
          #f)
      #f))

(define (strip-shebang text)
  (let ((length (shebang-length text)))
    (if length
        (string-append (make-string length #\space)
                       (substring text length (string-length text)))
        text)))

(define (npli-run-file path arguments environment)
  (if (not (file-exists? path))
      (begin
        (display (string-append "npli: cannot open " path)
                 (current-error-port))
        (newline (current-error-port))
        (exit 66)))
  (set-command-line! (cons path arguments))
  (let ((script (resolve-script-path path))
        (previous (current-script-file)))
    (dynamic-wind
      (lambda () (set-script-file! script))
      (lambda ()
        (let ((text (guard (condition (#t (npli-fail condition)))
                      (read-file path))))
          (guard (condition (#t (npli-fail condition)))
            (cond
              ((cell-get PROFILE-MODE)
               (eval-load-profiled-file path text (strip-shebang text) environment))
              ((shebang-length text)
               (npli-evaluate-source (strip-shebang text) environment))
              (else (eval-load-file path environment))))))
      (lambda () (set-script-file! previous))))
  0)

; C functions declared with define-c-primitive resolve through npli and the
; libraries loaded here (runtime/ffi.c). The path is passed to dlopen as
; given, so a name without a slash is searched for by the system loader.
(define-c-primitive (npli-load-library (path string)) any
  "npl_ffi_load_library")

(define (npli-load! path)
  (let ((loaded (npli-load-library path)))
    (if (string? loaded)
        (begin
          (display (string-append "npli: cannot load " path ": " loaded)
                   (current-error-port))
          (newline (current-error-port))
          (exit 66)))))

; Options come first; the first non-option argument is the program and the
; rest are its arguments, never interpreted by npli.
(define (npli-apply-pending-loads! loads)
  (for-each
    (lambda (entry)
      (if (eq? (car entry) 'meta)
          (for-each npli-load! (package-meta-shared-files (cdr entry)))
          (npli-load! (cdr entry))))
    (reverse loads)))

(define (npli-enable-environment-profiling!)
  (when (and (not (cell-get PROFILE-MODE))
             (equal? (get-environment-variable "NPL_PROFILE_INTERPRETED") "1"))
    (profile-enable! 'npli)))

(define (npli-dispatch arguments expressions loads prompt?)
  (cond
    ((null? arguments)
     (if (cell-get PROFILE-MODE) (npli-usage-error "--profile requires a program file"))
     (npli-enable-environment-profiling!)
     (npli-apply-pending-loads! loads)
     (if (null? expressions)
         (repl-loop (interaction-environment) prompt?)
         (begin
           (npli-run-expressions (reverse expressions))
           0)))
    ((string=? (car arguments) "--version")
     (display "npli ")
     (display NPL-VERSION)
     (newline)
     0)
    ((if (string=? (car arguments) "-h") #t
         (string=? (car arguments) "--help"))
     (display NPLI-USAGE)
     0)
    ((string=? (car arguments) "--no-prompt")
     (npli-dispatch (cdr arguments) expressions loads #f))
    ((string=? (car arguments) "--profile")
     (profile-enable! 'npli)
     (npli-dispatch (cdr arguments) expressions loads prompt?))
    ((string=? (car arguments) "--stdlib-root")
     (if (null? (cdr arguments))
         (npli-usage-error "--stdlib-root needs a directory"))
     (set-eval-standard-root! (car (cdr arguments)))
     (npli-dispatch (cdr (cdr arguments)) expressions loads prompt?))
    ((string=? (car arguments) "--package-meta")
     (if (null? (cdr arguments)) (npli-usage-error "--package-meta needs a file"))
     (npli-dispatch (cddr arguments) expressions
                    (cons (cons 'meta (cadr arguments)) loads) prompt?))
    ((string=? (car arguments) "-l")
     (if (null? (cdr arguments)) (npli-usage-error "-l needs a library"))
     (npli-dispatch (cdr (cdr arguments)) expressions
                    (cons (cons 'lib (car (cdr arguments))) loads) prompt?))
    ((string=? (car arguments) "-e")
     (if (null? (cdr arguments)) (npli-usage-error "-e needs an expression"))
     (npli-dispatch (cdr (cdr arguments))
                (cons (car (cdr arguments)) expressions) loads prompt?))
    ((string=? (car arguments) "--")
     (if (null? (cdr arguments)) (npli-usage-error "-- needs a program"))
     (npli-apply-pending-loads! loads)
     (npli-run (reverse expressions) (car (cdr arguments))
               (cdr (cdr arguments))))
    ((if (> (string-length (car arguments)) 1)
         (char=? (string-ref (car arguments) 0) #\-) #f)
     (npli-usage-error (string-append "unknown option " (car arguments))))
    (else
     (npli-apply-pending-loads! loads)
     (npli-run (reverse expressions) (car arguments) (cdr arguments)))))

(define (npli-run-expressions expressions)
  (let ((environment (interaction-environment)))
    (let loop ((rest expressions))
      (if (pair? rest)
          (begin
            (npli-evaluate-source (car rest) environment)
            (loop (cdr rest)))))))

(define (npli-run expressions path arguments)
  (npli-enable-environment-profiling!)
  (npli-run-expressions expressions)
  (npli-run-file path arguments (interaction-environment)))

; Standard library root: NPL_STDLIB_ROOT, then the install layout next to
; this executable, then the build-time default. --stdlib-root overrides all.
(define (npli-default-stdlib fallback)
  (let ((environment (get-environment-variable "NPL_STDLIB_ROOT")))
    (if (if environment (> (string-length environment) 0) #f)
        environment
        (let ((self (executable-path)))
          (let ((layout (if self
                            (string-append (path-directory self)
                                           "../share/npl/lib")
                            #f)))
            (if (if layout (file-exists? layout) #f) layout fallback))))))

(define (npli-main arguments default-stdlib)
  (set-eval-standard-root! (npli-default-stdlib default-stdlib))
  (npli-dispatch arguments '() '() #t))
