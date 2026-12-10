;; (npl http) — Pure-NPL HTTP/1.1 client and virtual-thread concurrent server.
;;
;; Built directly on (npl net), (npl uri), and (npl thread virtual):
;;   - Supports Content-Length and Transfer-Encoding: chunked framing
;;   - Supports Connection: keep-alive / close
;;   - Client: http-request, http-get, http-post (with redirect support)
;;   - Server: http-serve / http-server-start / http-server-stop (1 virtual
;;     thread per accepted connection over nonblocking sockets)
(define-library (npl http)
  (export make-http-request http-request?
          http-request-method http-request-uri
          http-request-headers http-request-body
          make-http-response http-response?
          http-response-status http-response-reason
          http-response-headers http-response-body
          http-header-ref http-header-set
          current-http-tls-config
          http-request http-get http-post
          http-server? http-server-port
          http-server-start http-server-stop http-serve)
  (import (scheme base)
          (scheme char)
          (scheme case-lambda)
          (npl atomic)
          (npl net)
          (npl tls)
          (npl uri)
          (npl thread virtual))
  (begin
    (define-record-type <http-request>
      (%make-http-request method uri headers body)
      http-request?
      (method http-request-method)
      (uri http-request-uri)
      (headers http-request-headers)
      (body http-request-body))

    (define-record-type <http-response>
      (%make-http-response status reason headers body)
      http-response?
      (status http-response-status)
      (reason http-response-reason)
      (headers http-response-headers)
      (body http-response-body))

    (define-record-type <http-server>
      (make-http-server listener port running-box accept-vt conn-box
                        worker-box)
      http-server?
      (listener server-listener)
      (port http-server-port)
      (running-box server-running-box)
      (accept-vt server-accept-vt)
      ;; Connected peers and their workers, so http-server-stop can tear both
      ;; down instead of leaving clients attached to a closed listener.
      (conn-box server-conn-box)
      (worker-box server-worker-box))

    (define make-http-request
      (case-lambda
        ((method uri) (%make-http-request method uri '() #u8()))
        ((method uri headers) (%make-http-request method uri headers #u8()))
        ((method uri headers body)
         (%make-http-request method uri headers (ensure-bv body)))))

    (define make-http-response
      (case-lambda
        ((status body)
         (%make-http-response status (default-reason status) '() (ensure-bv body)))
        ((status headers body)
         (%make-http-response status (default-reason status) headers (ensure-bv body)))
        ((status reason headers body)
         (%make-http-response status reason headers (ensure-bv body)))))

    (define (ensure-bv x)
      (cond
        ((bytevector? x) x)
        ((string? x) (string->utf8 x))
        ((not x) #u8())
        (else (error "http: expected bytevector, string, or #f for body" x))))

    (define (default-reason code)
      (case code
        ((200) "OK")
        ((201) "Created")
        ((204) "No Content")
        ((301) "Moved Permanently")
        ((302) "Found")
        ((303) "See Other")
        ((307) "Temporary Redirect")
        ((308) "Permanent Redirect")
        ((400) "Bad Request")
        ((403) "Forbidden")
        ((404) "Not Found")
        ((405) "Method Not Allowed")
        ((500) "Internal Server Error")
        (else "OK")))

    ;; ---- Header Helpers (allocation-free ASCII case-insensitive compare) ----

    (define (ci-string=? a b)
      (let ((la (string-length a)))
        (and (= la (string-length b))
             (let loop ((i 0))
               (or (= i la)
                   (and (char-ci=? (string-ref a i) (string-ref b i))
                        (loop (+ i 1))))))))

    (define (http-header-ref headers name)
      (let loop ((xs headers))
        (cond
          ((null? xs) #f)
          ((ci-string=? (caar xs) name) (cdar xs))
          (else (loop (cdr xs))))))

    (define (http-header-set headers name value)
      (let loop ((xs headers) (acc '()) (found #f))
        (cond
          ((null? xs)
           (reverse (if found acc (cons (cons name value) acc))))
          ((ci-string=? (caar xs) name)
           (loop (cdr xs) (cons (cons name value) acc) #t))
          (else
           (loop (cdr xs) (cons (car xs) acc) found)))))

    (define (string-trim s)
      (let ((len (string-length s)))
        (let ((start (let loop ((i 0))
                       (if (and (< i len)
                                (or (char=? (string-ref s i) #\space)
                                    (char=? (string-ref s i) #\tab)))
                           (loop (+ i 1))
                           i))))
          (let ((end (let loop ((i len))
                       (if (and (> i start)
                                (or (char=? (string-ref s (- i 1)) #\space)
                                    (char=? (string-ref s (- i 1)) #\tab)))
                           (loop (- i 1))
                           i))))
            (substring s start end)))))

    (define (index-of-char s ch start)
      (let ((len (string-length s)))
        (let loop ((i start))
          (cond
            ((>= i len) #f)
            ((char=? (string-ref s i) ch) i)
            (else (loop (+ i 1)))))))

    ;; Optional <tls-config> parameter for HTTPS client requests.
    ;; When #f (default), uses (default-tls-config) with system root CAs.
    (define current-http-tls-config (make-parameter #f))

    ;; ---- Transport Dispatch (TCP or TLS) ----

    (define (conn-read sock max-bytes)
      (if (tls-socket? sock)
          (tls-read sock max-bytes)
          (socket-read sock max-bytes)))

    (define (conn-read-exact sock n)
      (if (tls-socket? sock)
          (tls-read-exact sock n)
          (socket-read-exact sock n)))

    (define conn-read-line
      (case-lambda
        ((sock)
         (if (tls-socket? sock)
             (tls-read-line sock)
             (socket-read-line sock)))
        ((sock max-len)
         (if (tls-socket? sock)
             (tls-read-line sock max-len)
             (socket-read-line sock max-len)))))

    (define (conn-write-all sock data)
      (if (tls-socket? sock)
          (tls-write-all sock data)
          (socket-write-all sock data)))

    (define (conn-close sock)
      (if (tls-socket? sock)
          (tls-close sock)
          (socket-close sock)))

    ;; ---- Wire Framing (Headers, Content-Length, Chunked) ----

    (define MAX-HEADERS 128)

    (define (ascii-digits->number s radix)
      (let ((len (string-length s)))
        (and (> len 0)
             (let loop ((i 0) (acc 0))
               (if (= i len)
                   acc
                   (let* ((ch (string-ref s i))
                          (d (cond
                               ((and (char>=? ch #\0) (char<=? ch #\9))
                                (- (char->integer ch) (char->integer #\0)))
                               ((and (= radix 16) (char>=? ch #\a) (char<=? ch #\f))
                                (+ 10 (- (char->integer ch) (char->integer #\a))))
                               ((and (= radix 16) (char>=? ch #\A) (char<=? ch #\F))
                                (+ 10 (- (char->integer ch) (char->integer #\A))))
                               (else #f))))
                     (and d (< d radix)
                          (loop (+ i 1) (+ (* acc radix) d)))))))))

    (define (read-headers sock)
      (let loop ((acc '()) (count 0))
        (when (> count MAX-HEADERS)
          (error "http: too many headers" count))
        (let ((line (conn-read-line sock 16384)))
          (cond
            ((eof-object? line)
             (error "http: unexpected EOF before header terminator"))
            ((string=? line "") (reverse acc))
            (else
             (let ((colon (index-of-char line #\: 0)))
               (unless (and colon (> colon 0))
                 (error "http: malformed header line" line))
               ;; RFC 9112 §5.1 forbids whitespace between a field name and
               ;; its colon, and trimming the name is exactly what lets
               ;; `Content-Length : 5` through as `Content-Length`. Validate
               ;; the name as written and trim only the value.
               (let ((k (substring line 0 colon))
                     (v (string-trim (substring line (+ colon 1)
                                                (string-length line)))))
                 (assert-valid-header-name k "http")
                 (loop (cons (cons k v) acc) (+ count 1)))))))))

    (define MAX-BODY-BYTES (* 16 1024 1024))

    (define (read-chunked-body sock)
      (let ((out (open-output-bytevector)))
        (let loop ((total 0))
          (let ((line (conn-read-line sock)))
            (when (eof-object? line)
              (error "http: unexpected EOF in chunked body"))
            (let* ((semi (index-of-char line #\; 0))
                   (hex (string-trim (if semi (substring line 0 semi) line)))
                   (size (ascii-digits->number hex 16)))
              (unless (and size (>= size 0))
                (error "http: invalid chunk size" line))
              (when (> (+ total size) MAX-BODY-BYTES)
                (error "http: chunked body exceeds limit" MAX-BODY-BYTES))
              (if (= size 0)
                  ;; Consume the trailing CRLF and any trailers. The trailer
                  ;; section is bounded like the header section: an endless
                  ;; run of trailer lines must not hold the connection open.
                  (let drain ((trailers 0))
                    (let ((t (conn-read-line sock 16384)))
                      (when (eof-object? t)
                        (error "http: unexpected EOF in chunked trailer"))
                      (cond
                        ((string=? t "") (get-output-bytevector out))
                        ((>= trailers MAX-HEADERS)
                         (error "http: too many chunked trailers" trailers))
                        (else (drain (+ trailers 1))))))
                  (let ((chunk (conn-read-exact sock size)))
                    (when (eof-object? chunk)
                      (error "http: unexpected EOF in chunk data"))
                    (write-bytevector chunk out)
                    (let ((sep (conn-read-line sock)))
                      (unless (and (string? sep) (string=? sep ""))
                        (error "http: expected CRLF after chunk data")))
                    (loop (+ total size)))))))))

    (define (read-until-eof sock)
      (let ((out (open-output-bytevector)))
        (let loop ((total 0))
          (let ((chunk (conn-read sock 8192)))
            (if (eof-object? chunk)
                (get-output-bytevector out)
                (let ((n (bytevector-length chunk)))
                  (when (> (+ total n) MAX-BODY-BYTES)
                    (error "http: response body exceeds limit" MAX-BODY-BYTES))
                  (write-bytevector chunk out)
                  (loop (+ total n))))))))

    (define (count-header headers name)
      (let loop ((xs headers) (n 0))
        (cond
          ((null? xs) n)
          ((ci-string=? (caar xs) name) (loop (cdr xs) (+ n 1)))
          (else (loop (cdr xs) n)))))

    (define (read-body sock headers read-to-eof?)
      (let ((te-count (count-header headers "transfer-encoding"))
            (cl-count (count-header headers "content-length"))
            (te (http-header-ref headers "transfer-encoding"))
            (cl (http-header-ref headers "content-length")))
        (when (and (> te-count 0) (> cl-count 0))
          (error "http: both Transfer-Encoding and Content-Length present"))
        (when (> cl-count 1)
          (error "http: duplicate Content-Length headers not allowed"))
        (when (> te-count 1)
          (error "http: duplicate Transfer-Encoding headers not allowed"))
        (cond
          (te
           (unless (ci-string=? (string-trim te) "chunked")
             (error "http: unsupported Transfer-Encoding" te))
           (read-chunked-body sock))
          (cl
           (let ((n (ascii-digits->number (string-trim cl) 10)))
             (unless (and n (>= n 0) (<= n MAX-BODY-BYTES))
               (error "http: invalid or oversized Content-Length" cl))
             (if (= n 0)
                 #u8()
                 (let ((body (conn-read-exact sock n)))
                   (when (eof-object? body)
                     (error "http: unexpected EOF reading Content-Length body" n))
                   body))))
          (read-to-eof? (read-until-eof sock))
          (else #u8()))))

    (define (assert-no-crlf s who)
      (let ((len (string-length s)))
        (let loop ((i 0))
          (when (< i len)
            (let ((cp (char->integer (string-ref s i))))
              (when (or (= cp 0) (= cp 10) (= cp 13))
                (error who "NUL/CR/LF not allowed in HTTP header" s)))
            (loop (+ i 1))))))

    ;; RFC 9110 token characters: printable ASCII minus the separators.
    ;; A space in a method or request target splits the request line
    ;; differently for a proxy and for the origin server -- a smuggling
    ;; primitive -- so neither may contain one.
    (define (http-token-char? ch)
      (let ((cp (char->integer ch)))
        (and (> cp 32) (< cp 127)
             (not (memv ch (list #\( #\) #\< #\> #\@ #\, #\; #\:
                                 #\\ #\" #\/ #\[ #\] #\? #\= #\{
                                 #\}))))))

    (define (assert-http-token s who)
      (when (= (string-length s) 0)
        (error who "empty HTTP token"))
      (let loop ((i 0))
        (when (< i (string-length s))
          (unless (http-token-char? (string-ref s i))
            (error who "invalid character in HTTP token" s))
          (loop (+ i 1)))))

    (define (assert-request-target s who)
      (when (= (string-length s) 0)
        (error who "empty request target" s))
      (let loop ((i 0))
        (when (< i (string-length s))
          (let ((cp (char->integer (string-ref s i))))
            (when (or (<= cp 32) (= cp 127))
              (error who "space or control character in request target" s)))
          (loop (+ i 1)))))

    (define (assert-valid-header-name s who)
      (let ((len (string-length s)))
        (when (= len 0)
          (error who "empty HTTP header name"))
        (let loop ((i 0))
          (when (< i len)
            (let* ((ch (string-ref s i))
                   (cp (char->integer ch)))
              (when (or (<= cp 32) (>= cp 127) (char=? ch #\:))
                (error who "invalid character in HTTP header name" s)))
            (loop (+ i 1))))))

    (define (http-header-remove headers name)
      (let loop ((xs headers) (acc '()))
        (cond
          ((null? xs) (reverse acc))
          ((ci-string=? (caar xs) name) (loop (cdr xs) acc))
          (else (loop (cdr xs) (cons (car xs) acc))))))

    ;; The status code in the response line this writer was handed, or #f.
    ;; 1xx, 204 and 304 carry no body at all, and RFC 9110 §8.6 forbids a
    ;; Content-Length on them: `0` describes a body that cannot exist, and a
    ;; HEAD-then-GET client can be desynchronized by it.
    (define (start-line-status start-line)
      ;; The same writer sends requests and responses. A request line like
      ;; `POST /ab/204 HTTP/1.1` also has three digits at 9..11, so the
      ;; prefix must be checked before reading a status out of it: otherwise
      ;; such a request is treated as "no body" and loses its Content-Length.
      (and (>= (string-length start-line) 12)
           (or (string=? (substring start-line 0 9) "HTTP/1.0 ")
               (string=? (substring start-line 0 9) "HTTP/1.1 "))
           (let ((code (string->number (substring start-line 9 12))))
             (and (exact-integer? code) code))))

    (define (status-forbids-body? code)
      (and code (or (and (>= code 100) (< code 200)) (= code 204)
                    (= code 304))))

    (define (write-headers-and-body sock start-line headers body suppress-body?)
      (assert-no-crlf start-line "http")
      (let* ((body-bv (ensure-bv body))
             (blen (bytevector-length body-bv))
             (te (http-header-ref headers "transfer-encoding"))
             (chunked? (and te (ci-string=? (string-trim te) "chunked")))
             (no-body? (status-forbids-body? (start-line-status start-line)))
             (hdrs (if (or no-body?
                           chunked?
                           (http-header-ref headers "content-length"))
                       headers
                       (http-header-set headers "Content-Length"
                                        (number->string blen))))
             (out (open-output-string)))
        (write-string start-line out)
        (write-string "\r\n" out)
        (for-each
          (lambda (h)
            (assert-valid-header-name (car h) "http")
            (assert-no-crlf (cdr h) "http")
            (write-string (car h) out)
            (write-string ": " out)
            (write-string (cdr h) out)
            (write-string "\r\n" out))
          hdrs)
        (write-string "\r\n" out)
        (let ((hdr-bv (string->utf8 (get-output-string out))))
          (cond
            (suppress-body?
             (conn-write-all sock hdr-bv))
            (chunked?
             (conn-write-all sock hdr-bv)
             (when (> blen 0)
               (conn-write-all
                 sock
                 (string-append (number->string blen 16) "\r\n"))
               (conn-write-all sock body-bv)
               (conn-write-all sock "\r\n"))
             (conn-write-all sock "0\r\n\r\n"))
            ((= blen 0)
             (conn-write-all sock hdr-bv))
            ((<= blen 65536)
             ;; Coalesce headers + body into one send() syscall
             (let* ((hlen (bytevector-length hdr-bv))
                    (pkt (make-bytevector (+ hlen blen))))
               (bytevector-copy! pkt 0 hdr-bv 0 hlen)
               (bytevector-copy! pkt hlen body-bv 0 blen)
               (conn-write-all sock pkt)))
            (else
             (conn-write-all sock hdr-bv)
             (conn-write-all sock body-bv))))))

    ;; ---- HTTP/1.1 Client ----

    ;; RFC 9112 §4: `HTTP-version SP status-code SP [reason-phrase]`, the code
    ;; being exactly three ASCII digits in 100..599. string->number also
    ;; accepted `+200`, `2e2` and `620`, which a lenient client then acts on.
    (define (parse-status-line line)
      (let ((len (string-length line)))
        (unless (and (>= len 12)
                     (or (string=? (substring line 0 9) "HTTP/1.0 ")
                         (string=? (substring line 0 9) "HTTP/1.1 "))
                     (or (= len 12) (char=? (string-ref line 12) #\space)))
          (error "http: malformed status line" line))
        (let ((code-str (substring line 9 12)))
          (let loop ((i 0))
            (when (< i 3)
              (let ((ch (string-ref code-str i)))
                (unless (and (char>=? ch #\0) (char<=? ch #\9))
                  (error "http: invalid status code" line))
                (loop (+ i 1)))))
          (let ((code (string->number code-str)))
            (unless (and (exact-integer? code) (>= code 100) (<= code 599))
              (error "http: status code out of range" line))
            (values code (if (= len 12) "" (substring line 13 len)))))))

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
               (target (uri-request-target u))
               (host-fmt (if (index-of-char host #\: 0)
                             (string-append "[" host "]")
                             host))
               (host-hdr (if (uri-port u)
                             (string-append host-fmt ":" (number->string port))
                             host-fmt))
               (hdrs0 (if (http-header-ref headers "host")
                          headers
                          (http-header-set headers "Host" host-hdr)))
               (hdrs1 (if (http-header-ref hdrs0 "connection")
                          hdrs0
                          (http-header-set hdrs0 "Connection" "close")))
               (sock (if https?
                         (tls-connect host port
                                      (or (current-http-tls-config)
                                          (default-tls-config)))
                         (tcp-connect host port))))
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
                             (%make-http-response status reason resp-hdrs resp-body))))))))))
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

    ;; ---- HTTP/1.1 Virtual-Thread Concurrent Server ----

    (define (parse-request-line line)
      (let* ((sp1 (index-of-char line #\space 0))
             (sp2 (and sp1 (index-of-char line #\space (+ sp1 1)))))
        (unless (and sp1 sp2 (> sp1 0) (> sp2 (+ sp1 1)))
          (error "http: malformed request line" line))
        (let ((method (substring line 0 sp1))
              (target (substring line (+ sp1 1) sp2))
              (version (substring line (+ sp2 1) (string-length line))))
          ;; A second space would end `target` early and leave the rest
          ;; looking like a version, so reject any further space.
          (when (index-of-char version #\space 0)
            (error "http: malformed request line" line))
          (unless (or (string=? version "HTTP/1.1") (string=? version "HTTP/1.0"))
            (error "http: unsupported HTTP version" version))
          (assert-http-token method "http")
          (assert-request-target target "http")
          (values method target version))))

    (define MAX-KEEPALIVE-REQUESTS 1000)
    (define MAX-LEADING-BLANK-LINES 1)

    ;; RFC 9110 §5.6.1: a comma-separated list of tokens. Comparing the whole
    ;; header against "keep-alive" missed `Connection: keep-alive, Upgrade`
    ;; and read it as a plain HTTP/1.1 request -- the opposite of the ask.
    (define (header-token-list value)
      (let ((len (string-length value)))
        (let loop ((start 0) (i 0) (acc '()))
          (cond
            ((= i len)
             (let ((piece (string-trim (substring value start i))))
               (reverse (if (string=? piece "") acc (cons piece acc)))))
            ((char=? (string-ref value i) #\,)
             (let ((piece (string-trim (substring value start i))))
               (loop (+ i 1) (+ i 1)
                     (if (string=? piece "") acc (cons piece acc)))))
            (else (loop start (+ i 1) acc))))))

    (define (token-list-member? tokens token)
      (let loop ((ts tokens))
        (cond
          ((null? ts) #f)
          ((ci-string=? (car ts) token) #t)
          (else (loop (cdr ts))))))

    (define (connection-tokens headers)
      (let ((v (http-header-ref headers "connection")))
        (if v (header-token-list v) '())))

    ;; RFC 9112 §2.2: one empty line before the request-line must be ignored,
    ;; not treated as the end of the connection.
    (define (read-request-line conn)
      (let loop ((skipped 0))
        (let ((line (socket-read-line conn 8192)))
          (cond
            ((eof-object? line) line)
            ((string=? line "")
             (if (< skipped MAX-LEADING-BLANK-LINES)
                 (loop (+ skipped 1))
                 line))
            (else line)))))

    ;; RFC 9112 §3.2: an HTTP/1.1 request carries exactly one non-empty Host,
    ;; or it was routed by something other than an origin server.
    (define (host-header-valid? version hdrs)
      (if (string=? version "HTTP/1.1")
          (and (= (count-header hdrs "host") 1)
               (let ((h (http-header-ref hdrs "host")))
                 (and (string? h) (> (string-length (string-trim h)) 0))))
          #t))

    (define (request-keep-alive? version hdrs)
      (let ((tokens (connection-tokens hdrs)))
        (cond
          ((token-list-member? tokens "close") #f)
          ((token-list-member? tokens "keep-alive") #t)
          (else (string=? version "HTTP/1.1")))))

    (define (handle-connection conn handler)
      (dynamic-wind
        (lambda () (values))
        (lambda ()
          (let loop ((req-count 0))
            (when (< req-count MAX-KEEPALIVE-REQUESTS)
              (let ((req-line (guard (exn (else (eof-object)))
                                (read-request-line conn))))
                (unless (or (eof-object? req-line) (string=? req-line ""))
                  (let ((parsed
                          (guard (exn (else #f))
                            (call-with-values
                              (lambda () (parse-request-line req-line))
                              (lambda (method target version)
                                (let* ((hdrs (read-headers conn))
                                       (body (read-body conn hdrs #f)))
                                  (vector method target version hdrs body)))))))
                    (if (or (not parsed)
                            (not (host-header-valid?
                                   (vector-ref parsed 2) (vector-ref parsed 3))))
                        (guard (exn (else #f))
                          (write-headers-and-body
                            conn "HTTP/1.1 400 Bad Request"
                            '(("Content-Type" . "text/plain")
                              ("Connection" . "close"))
                            "Bad Request" #f))
                        (let* ((method (vector-ref parsed 0))
                               (target (vector-ref parsed 1))
                               (version (vector-ref parsed 2))
                               (hdrs (vector-ref parsed 3))
                               (body (vector-ref parsed 4))
                               (req (%make-http-request method target hdrs body))
                               (keep-alive? (request-keep-alive? version hdrs))
                               (resp (guard (exn (else
                                                  (make-http-response
                                                    500 "Internal Server Error"
                                                    '(("Content-Type" . "text/plain"))
                                                    "Internal Server Error")))
                                       (handler req)))
                               (rhdrs0 (http-response-headers resp))
                               (resp-conn (http-header-ref rhdrs0 "connection"))
                               (final-keep-alive?
                                 (and keep-alive?
                                      (< (+ req-count 1) MAX-KEEPALIVE-REQUESTS)
                                      (not (and resp-conn
                                                (token-list-member?
                                                  (header-token-list resp-conn)
                                                  "close")))))
                               (rhdrs (if resp-conn
                                          rhdrs0
                                          (http-header-set
                                            rhdrs0 "Connection"
                                            (if final-keep-alive? "keep-alive" "close"))))
                               (status (http-response-status resp))
                               (suppress-body? (or (string=? method "HEAD")
                                                   (= status 204) (= status 304))))
                          (write-headers-and-body
                            conn
                            (string-append "HTTP/1.1 "
                                           (number->string status)
                                           " "
                                           (http-response-reason resp))
                            rhdrs
                            (http-response-body resp)
                            suppress-body?)
                          (when final-keep-alive? (loop (+ req-count 1)))))))))))
        (lambda () (socket-close conn))))

    ;; A connection registry that two workers can update at once: each
    ;; retries its filter-and-swap until the removal lands.
    (define (registry-push! box item)
      (let loop ()
        (let* ((old (atomic-box-ref box (memory-order acquire)))
               (cur (atomic-box-compare-and-swap!
                      box old (cons item old) (memory-order acquire-release))))
          (unless (eq? cur old) (loop)))))

    ;; `filter` is SRFI 1, not (scheme base), and the compiler-only path
    ;; does not have it.
    (define (list-remove xs item)
      (let loop ((rest xs) (acc '()))
        (cond
          ((null? rest) (reverse acc))
          ((eq? (car rest) item) (loop (cdr rest) acc))
          (else (loop (cdr rest) (cons (car rest) acc))))))

    (define (registry-remove! box item)
      (let loop ()
        (let* ((old (atomic-box-ref box (memory-order acquire)))
               (new (list-remove old item))
               (cur (atomic-box-compare-and-swap!
                      box old new (memory-order acquire-release))))
          (unless (eq? cur old) (loop)))))

    (define (registry-count box)
      (length (atomic-box-ref box (memory-order acquire))))

    (define DEFAULT-HTTP-MAX-CONNECTIONS 256)
    ;; Seconds an idle connection may stay open: this is what bounds a
    ;; slowloris client that sends one header byte per minute.
    (define DEFAULT-HTTP-IDLE-TIMEOUT 30)

    (define http-server-start
      (case-lambda
        ((port handler) (http-server-start "127.0.0.1" port handler))
        ((host port handler)
         (http-server-start host port handler DEFAULT-HTTP-MAX-CONNECTIONS
                            DEFAULT-HTTP-IDLE-TIMEOUT))
        ((host port handler max-connections)
         (http-server-start host port handler max-connections
                            DEFAULT-HTTP-IDLE-TIMEOUT))
        ((host port handler max-connections idle-timeout)
         (unless (and (exact-integer? max-connections) (> max-connections 0))
           (error "http-server-start: max-connections must be positive"
                  max-connections))
         (unless (or (eq? idle-timeout #f)
                     (and (real? idle-timeout) (> idle-timeout 0)))
           (error "http-server-start: idle-timeout must be positive or #f"
                  idle-timeout))
         (let* ((listener (tcp-listen host port))
                (actual-port (tcp-local-port listener))
                (running (vector #t))
                (conn-box (make-atomic-box '()))
                (worker-box (make-atomic-box '()))
                (idle-ms (and idle-timeout
                              (max 1 (exact (round (* idle-timeout 1000))))))
                (accept-vt
                  (make-virtual-thread
                    (lambda ()
                      (let loop ()
                        (when (vector-ref running 0)
                          (let ((conn (guard (exn (else #f))
                                        (tcp-accept listener))))
                            (when conn
                              (if (>= (registry-count conn-box)
                                      max-connections)
                                  ;; Refuse without starting a worker: the
                                  ;; limit has to hold even while workers are
                                  ;; slow.
                                  (begin
                                    (guard (exn (else #f))
                                      (write-headers-and-body
                                        conn
                                        "HTTP/1.1 503 Service Unavailable"
                                        '(("Content-Type" . "text/plain")
                                          ("Connection" . "close"))
                                        "Service Unavailable" #f))
                                    (guard (exn (else #f))
                                      (socket-close conn)))
                                  (begin
                                    (when idle-ms
                                      (socket-timeout-set! conn idle-ms))
                                    (registry-push! conn-box conn)
                                    (let ((worker
                                            (make-virtual-thread
                                              (lambda ()
                                                (dynamic-wind
                                                  (lambda () (values))
                                                  (lambda ()
                                                    (handle-connection
                                                      conn handler))
                                                  (lambda ()
                                                    (registry-remove!
                                                      conn-box conn)
                                                    (registry-remove!
                                                      worker-box
                                                      (current-virtual-thread))
                                                    (guard (exn (else #f))
                                                      (socket-close conn))))))))
                                      (registry-push! worker-box worker)
                                      (virtual-thread-start! worker)))))
                            (when (vector-ref running 0)
                              (loop)))))))))
           (virtual-thread-start! accept-vt)
           (make-http-server listener actual-port running accept-vt
                             conn-box worker-box)))))

    (define (http-server-stop srv)
      (unless (http-server? srv)
        (error "http-server-stop: expected an http-server" srv))
      (vector-set! (server-running-box srv) 0 #f)
      (tcp-close (server-listener srv))
      (guard (exn (else #f))
        (virtual-thread-join! (server-accept-vt srv)))
      ;; The listener is closed and the acceptor is gone, so nothing new can
      ;; arrive. Close what is still connected -- a keep-alive peer or a slow
      ;; request would otherwise hold its worker forever -- then wait for the
      ;; workers whose reads that unblocks.
      (for-each (lambda (conn)
                  (guard (exn (else #f)) (socket-close conn)))
                (atomic-box-ref (server-conn-box srv) (memory-order acquire)))
      (for-each (lambda (worker)
                  (guard (exn (else #f)) (virtual-thread-join! worker)))
                (atomic-box-ref (server-worker-box srv)
                                (memory-order acquire))))

    (define http-serve
      (case-lambda
        ((port handler) (http-serve "127.0.0.1" port handler))
        ((host port handler)
         (let ((srv (http-server-start host port handler)))
           (virtual-thread-join! (server-accept-vt srv))))))))
