(define-library (scheme read)
  (export read)
  (import (only (scheme internal reader) read-datum))
  (begin
    (define read read-datum)))
