;; Unit tests for (npl http) — HTTP/1.1 client + virtual-thread concurrent server.
(import (scheme base)
        (only (npl test util) with-environment)
        (npl test)
        (npl http)
        (npl thread virtual))

(test-begin "npl-http")

;; 1. Record & case-insensitive header helpers
(test-equal "http-records-and-headers"
  '(#t "POST" "/x" "text/plain" "val2" #t 201 "Created" "ok")
  (let* ((req (make-http-request "POST" "/x" '(("Content-Type" . "text/plain")) "body"))
         (hdrs (http-header-set (http-request-headers req) "content-type" "val2"))
         (resp (make-http-response 201 "Created" '(("X-Test" . "1")) "ok")))
    (list (http-request? req)
          (http-request-method req)
          (http-request-uri req)
          (http-header-ref (http-request-headers req) "content-type")
          (http-header-ref hdrs "Content-Type")
          (http-response? resp)
          (http-response-status resp)
          (http-response-reason resp)
          (utf8->string (http-response-body resp)))))

;; 2. Full HTTP/1.1 client/server test: GET, POST, chunked, redirects, concurrent vthreads
(test-equal "http-server-client-concurrent"
  '(#t 200 "hello-get" 200 "echo:hello-post" 200 "chunked-ok" 200 "final-dest"
    ("0" "1" "2" "3" "4" "5"))
  (parameterize ((current-http-proxy #f))
    (let* ((handler
           (lambda (req)
             (let ((uri (http-request-uri req))
                   (method (http-request-method req)))
               (cond
                 ((string=? uri "/hello")
                  (make-http-response 200 '(("Content-Type" . "text/plain")) "hello-get"))
                 ((and (string=? method "POST") (string=? uri "/echo"))
                  (make-http-response 200 '(("Content-Type" . "text/plain"))
                                      (string-append "echo:" (utf8->string (http-request-body req)))))
                 ((string=? uri "/chunked")
                  (make-http-response 200 '(("Transfer-Encoding" . "chunked")) "chunked-ok"))
                 ((string=? uri "/redir")
                  (make-http-response 302 '(("Location" . "/dest")) ""))
                 ((string=? uri "/dest")
                  (make-http-response 200 '() "final-dest"))
                 (else
                  (make-http-response 200 '() (substring uri 1 (string-length uri))))))))
         (srv (http-server-start "127.0.0.1" 0 handler))
         (port (http-server-port srv))
         (base (string-append "http://127.0.0.1:" (number->string port))))
    (dynamic-wind
      (lambda () (values))
      (lambda ()
        (let* ((r-get (http-get (string-append base "/hello")))
               (r-post (http-post (string-append base "/echo") "hello-post"))
               (r-chunk (http-request "GET" (string-append base "/chunked")))
               (r-redir (http-get (string-append base "/redir")))
               (vts (let loop ((i 0) (acc '()))
                      (if (= i 6)
                          (reverse acc)
                          (let ((vt (make-virtual-thread
                                      (lambda ()
                                        (utf8->string
                                          (http-response-body
                                            (http-get (string-append base "/" (number->string i)))))))))
                            (virtual-thread-start! vt)
                            (loop (+ i 1) (cons vt acc))))))
               (conc (map virtual-thread-join! vts)))
          (list (http-server? srv)
                (http-response-status r-get)
                (utf8->string (http-response-body r-get))
                (http-response-status r-post)
                (utf8->string (http-response-body r-post))
                (http-response-status r-chunk)
                (utf8->string (http-response-body r-chunk))
                (http-response-status r-redir)
                (utf8->string (http-response-body r-redir))
                conc)))
      (lambda () (http-server-stop srv))))))

(let* ((proxy (http-server-start "127.0.0.1" 0
                (lambda (req)
                  (if (equal? (http-request-method req) "CONNECT")
                      (make-http-response 403 "refused")
                      (make-http-response 200 (http-request-uri req))))))
       (url (string-append "http://127.0.0.1:" (number->string (http-server-port proxy)))))
  (dynamic-wind
    (lambda () #f)
    (lambda ()
      (test-equal "forced proxy receives absolute URI without fragment"
        "http://example.invalid:8080/hello?q=yes"
        (parameterize ((current-http-proxy url))
          (utf8->string (http-response-body (http-get "http://example.invalid:8080/hello?q=yes#frag")))))
      (with-environment "http_proxy" url
        (lambda ()
          (with-environment "no_proxy" "127.0.0.1,.internal.invalid"
            (lambda ()
              (test-equal "environment proxy" "http://example.invalid/"
                (utf8->string (http-response-body (http-get "http://example.invalid"))))
              (test-equal "no_proxy bypasses proxy" "/direct"
                (utf8->string (http-response-body (http-get (string-append url "/direct")))))))))
      (test-equal "CONNECT refusal before TLS" "http: CONNECT refused"
        (parameterize ((current-http-proxy url))
          (guard (exn (else (error-object-message exn)))
            (http-get "https://example.invalid/")))))
    (lambda () (http-server-stop proxy))))

(test-end "npl-http")
(finish-tests "npl-http")
