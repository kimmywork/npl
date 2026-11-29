;; SRFI 226 thread-local component alias (singular library name per erratum).
(define-library (srfi 226 thread-local)
  (export make-thread-local thread-local? tlref tlset!)
  (import (npl control thread-locals)))
