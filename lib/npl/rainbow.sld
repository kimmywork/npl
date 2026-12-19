;; (npl rainbow) — Indentation- & structure-aware parenthesis pinpointer and auto-fixer.
(define-library (npl rainbow)
  (export
    rainbow-issue?
    rainbow-issue-path rainbow-issue-kind rainbow-issue-severity
    rainbow-issue-line rainbow-issue-col rainbow-issue-offset
    rainbow-issue-expected rainbow-issue-open-line rainbow-issue-open-col
    rainbow-issue-open-head rainbow-issue-confidence rainbow-issue-message
    rainbow-tokenize
    rainbow-text-balanced?
    rainbow-analyze-text
    rainbow-fix-text
    rainbow-compute-bracket-depths
    rainbow-colorize-line
    rainbow-split-lines
    rainbow-format-text
    rainbow-format-json)
  (import (scheme base)
          (scheme char)
          (scheme cxr)
          (only (npl json) json-null json->string)
          (only (npl list) any every filter)
          (only (npl sort) list-sort)
          (only (npl string) string-join))
  (include "rainbow/lexer.scm"
           "rainbow/analyze.scm"))
