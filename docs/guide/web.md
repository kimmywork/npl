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
