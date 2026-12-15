;; (srfi 275 iri) — IRIs, re-exported from (npl uri iri).
(define-library (srfi 275 iri)
  (export string->iri string->non-relative-iri string->rfc3987-absolute-iri
          get-iri get-non-relative-iri get-rfc3987-absolute-iri
          empty-iri iri? relative-iri? non-relative-iri? rfc3987-absolute-iri?
          iri=? iri->string
          iri-scheme iri-user iri-host iri-port iri-authority iri-username+password
          iri-path iri-query iri-fragment
          update-iri-scheme update-iri-user update-iri-host update-iri-port
          update-iri-authority update-iri-path update-iri-query update-iri-fragment
          iri-path-segment-ref iri-path-segment-update
          char-set:iri char-set:iri-unreserved char-set:ucschar char-set:iri-private
          char-set:gen-delims char-set:sub-delims char-set:reserved char-set:scheme
          char-set:iri-userinfo char-set:iri-reg-name char-set:iri-segment
          char-set:iri-query char-set:iri-fragment)
  (import (npl uri iri)))
