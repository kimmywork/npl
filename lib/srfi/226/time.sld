;; SRFI 226 time component alias.
(define-library (srfi 226 time)
  (export current-time time? seconds+)
  (import (npl control time)))
