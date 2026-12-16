;; (srfi 193) — Command line, re-exported from (npl cli command-line).
(define-library (srfi 193)
  (export command-line
          command-name
          command-args
          script-file
          script-directory)
  (import (npl cli command-line)))
