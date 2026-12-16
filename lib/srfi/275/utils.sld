;; (srfi 275 utils) — Utilities, re-exported from (npl uri utils).
(define-library (srfi 275 utils)
  (export encode-string decode-string
          user-settable? host-settable? port-settable? path-settable?)
  (import (npl uri utils)))
