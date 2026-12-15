;; (srfi 275 normalize) — Normalization & resolution, re-exported from (npl uri normalize).
(define-library (srfi 275 normalize)
  (export iri->uri uri->iri
          resolve-iri relativize-iri resolve-uri relativize-uri
          normalize-iri-case normalize-iri-escape normalize-iri-path
          normalize-uri-case normalize-uri-escape normalize-uri-path)
  (import (npl uri normalize)))
