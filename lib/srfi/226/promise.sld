;; SRFI 226 promise component alias.
(define-library (srfi 226 promise)
  (export delay delay-force force make-promise promise?)
  (import (npl control promises)))
