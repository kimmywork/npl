;; (npl control exceptions) — SRFI 226 exception component.
(define-library (npl control exceptions)
  (export with-exception-handler
          exception-handler-stack
          raise
          raise-continuable
          guard)
  (import (scheme base)
          (npl control marks))
  (begin
    (define handler-stack-mark-key (list 'srfi-226-handler-stack))

    (define (exception-handler-stack)
      (continuation-mark-set->list
        (current-continuation-marks)
        handler-stack-mark-key))))
