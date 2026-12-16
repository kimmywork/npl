;; (srfi 180) — JSON (SRFI 180) re-exported from (npl json).
(define-library (srfi 180)
  (export json-error? json-error-reason
          json-null?
          json-nesting-depth-limit json-number-of-character-limit
          json-generator json-fold
          json-read json-lines-read json-sequence-read
          json-accumulator json-write)
  (import (npl json)))
