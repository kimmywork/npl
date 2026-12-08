;; SRFI 226 exception component alias.
(define-library (srfi 226 exception)
  (export with-exception-handler
          exception-handler-stack
          raise
          raise-continuable
          guard)
  (import (npl control exceptions)))
