;; SRFI 226 fluid component alias (singular library name per erratum).
(define-library (srfi 226 fluid)
  (export set! define-fluid define-thread-fluid define-fluidified
          fluid-let fluid-let* fluid-parameter)
  (import (npl control fluids)))
