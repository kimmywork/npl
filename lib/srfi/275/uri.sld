;; (srfi 275 uri) — URIs, re-exported from (npl uri rfc3986).
(define-library (srfi 275 uri)
  (export string->uri string->non-relative-uri string->rfc3986-absolute-uri
          get-uri get-non-relative-uri get-rfc3986-absolute-uri
          empty-uri uri? relative-uri? non-relative-uri? rfc3986-absolute-uri?
          uri=? uri->string
          uri-scheme uri-user uri-host uri-port uri-authority uri-username+password
          uri-path uri-query uri-fragment
          update-uri-scheme update-uri-user update-uri-host update-uri-port
          update-uri-authority update-uri-path update-uri-query update-uri-fragment
          uri-path-segment-ref uri-path-segment-update
          char-set:uri char-set:uri-unreserved
          char-set:gen-delims char-set:sub-delims char-set:reserved char-set:scheme
          char-set:uri-userinfo char-set:uri-reg-name char-set:uri-segment
          char-set:uri-query char-set:uri-fragment)
  (import (npl uri rfc3986)))
