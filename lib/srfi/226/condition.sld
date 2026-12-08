;; SRFI 226 condition component alias.
(define-library (srfi 226 condition)
  (export &condition condition? simple-conditions
          &message make-message-condition message-condition? condition-message
          &irritants make-irritants-condition irritants-condition? condition-irritants
          &who make-who-condition who-condition? condition-who
          &serious make-serious-condition serious-condition?
          &violation make-violation violation?
          &assertion make-assertion-violation assertion-violation?
          &implementation-restriction make-implementation-restriction-violation
          implementation-restriction-violation?
          &non-continuable make-non-continuable-violation non-continuable-violation?
          condition)
  (import (npl control conditions)))
