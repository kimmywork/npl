# Serve JSON over HTTP

`(npl http)` handles HTTP/1.1 framing, and `(npl json)` maps JSON objects to association lists and arrays to vectors. Start with a loopback service so both sides can run in one program without an external endpoint.

## Make a request and decode the response

Save as `ping.scm` and run `npli ping.scm`:

```scheme
(import (scheme base) (scheme write) (npl http) (npl json))

(define server
  (http-server-start "127.0.0.1" 0
    (lambda (request)
      (make-http-response
        200
        '(("Content-Type" . "application/json"))
        (json->string (list (cons 'path (http-request-uri request))))))))

(dynamic-wind
  (lambda () #f)
  (lambda ()
    (let* ((url (string-append "http://127.0.0.1:"
                               (number->string (http-server-port server))
                               "/ping"))
           (response (parameterize ((current-http-proxy #f)) (http-get url))))
      (unless (= (http-response-status response) 200)
        (error "unexpected HTTP status" (http-response-status response)))
      (let ((body (string->json (utf8->string (http-response-body response)))))
        (display (cdr (assq 'path body)))
        (newline))))
  (lambda () (http-server-stop server)))
```

The program prints `/ping`. The handler serializes a Scheme value to JSON; the client checks the status before decoding the bytevector as UTF-8. By default JSON object keys decode to symbols; for string keys explicitly choose the corresponding `json-object-key-type` setting and use a string-key lookup.

## Move beyond loopback

- Use `string->uri` from `(npl uri)` to inspect a destination and `uri-resolve` to resolve relative links.
- Use `https://` URLs with the TLS-enabled toolchain and keep certificate verification enabled. A client may honor proxy environment settings; `current-http-proxy` set to `#f` forces a direct request, as in the example.
- For XML, `(npl sxml)` parses to SXML. For instance, `(sxml-text (car (sxml-find-all (xml->sxml "<book><title>NPL</title></book>") 'title)))` returns `"NPL"`.

## Parse a URI before using its components

A URI has separate scheme, host, port, path, query and fragment fields. Resolve links against a base before reading those fields, and use the query codec rather than splitting at every `=`.

```scheme doc-run
(import (scheme base) (scheme write) (npl uri))

(define base (string->uri "https://example.com:8443/a/b"))
(define item (uri-resolve base "../items?q=a%26b&name=NPL+Scheme"))
(write (list (uri-host item) (uri-port item) (uri-path item)))
(newline)
(write (uri-query->alist (uri-query item)))
(newline)
(display (uri->string item))
(newline)
;; ("example.com" 8443 "/items")
;; (("q" . "a&b") ("name" . "NPL Scheme"))
;; https://example.com:8443/items?q=a%26b&name=NPL+Scheme
```

Percent escapes include encoded delimiters. Parse structural separators before decoding content, and do not percent-decode an already decoded value. Generate query strings with `alist->uri-query`. An HTTP origin is not just the host: a different scheme or port changes it, including on redirects.

## Handle an HTTP request with a body

This example echoes a posted JSON value, and returns a separate status on an unsupported method or invalid JSON. It uses a direct loopback connection, and decodes the body only after checking the response status.

```scheme doc-run
(import (scheme base) (scheme write) (npl http) (npl json))

(define headers '(("Content-Type" . "application/json")))
(define (respond status value)
  (make-http-response status headers (json->string value)))
(define server
  (http-server-start "127.0.0.1" 0
    (lambda (request)
      (cond ((not (string=? (http-request-method request) "POST"))
             (respond 405 '((error . "method"))))
            (else
             (guard (e ((json-error? e) (respond 400 '((error . "json")))))
               (let ((input (string->json
                              (utf8->string (http-request-body request)))))
                 (respond 200 (list (cons 'received input))))))))))
(dynamic-wind
  (lambda () #f)
  (lambda ()
    (let ((url (string-append "http://127.0.0.1:"
                               (number->string (http-server-port server)) "/items")))
      (parameterize ((current-http-proxy #f))
        (let ((response (http-post url headers "{\"count\":2}")))
          (write (http-response-status response))
          (newline)
          (display (utf8->string (http-response-body response)))
          (newline))
        (write (http-response-status (http-get url)))
        (newline))))
  (lambda () (http-server-stop server)))
;; 200
;; {"received":{"count":2}}
;; 405
```

The library handles HTTP/1.1 framing, including Content-Length and chunked transfer, and provides case-insensitive header lookup through `http-header-ref`. A response body is bytes; check its content type, size and encoding before interpreting it in a real client. A real handler should distinguish unsupported media types from malformed documents, validate the expected data shape, and include `Allow` on a 405 response. Use [Choosing data libraries](platform-and-stdlib-extensions.md) for precise JSON numbers and pointer lookups.

### Understand proxies and redirects

