(import (scheme base) (scheme char) (scheme cxr) (scheme file) (scheme process-context)
        (scheme read) (scheme write) (npl fs) (npl process)
        (only (npl list) every filter-map find)
        (only (npl sort) list-sort)
        (only (npl string) string-contains string-join string-prefix? string-suffix? string-trim-both)
        (only (npl unix) delete-environment-variable! set-environment-variable!))

(include "../../src/compiler/common/version.scm" "io.scm" "manifest.scm" "resolve.scm" "native.scm" "cache.scm" "commands.scm")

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
