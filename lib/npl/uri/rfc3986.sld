;; (npl uri rfc3986) — SRFI 275 URI interface (ASCII subset of IRI).
(define-library (npl uri rfc3986)
  (export string->uri
          string->non-relative-uri
          string->rfc3986-absolute-uri
          get-uri
          get-non-relative-uri
          get-rfc3986-absolute-uri
          empty-uri
          uri?
          relative-uri?
          non-relative-uri?
          rfc3986-absolute-uri?
          uri=?
          uri->string
          uri-scheme
          uri-user
          uri-host
          uri-port
          uri-authority
          uri-username+password
          uri-path
          uri-query
          uri-fragment
          update-uri-scheme
          update-uri-user
          update-uri-host
          update-uri-port
          update-uri-authority
          update-uri-path
          update-uri-query
          update-uri-fragment
          uri-path-segment-ref
          uri-path-segment-update
          char-set:uri
          char-set:uri-unreserved
          char-set:gen-delims
          char-set:sub-delims
          char-set:reserved
          char-set:scheme
          char-set:uri-userinfo
          char-set:uri-reg-name
          char-set:uri-segment
          char-set:uri-query
          char-set:uri-fragment)
  (import (scheme base)
          (scheme case-lambda)
          (npl char-set)
          (npl ascii)
          (npl uri path)
          (npl uri iri))
  (begin
    (define char-set:uri-unreserved
      (char-set-intersection char-set:iri-unreserved char-set:ascii))
    (define char-set:uri-userinfo
      (char-set-intersection char-set:iri-userinfo char-set:ascii))
    (define char-set:uri-reg-name
      (char-set-intersection char-set:iri-reg-name char-set:ascii))
    (define char-set:uri-segment
      (char-set-intersection char-set:iri-segment char-set:ascii))
    (define char-set:uri-query
      (char-set-intersection char-set:iri-query char-set:ascii))
    (define char-set:uri-fragment
      (char-set-intersection char-set:iri-fragment char-set:ascii))
    (define char-set:uri
      (char-set-intersection char-set:iri char-set:ascii))

    (define (uri? x)
      (and (iri? x) (ascii-string? (iri->string x))))

    (define (check-uri who x)
      (unless (uri? x) (error who "expected RFC 3986 URI" x))
      x)

    (define empty-uri empty-iri)

    (define (string->uri s)
      (unless (ascii-string? s)
        (error 'string->uri "URI must contain only ASCII characters" s))
      (string->iri s))

    (define (string->non-relative-uri s)
      (unless (ascii-string? s)
        (error 'string->non-relative-uri "URI must contain only ASCII characters" s))
      (string->non-relative-iri s))

    (define (string->rfc3986-absolute-uri s)
      (unless (ascii-string? s)
        (error 'string->rfc3986-absolute-uri "URI must contain only ASCII characters" s))
      (string->rfc3987-absolute-iri s))

    (define get-uri
      (case-lambda
        (() (check-uri 'get-uri (get-iri)))
        ((port) (check-uri 'get-uri (get-iri port)))))

    (define get-non-relative-uri
      (case-lambda
        (() (check-uri 'get-non-relative-uri (get-non-relative-iri)))
        ((port) (check-uri 'get-non-relative-uri (get-non-relative-iri port)))))

    (define get-rfc3986-absolute-uri
      (case-lambda
        (() (check-uri 'get-rfc3986-absolute-uri (get-rfc3987-absolute-iri)))
        ((port) (check-uri 'get-rfc3986-absolute-uri (get-rfc3987-absolute-iri port)))))

    (define (relative-uri? x) (and (uri? x) (relative-iri? x)))
    (define (non-relative-uri? x) (and (uri? x) (non-relative-iri? x)))
    (define (rfc3986-absolute-uri? x) (and (uri? x) (rfc3987-absolute-iri? x)))

    (define (uri=? a b) (iri=? (check-uri 'uri=? a) (check-uri 'uri=? b)))
    (define (uri->string u) (iri->string (check-uri 'uri->string u)))

    (define (uri-scheme u) (iri-scheme (check-uri 'uri-scheme u)))
    (define (uri-user u) (iri-user (check-uri 'uri-user u)))
    (define (uri-host u) (iri-host (check-uri 'uri-host u)))
    (define (uri-port u) (iri-port (check-uri 'uri-port u)))
    (define (uri-authority u) (iri-authority (check-uri 'uri-authority u)))
    (define (uri-username+password u) (iri-username+password (check-uri 'uri-username+password u)))
    (define (uri-path u) (iri-path (check-uri 'uri-path u)))
    (define (uri-query u) (iri-query (check-uri 'uri-query u)))
    (define (uri-fragment u) (iri-fragment (check-uri 'uri-fragment u)))

    (define (update-uri-scheme u v)
      (check-uri 'update-uri-scheme (update-iri-scheme (check-uri 'update-uri-scheme u) v)))
    (define (update-uri-user u v)
      (check-uri 'update-uri-user (update-iri-user (check-uri 'update-uri-user u) v)))
    (define (update-uri-host u v)
      (check-uri 'update-uri-host (update-iri-host (check-uri 'update-uri-host u) v)))
    (define (update-uri-port u v)
      (check-uri 'update-uri-port (update-iri-port (check-uri 'update-uri-port u) v)))
    (define (update-uri-authority u user host port)
      (check-uri 'update-uri-authority
                 (update-iri-authority (check-uri 'update-uri-authority u) user host port)))
    (define (update-uri-path u v)
      (check-uri 'update-uri-path (update-iri-path (check-uri 'update-uri-path u) v)))
    (define (update-uri-query u v)
      (check-uri 'update-uri-query (update-iri-query (check-uri 'update-uri-query u) v)))
    (define (update-uri-fragment u v)
      (check-uri 'update-uri-fragment (update-iri-fragment (check-uri 'update-uri-fragment u) v)))
    (define (uri-path-segment-ref u k)
      (iri-path-segment-ref (check-uri 'uri-path-segment-ref u) k))
    (define (uri-path-segment-update u k seg)
      (check-uri 'uri-path-segment-update
                 (iri-path-segment-update (check-uri 'uri-path-segment-update u) k seg)))))
