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
          http-request http-get http-post
          http-server? http-server-port
          http-server-start http-server-stop http-serve)
  (import (scheme base)
          (scheme char)
          (scheme case-lambda)
          (npl net)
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
      (make-http-server listener port running-box accept-vt)
      http-server?
      (listener server-listener)
      (port http-server-port)
      (running-box server-running-box)
      (accept-vt server-accept-vt))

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
        (let ((line (socket-read-line sock 16384)))
          (cond
            ((eof-object? line)
             (error "http: unexpected EOF before header terminator"))
            ((string=? line "") (reverse acc))
            (else
             (let ((colon (index-of-char line #\: 0)))
               (unless (and colon (> colon 0))
                 (error "http: malformed header line" line))
               (let ((k (string-trim (substring line 0 colon)))
                     (v (string-trim (substring line (+ colon 1) (string-length line)))))
                 (loop (cons (cons k v) acc) (+ count 1)))))))))

    (define MAX-BODY-BYTES (* 16 1024 1024))

    (define (read-chunked-body sock)
      (let ((out (open-output-bytevector)))
        (let loop ((total 0))
          (let ((line (socket-read-line sock)))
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
                  ;; Consume trailing CRLF (and any trailers)
                  (let drain ()
                    (let ((t (socket-read-line sock)))
                      (when (eof-object? t)
                        (error "http: unexpected EOF in chunked trailer"))
                      (unless (string=? t "")
                        (drain)))
                    (get-output-bytevector out))
                  (let ((chunk (socket-read-exact sock size)))
                    (when (eof-object? chunk)
                      (error "http: unexpected EOF in chunk data"))
                    (write-bytevector chunk out)
                    (let ((sep (socket-read-line sock)))
                      (unless (and (string? sep) (string=? sep ""))
                        (error "http: expected CRLF after chunk data")))
                    (loop (+ total size)))))))))

    (define (read-until-eof sock)
      (let ((out (open-output-bytevector)))
        (let loop ((total 0))
          (let ((chunk (socket-read sock 8192)))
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
                 (let ((body (socket-read-exact sock n)))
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

    (define (write-headers-and-body sock start-line headers body suppress-body?)
      (assert-no-crlf start-line "http")
      (let* ((body-bv (ensure-bv body))
             (blen (bytevector-length body-bv))
             (te (http-header-ref headers "transfer-encoding"))
             (chunked? (and te (ci-string=? (string-trim te) "chunked")))
             (hdrs (if (or chunked? (http-header-ref headers "content-length"))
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
             (socket-write-all sock hdr-bv))
            (chunked?
             (socket-write-all sock hdr-bv)
             (when (> blen 0)
               (socket-write-all
                 sock
                 (string-append (number->string blen 16) "\r\n"))
               (socket-write-all sock body-bv)
               (socket-write-all sock "\r\n"))
             (socket-write-all sock "0\r\n\r\n"))
            ((= blen 0)
             (socket-write-all sock hdr-bv))
            ((<= blen 65536)
             ;; Coalesce headers + body into one send() syscall
             (let* ((hlen (bytevector-length hdr-bv))
                    (pkt (make-bytevector (+ hlen blen))))
               (bytevector-copy! pkt 0 hdr-bv 0 hlen)
               (bytevector-copy! pkt hlen body-bv 0 blen)
               (socket-write-all sock pkt)))
            (else
             (socket-write-all sock hdr-bv)
             (socket-write-all sock body-bv))))))

    ;; ---- HTTP/1.1 Client ----

    (define (parse-status-line line)
      (let* ((sp1 (index-of-char line #\space 0))
             (sp2 (and sp1 (index-of-char line #\space (+ sp1 1)))))
        (unless sp1 (error "http: malformed status line" line))
        (let* ((code-str (if sp2
                             (substring line (+ sp1 1) sp2)
                             (substring line (+ sp1 1) (string-length line))))
               (code (string->number code-str))
               (reason (if sp2
                           (substring line (+ sp2 1) (string-length line))
                           "")))
          (unless (exact-integer? code)
            (error "http: invalid status code" line))
          (values code reason))))

    (define (uri-request-target u)
      (let ((p (uri-path u))
            (q (uri-query u)))
        (let ((base (if (or (not p) (string=? p "")) "/" p)))
          (if q (string-append base "?" q) base))))

    (define (send-once method url-str headers body)
      (let* ((u (if (uri? url-str) url-str (string->uri url-str)))
             (scheme (uri-scheme u)))
        (unless (or (not scheme) (ci-string=? scheme "http"))
          (error "http: unsupported URI scheme (TLS/https not yet supported)" scheme))
        (let* ((host (uri-host u))
               (port (or (uri-port u) 80))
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
               (sock (tcp-connect host port)))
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
                (let ((status-line (socket-read-line sock)))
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
            (lambda () (socket-close sock))))))

    (define (redirect-status? code)
      (or (= code 301) (= code 302) (= code 303) (= code 307) (= code 308)))

    (define (same-origin? u1 u2)
      (and (equal? (uri-scheme u1) (uri-scheme u2))
           (equal? (uri-host u1) (uri-host u2))
           (equal? (or (uri-port u1) 80) (or (uri-port u2) 80))))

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
                        (next-m (if (= code 303) "GET" m))
                        (next-b (if (= code 303) #u8() b))
                        (hdrs1 (if (= code 303)
                                   (http-header-remove
                                     (http-header-remove hdrs "content-length")
                                     "content-type")
                                   hdrs))
                        (hdrs2 (if (same-origin? prev-u next-u)
                                   hdrs1
                                   (http-header-remove
                                     (http-header-remove
                                       (http-header-remove hdrs1 "authorization")
                                       "cookie")
                                     "host"))))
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
          (unless (or (string=? version "HTTP/1.1") (string=? version "HTTP/1.0"))
            (error "http: unsupported HTTP version" version))
          (values method target version))))

    (define MAX-KEEPALIVE-REQUESTS 1000)

    (define (handle-connection conn handler)
      (dynamic-wind
        (lambda () (values))
        (lambda ()
          (let loop ((req-count 0))
            (when (< req-count MAX-KEEPALIVE-REQUESTS)
              (let ((req-line (guard (exn (else (eof-object)))
                                (socket-read-line conn 8192))))
                (unless (or (eof-object? req-line) (string=? req-line ""))
                  (let ((parsed
                          (guard (exn (else #f))
                            (call-with-values
                              (lambda () (parse-request-line req-line))
                              (lambda (method target version)
                                (let* ((hdrs (read-headers conn))
                                       (body (read-body conn hdrs #f)))
                                  (vector method target version hdrs body)))))))
                    (if (not parsed)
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
                               (conn-hdr (http-header-ref hdrs "connection"))
                               (keep-alive?
                                 (if conn-hdr
                                     (ci-string=? (string-trim conn-hdr) "keep-alive")
                                     (string=? version "HTTP/1.1")))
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
                                                (ci-string=? (string-trim resp-conn) "close")))))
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

    (define http-server-start
      (case-lambda
        ((port handler) (http-server-start "127.0.0.1" port handler))
        ((host port handler)
         (let* ((listener (tcp-listen host port))
                (actual-port (tcp-local-port listener))
                (running (vector #t))
                (accept-vt
                  (make-virtual-thread
                    (lambda ()
                      (let loop ()
                        (when (vector-ref running 0)
                          (let ((conn (guard (exn (else #f))
                                        (tcp-accept listener))))
                            (when conn
                              (let ((worker (make-virtual-thread
                                              (lambda ()
                                                (handle-connection conn handler)))))
                                (virtual-thread-start! worker)))
                            (when (vector-ref running 0)
                              (loop)))))))))
           (virtual-thread-start! accept-vt)
           (make-http-server listener actual-port running accept-vt)))))

    (define (http-server-stop srv)
      (unless (http-server? srv)
        (error "http-server-stop: expected an http-server" srv))
      (vector-set! (server-running-box srv) 0 #f)
      (tcp-close (server-listener srv))
      (guard (exn (else #f))
        (virtual-thread-join! (server-accept-vt srv))))

    (define http-serve
      (case-lambda
        ((port handler) (http-serve "127.0.0.1" port handler))
        ((host port handler)
         (let ((srv (http-server-start host port handler)))
           (virtual-thread-join! (server-accept-vt srv))))))))