For the HTTP client, `http_proxy` applies to HTTP, and `https_proxy` or `HTTPS_PROXY` applies to HTTPS. Lowercase variables take precedence; uppercase `HTTP_PROXY` is intentionally ignored. `no_proxy` or `NO_PROXY` accepts a comma-separated host/domain list, optionally with ports, or `*`. Set `current-http-proxy` to `#f` to force a direct connection, or to an HTTP proxy URL to override the environment. Proxy credentials and TLS to the proxy itself are not supported. For HTTPS the client tunnels with CONNECT and verifies the **destination** host. Proxy selection is checked on redirect hops; do not rely on credentials being forwarded across origins.

## Parse XML as elements, attributes and text

```scheme doc-run
(import (scheme base) (scheme write) (npl sxml))

(define catalog
  (xml->sxml "<catalog><book id=\"1\"><title>NPL &amp; Scheme</title></book></catalog>"))
(define book (car (sxml-find-all catalog 'book)))
(define title (car (sxml-find-all book 'title)))
(write (list (sxml-tag book) (sxml-attr book 'id) (sxml-text title)))
(newline)
(display (sxml->string '(*TOP* (message (@ (language "en")) "A & B"))))
(newline)
;; (book "1" "NPL & Scheme")
;; <message language="en">A &amp; B</message>
```

Use `sxml-find-all` when you want descendants; use `sxml-children` for immediate children and inspect which are elements. Attributes are not child elements. Build SXML values and serialize them instead of concatenating XML strings; the serializer escapes text and attributes in their proper contexts.

## Use TLS streams without implementing TLS

For HTTPS, start with `http-get` or `http-post`. For a non-HTTP TLS protocol, use `tls-connect` or wrap an existing TCP socket with `tls-wrap-client`. A TLS-enabled SDK is required; check `tls-available?` before running. To exercise a verified connection without relying on an external server, create a short-lived localhost certificate and start a local test endpoint in a scratch directory:

```sh
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 \
  -nodes -days 1 -subj '/CN=localhost' -addext 'subjectAltName=DNS:localhost' \
  -keyout local-key.pem -out local-cert.pem
openssl s_server -accept 127.0.0.1:8443 -cert local-cert.pem -key local-key.pem -www
```

In another terminal, working from the same directory, save this as `local-tls.scm`. The client trusts only the certificate you just created, while keeping hostname verification enabled. Do not install the scratch certificate in your system trust store or use the scratch key in production.

```scheme
(import (scheme base) (scheme write) (npl tls))

(unless (tls-available?) (error "install an NPL build with TLS"))
(define config (make-tls-config))
(dynamic-wind
  (lambda () #f)
  (lambda ()
    (tls-config-add-ca-file! config "local-cert.pem")
    (let ((socket (tls-connect "localhost" 8443 config)))
      (dynamic-wind
        (lambda () #f)
        (lambda ()
          (unless (tls-peer-verified? socket) (error "peer verification failed"))
          (tls-timeout-set! socket 5000)
          (tls-write-all socket "GET / HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n")
          (display (tls-read-line socket))
          (newline))
        (lambda () (tls-close socket)))))
  (lambda () (tls-config-free! config)))
```

Run `npli local-tls.scm`; the OpenSSL endpoint returns an HTTP status line beginning with `HTTP/1.0 200`. Stop the local endpoint with Ctrl-C when finished. Without the explicit configuration, the client uses system CA roots and verifies the chain and hostname. Use `tls-timeout-set!` in milliseconds for the established stream, and consult `tls-error?` and its code/message/fatality accessors when investigating a failure. For ordinary reads and writes prefer the stream helpers (`tls-read-exact`, `tls-write-all`) to implementing your own TLS buffering.

### Drive the session engine only when you own the event loop

The memory-BIO engine accepts and produces ciphertext without owning a network socket. A single owner creates a session, feeds received bytes with `tls-session-feed!`, and drives the handshake with `tls-session-handshake!`. After handshake, `tls-session-read!` and `tls-session-write!` operate on plaintext; `tls-session-drain!` emits ciphertext. With a verified client session, supply a nonempty hostname. This is a transport integration, not a replacement for the library's verification.

A useful event-loop checklist is:

1. Advance the handshake before the first wait so the client can produce its opening message. After each successful feed, advance again while progress is possible.
2. Keep any already-drained ciphertext in your own output buffer until the network accepts it. After a partial socket write, retain the suffix. Register write interest if either this buffer or `tls-session-output-pending` says there are bytes left to send.
3. On `'busy`, drain output before retrying the same plaintext; on `'want-read`, feed peer input before retrying. Respect both the pending output bytes and real network readiness even if the application has no more data to send.
4. Distinguish transport EOF from a clean TLS shutdown. Use `tls-session-close!` to drive shutdown, flush remaining ciphertext if possible, then free the session and close the transport on all terminal paths.

Server sessions need a `make-tls-server-config` with a certificate chain and matching private key; configure SNI alternatives, ALPN, the minimum version, and client authentication according to your service policy. `tls-server-config-reload!` validates a replacement for **new sessions**; existing sessions retain their snapshot and a failed reload preserves the old configuration. Use the session's negotiated ALPN and peer-verification status rather than assuming either from a configured preference. The repository's `tests/unit/tls-engine-test.scm` exercises the engine with local certificates and bounded transport exchange.
