; Compiled frontend entry points exposed to tools running under npli (such as
; npl-lsp).  npli registers its own (scheme internal frontend-runtime) bound
; directly to the compiled frontend linked into npli
; (lib/scheme/internal/evaluator-session.scm), so importing these helpers under
; npli avoids parsing and interpreting the entire (scheme internal frontend)
; library from source.
(define-library (scheme internal frontend-runtime)
  (export frontend-source-bindings
          frontend-error?
          nplm-init-search-paths!)
  (import (only (scheme internal frontend)
                frontend-source-bindings
                frontend-error?
                nplm-init-search-paths!)))
