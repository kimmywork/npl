(import (scheme base) (scheme char) (scheme cxr) (scheme file) (scheme process-context)
        (scheme read) (scheme time) (scheme write) (npl doc) (npl fmt) (npl fs) (npl json) (npl lint)
        (npl lsp) (npl platform) (npl process) (npl rainbow)
        (only (npl cli args-fold) args-fold option)
        (only (npl list) append-map every filter-map find)
        (only (npl sort) list-sort)
        (only (scheme internal frontend) profile-parse-rules profile-rules-ignore?)
        (only (npl string) string-contains string-join string-prefix? string-suffix? string-trim-both)
        (only (npl thread) make-thread thread-start! thread-join! thread-sleep!
                           make-mutex mutex-lock! mutex-unlock!))

(include "../../lib/npl/compiler/version.scm" "io.scm" "manifest.scm" "resolve.scm" "native.scm" "cache.scm" "test.scm" "lint.scm" "fmt.scm" "lsp.scm" "rainbow.scm" "coverage.scm" "coverage-report.scm" "doc.scm" "commands.scm")

(define (report condition)
  (let ((port (current-error-port)))
    (display "npl: " port)
    (if (error-object? condition)
        (begin
          (display (error-object-message condition) port)
          (for-each (lambda (item) (display " " port) (write item port))
                    (error-object-irritants condition)))
        (write condition port))
    (newline port)))

(guard (condition (else (report condition) (exit 1)))
  (exit (npl-main (cdr (command-line)))))
