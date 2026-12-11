(define (uri-request-target u)
  (let ((p (uri-path u))
        (q (uri-query u)))
    (let ((base (if (or (not p) (string=? p "")) "/" p)))
      (if q (string-append base "?" q) base))))

(define (send-once method url-str headers body)
  (let* ((u (if (uri? url-str) url-str (string->uri url-str)))
         (scheme (uri-scheme u)))
    (unless (or (not scheme)
                (ci-string=? scheme "http")
                (ci-string=? scheme "https"))
      (error "http: unsupported URI scheme" scheme))
    (unless (and (string? (uri-host u))
                 (> (string-length (uri-host u)) 0))
      (error "http: URI has no host" url-str))
    (assert-http-token method "http")
    (assert-request-target (uri-request-target u) "http")
    (let* ((https? (and scheme (ci-string=? scheme "https")))
           (host (uri-host u))
           (port (or (uri-port u) (if https? 443 80)))
           (proxy (http-proxy-for host port https?))
           (host-fmt (if (index-of-char host #\: 0)
                         (string-append "[" host "]")
                         host))
           (host-hdr (if (uri-port u)
                         (string-append host-fmt ":" (number->string port))
                         host-fmt))
           (target (if (and proxy (not https?))
                       (string-append "http://" host-hdr (uri-request-target u))
                       (uri-request-target u)))
           (origin-headers (if (and proxy (not https?)) headers
                               (http-header-remove headers "proxy-authorization")))
           (hdrs0 (if (http-header-ref origin-headers "host")
                      origin-headers
                      (http-header-set origin-headers "Host" host-hdr)))
           (hdrs1 (if (http-header-ref hdrs0 "connection")
                      hdrs0
                      (http-header-set hdrs0 "Connection" "close")))
           (sock (begin
                   (assert-request-target host-hdr "http")
                   (open-http-connection host host-fmt port https? proxy))))
      (dynamic-wind
        (lambda () (values))
        (lambda ()
          (write-headers-and-body
            sock
            (string-append method " " target " HTTP/1.1")
            hdrs1
            body
            #f)
          ;; Skip 1xx informational responses (except 101 which is unsupported)
          (let read-resp ()
            (let ((status-line (conn-read-line sock)))
              (when (eof-object? status-line)
                (error "http: server closed connection without response"))
              (call-with-values
                (lambda () (parse-status-line status-line))
                (lambda (status reason)
                  (let ((resp-hdrs (read-headers sock)))
                    (cond
                      ((= status 101)
                       (error "http: 101 Switching Protocols not supported"))
                      ((and (>= status 100) (< status 200))
                       (read-resp))
                      (else
                       (let* ((no-body? (or (string=? method "HEAD")
                                            (= status 204) (= status 304)))
                              (resp-body (if no-body?
                                             #u8()
                                             (read-body sock resp-hdrs #t))))
                         (make-http-response status reason resp-hdrs resp-body))))))))))
        (lambda () (conn-close sock))))))

(define (redirect-status? code)
  (or (= code 301) (= code 302) (= code 303) (= code 307) (= code 308)))

;; Host and scheme are case-insensitive (RFC 3986 §3.1, §3.2.2), so
;; `http://Example.COM` and `http://example.com` are one origin; treating
;; them as different stripped credentials from a request that stayed put.
(define (scheme-default-port scheme)
  (if (and scheme (ci-string=? scheme "https")) 443 80))

(define (same-origin? u1 u2)
  (let ((s1 (uri-scheme u1)) (s2 (uri-scheme u2))
        (h1 (uri-host u1)) (h2 (uri-host u2)))
    (and (or (and (not s1) (not s2)) (and s1 s2 (ci-string=? s1 s2)))
         (or (and (not h1) (not h2)) (and h1 h2 (ci-string=? h1 h2)))
         (equal? (or (uri-port u1) (scheme-default-port s1))
                 (or (uri-port u2) (scheme-default-port s2))))))

(define http-request
  (case-lambda
    ((method url) (http-request method url '() #u8() 5))
    ((method url headers) (http-request method url headers #u8() 5))
    ((method url headers body) (http-request method url headers body 5))
    ((method url headers body max-redirects)
     (let loop ((m method) (u url) (hdrs headers) (b body) (rem max-redirects))
       (let* ((resp (send-once m u hdrs b))
              (code (http-response-status resp))
              (loc (http-header-ref (http-response-headers resp) "location")))
         (if (and (> rem 0) (redirect-status? code) loc)
             (let* ((prev-u (if (uri? u) u (string->uri u)))
                    (next-u (uri-resolve prev-u loc))
                    (next-url (uri->string next-u))
                    ;; 303 always becomes GET. 301 and 302 were defined
                    ;; for HTTP/1.0 clients that turned a POST into a GET,
                    ;; and resending the body -- possibly to another
                    ;; origin -- is what the server never agreed to.
                    ;; 307 and 308 preserve method and body.
                    (drop-body? (and (or (= code 301) (= code 302)
                                         (= code 303))
                                     (ci-string=? m "POST")))
                    (next-m (if (or (= code 303) drop-body?) "GET" m))
                    (next-b (if (or (= code 303) drop-body?) #u8() b))
                    (hdrs1 (if (or (= code 303) drop-body?)
                               (http-header-remove
                                 (http-header-remove hdrs "content-length")
                                 "content-type")
                               hdrs))
                    (hdrs2 (if (same-origin? prev-u next-u)
                               hdrs1
                               (http-header-remove
                                 (http-header-remove
                                   (http-header-remove
                                     (http-header-remove hdrs1
                                                         "authorization")
                                     "cookie")
                                   "host")
                                 "proxy-authorization"))))
               (loop next-m next-url hdrs2 next-b (- rem 1)))
             resp))))))

(define http-get
  (case-lambda
    ((url) (http-request "GET" url '() #u8()))
    ((url headers) (http-request "GET" url headers #u8()))))

(define http-post
  (case-lambda
    ((url body) (http-request "POST" url '() body))
    ((url headers body) (http-request "POST" url headers body))))
