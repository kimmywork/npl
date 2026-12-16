;; (srfi 275 path) — Basic Paths, re-exported from (npl uri path).
(define-library (srfi 275 path)
  (export empty-path empty-absolute-path build-path
          list->relative-path list->absolute-path
          string->path string->relative-path string->absolute-path
          path? path-string? relative-path? absolute-path? empty-path?
          rfc3987-path-rootless? rfc3987-path-noscheme?
          rfc3987-path-abempty? rfc3987-path-absolute?
          path-length path-ref path-update path=?
          remove-dot-segments merge-paths path->string path-segments
          char-set:path)
  (import (npl uri path)))
