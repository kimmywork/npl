;; (npl lint) — Built-in NPL linter core engine, text, syntax, and project/package rules.
(define-library (npl lint)
  (export
    ;; Diagnostics
    make-lint-diagnostic lint-diagnostic?
    lint-diagnostic-path lint-diagnostic-line lint-diagnostic-col
    lint-diagnostic-severity lint-diagnostic-rule-id lint-diagnostic-message
    lint-diagnostic<? lint-sort-diagnostics
    lint-format-diagnostic-text lint-format-text lint-format-json
    ;; Rules & context
    make-lint-rule lint-rule?
    lint-rule-id lint-rule-severity lint-rule-config-keys
    lint-rule-layer lint-rule-check
    make-lint-context lint-context?
    lint-context-path lint-context-abs-path lint-context-content
    lint-context-lines lint-context-ends-with-newline?
    lint-context-rule-config lint-context-forms
    *default-text-rules*
    *default-syntax-rules*
    *default-project-rules*
    *default-lint-rules*
    ;; Configuration
    lint-config-error? lint-config-error-message lint-config-error-irritants
    *default-lint-excludes*
    lint-default-config lint-config-excludes
    lint-rule-enabled? lint-rule-option
    lint-merge-config lint-read-config-file lint-with-extra-excludes
    ;; Suppressions
    lint-collect-suppressions lint-diagnostic-suppressed?
    ;; Engine
    lint-content lint-file discover-lint-files lint-directory)
  (import (scheme base)
          (scheme char)
          (scheme cxr)
          (scheme file)
          (scheme read)
          (only (scheme internal frontend)
                datum-bytevector? datum-char? datum-false?
                datum-keyword? datum-string? datum-string-text
                datum-symbol? datum-symbol-name
                datum-true? datum-vector? datum-vector-items
                parse-source-text with-frontend-error-handler)
          (only (npl fs) fs-directory? fs-file? fs-list-directory fs-realpath
                         fs-symlink? path-basename path-join path-normalize
                         path-separator? read-file-string)
          (only (npl json) json->string)
          (only (npl list) any every filter find)
          (only (npl sort) list-sort)
          (only (npl string) string-join string-prefix? string-suffix? string-tokenize))
  (include "lint/types.scm"
           "lint/rules.scm"
           "lint/syntax-rules.scm"
           "lint/project-rules.scm"
           "lint/config.scm"
           "lint/suppress.scm"
           "lint/engine.scm")
  (begin
    (define *default-lint-rules*
      (append *default-text-rules*
              *default-syntax-rules*
              *default-project-rules*))))
