;; (npl xml) — XML 1.0 SXML API re-exported from (npl sxml).
(define-library (npl xml)
  (export xml->sxml sxml->xml sxml->string
          sxml-element? sxml-tag sxml-attrs sxml-attr
          sxml-children sxml-text sxml-find-all)
  (import (npl sxml)))
