;; (srfi 192) — Port Positioning, re-exported from (npl port position).
(define-library (srfi 192)
  (export port-has-port-position?
          port-position
          port-has-set-port-position!?
          set-port-position!
          make-i/o-invalid-position-error
          i/o-invalid-position-error?)
  (import (npl port position)))
