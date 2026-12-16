;; (srfi 37) — args-fold, re-exported from (npl cli args-fold).
(define-library (srfi 37)
  (export args-fold
          option
          option-names
          option-required-arg?
          option-optional-arg?
          option-processor)
  (import (npl cli args-fold)))
