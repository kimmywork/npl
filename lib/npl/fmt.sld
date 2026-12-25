;;; lib/npl/fmt.sld — Official NPL R7RS Scheme Code Formatter library
(define-library (npl fmt)
  (export
    ;; Configuration
    make-fmt-config
    default-fmt-config
    fmt-config?
    fmt-config-line-width
    fmt-config-if-style
    fmt-config-indent-specs
    fmt-config-with-width
    fmt-config-with-if-style
    fmt-config-with-indent-spec
    fmt-parse-config-forms
    fmt-load-config
    ;; Lossless CST / Lexer (shared with LSP & toolchain)
    make-cst-span
    cst-span?
    cst-span-start-offset
    cst-span-end-offset
    cst-span-start-line
    cst-span-start-col
    cst-span-end-line
    cst-span-end-col
    make-cst-token
    cst-token?
    cst-token-kind
    cst-token-text
    cst-token-span
    make-cst-node
    cst-node?
    cst-node-kind
    cst-node-value
    cst-node-children
    cst-node-span
    cst-error?
    cst-error-message
    cst-error-line
    cst-error-col
    cst-error-offset
    cst-tokenize
    cst-parse
    ;; Indentation (shared with LSP onTypeFormatting)
    lookup-indent-spec
    compute-child-indent
    fmt-compute-line-indent
    ;; Formatting & Diff
    fmt-string
    fmt-check-string
    fmt-unified-diff)
  (import (scheme base)
          (scheme char)
          (scheme cxr)
          (scheme file)
          (scheme read)
          (scheme write)
          (only (npl string cursor) string-split))
  (include "fmt/config.scm"
           "fmt/cst.scm"
           "fmt/indent.scm"
           "fmt/printer.scm"))
