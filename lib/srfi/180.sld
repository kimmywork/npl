;; (srfi 180) — JSON (SRFI 180) re-exported from (npl json).
(define-library (srfi 180)
  (export json-error? json-error-reason
          json-null json-object-key-type
          json-nesting-depth-limit json-number-of-character-limit
          json-read json-write
          json-fold json-generator
          json-lines-read json-sequence-read)
  (import (npl json)))
