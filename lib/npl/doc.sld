;;> Generate a static API reference from NPL library source without loading
;;> the libraries or running their macros, initializers, or examples.
(define-library (npl doc)
  (export generate-api-docs)
  (import (scheme base) (scheme char) (scheme cxr) (scheme file) (scheme time) (scheme write)
          (npl fs) (npl hashtable)
          (only (npl sxml) sxml->xml)
          (only (npl internal primitive) npl_hash_table_ref)
          (only (npl list) append-map every filter filter-map find)
          (only (npl sort) list-sort)
          (only (npl string) string-contains string-join string-prefix?
                             string-trim-both)
          (only (scheme internal frontend)
                LEX-SOURCE-SPANS cell-get cell-set! new-mark-table
                PROFILE-READING PROFILE-LOCATIONS
                datum-symbol? datum-symbol-name datum-string? datum-string-text
                parse-source-text-with-fold frontend-datum->runtime
                with-frontend-errors frontend-error? frontend-error-message
                PRIMITIVE-MACRO-SOURCE library-primitive-names
                library-primitive-value-names primitive-row primitive-row-required
                primitive-row-optional))
  (include "doc/source.scm" "doc/model.scm" "doc/navigation.scm" "doc/html.scm"))
