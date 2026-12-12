(import (scheme base) (scheme file) (scheme read) (scheme write)
        (scheme process-context)
        (npl process)
        (only (npl fs) make-directory* delete-directory* path-join)
        (only (npl test util) read-text-file write-text))

(define compiler (or (get-environment-variable "NPLC") "build/bin/nplc"))
(define npl "build/bin/npl")
(define root "tests/compiler-checks/p28")
(define work (make-temporary-directory))
(define (tmp name) (path-join work name))
(define (fixture name) (path-join root name))

(define (run args output)
  (let ((status (run-process* args #f output #f)))
    (unless (= status 0)
      (error "dependency command failed" args status))))

(define (read-rows path)
  (call-with-input-file path
    (lambda (port)
      (let loop ((row (read port)) (rows ()))
        (if (eof-object? row)
            (reverse rows)
            (loop (read port) (cons row rows)))))))

(define (row-key row)
  (if (and (pair? row) (string? (car row))) (car row) #f))

(define (find-row key rows)
  (if (null? rows)
      #f
      (if (and (row-key (car rows))
               (string=? key (row-key (car rows))))
          (car rows)
          (find-row key (cdr rows)))))

(define (row-file-path input)
  (if (and (pair? input)
           (or (eq? (car input) 'source) (eq? (car input) 'interface)))
      (cdr input)
      input))

(define (row-files row)
  (map row-file-path (car (cdr row))))

(define (contains-string? value values)
  (if (null? values)
      #f
      (if (string=? value (car values))
          #t
          (contains-string? value (cdr values)))))

(define (assert-includes label value values)
  (unless (contains-string? value values)
    (error "missing dependency input" label value values)))

(define (assert-no-row label key rows)
  (when (find-row key rows)
    (error "unexpected standalone dependency row" label key rows)))

(define (check-pure-library)
  (let* ((output (tmp "standalone.deps"))
         (args (list compiler "--emit=deps" "-I" root
                     (fixture "standalone.sld"))))
    (run args output)
    (let ((row (find-row "review/standalone" (read-rows output))))
      (unless row (error "pure define-library input was not reported"))
      (assert-includes "standalone source" (fixture "standalone.sld")
                       (row-files row))
      (assert-includes "include owner" (fixture "standalone-body.scm")
                       (row-files row)))))

(define (check-inline-library)
  (let* ((output (tmp "inline.deps"))
         (args (list compiler "--emit=deps" "-I" root
                     (fixture "inline-program.scm"))))
    (run args output)
    (assert-no-row "inline library" "review/inline" (read-rows output))))

(define (check-interface-load)
  (let ((iface (tmp "iface/review/dep.nplm")))
    (make-directory* (tmp "iface/review"))
    (run (list compiler "--module" "-c" "-I" (tmp "iface")
               "--nplm-out" iface "-o" (tmp "dep.o")
               (fixture "dep.sld")) #f)
    (let ((client (tmp "client.scm")) (output (tmp "interface.deps")))
      (call-with-output-file client
        (lambda (port)
          (display "(import (review dep) (scheme write))\n" port)
          (display "dep-value\n" port)))
      (run (list compiler "--emit=deps" "-I" (tmp "iface") client) output)
      (unless (find-row "review/dep" (read-rows output))
        (error "interface-backed library was not reported" (read-text-file output))))))

(define (check-manifest-library-name)
  (let* ((directory (tmp "manifest"))
         (meta (path-join directory "package.meta"))
         (source (path-join directory "library.sld"))
         (output (tmp "manifest.out"))
         (error-output (tmp "manifest.err")))
    (make-directory* directory)
    (write-text meta
      "(package (schema-version 3) (name demo) (version \"0.1.0\") (libraries ((demo answer) \"library.sld\")))\n")
    (write-text source
      "(define-library (demo \"answer\") (export answer) (import (scheme base)) (begin (define answer 42)))\n")
    (let ((status (run-process* (list npl "--manifest" meta "pkg" "resolve")
                                #f output error-output)))
      (when (= 0 status)
        (error "accepted string library component" status (read-text-file error-output))))
    (write-text source
      "(define-library (demo answer) (export answer) (import (scheme base)) (begin (define answer 42)))\n")
    (let ((status (run-process* (list npl "--manifest" meta "pkg" "resolve")
                                #f output error-output)))
      (unless (= 0 status)
        (error "rejected symbol library component" status (read-text-file error-output))))))

(dynamic-wind
  (lambda () #f)
  (lambda ()
    (check-pure-library)
    (check-inline-library)
    (check-interface-load)
    (check-manifest-library-name)
    (display "driver deps: PASS\n"))
  (lambda () (delete-directory* work)))
