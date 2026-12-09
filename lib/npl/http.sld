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

    (define (read-headers sock)
      (let loop ((acc '()) (count 0))
        (when (> count MAX-HEADERS)
          (error "http: too many headers" count))
        (let ((line (socket-read-line sock 16384)))
          (cond
            ((eof-object? line) (reverse acc))
            ((string=? line "") (reverse acc))
            (else
             (let ((colon (index-of-char line #\: 0)))
               (if colon
                   (let ((k (string-trim (substring line 0 colon)))
                         (v (string-trim (substring line (+ colon 1) (string-length line)))))
                     (loop (cons (cons k v) acc) (+ count 1)))
                   (loop acc count))))))))

    (define (read-chunked-body sock)
      (let ((out (open-output-bytevector)))
        (let loop ()
          (let ((line (socket-read-line sock)))
            (when (eof-object? line)
              (error "http: unexpected EOF in chunked body"))
            (let* ((semi (index-of-char line #\; 0))
                   (hex (string-trim (if semi (substring line 0 semi) line)))
                   (size (string->number hex 16)))
              (unless (and (exact-integer? size) (>= size 0))
                (error "http: invalid chunk size" line))
              (if (= size 0)
                  ;; Consume trailing CRLF (and any trailers)
                  (let drain ()
                    (let ((t (socket-read-line sock)))
                      (unless (or (eof-object? t) (string=? t ""))
                        (drain)))
                    (get-output-bytevector out))
                  (let ((chunk (socket-read-exact sock size)))
                    (write-bytevector chunk out)
                    (socket-read-line sock) ; trailing CRLF after chunk data
                    (loop))))))))

    (define (read-until-eof sock)
      (let ((out (open-output-bytevector)))
        (let loop ()
          (let ((chunk (socket-read sock 8192)))
            (if (eof-object? chunk)
                (get-output-bytevector out)
                (begin
                  (write-bytevector chunk out)
                  (loop)))))))

    (define (read-body sock headers read-to-eof?)
      (let ((te (http-header-ref headers "transfer-encoding"))
            (cl (http-header-ref headers "content-length")))
        (cond
          ((and te (string=? (string-downcase (string-trim te)) "chunked"))
           (read-chunked-body sock))
          (cl
           (let ((n (string->number (string-trim cl))))
             (unless (and (exact-integer? n) (>= n 0))
               (error "http: invalid Content-Length" cl))
             (if (= n 0) #u8() (socket-read-exact sock n))))
          (read-to-eof? (read-until-eof sock))
          (else #u8()))))

    (define (assert-no-crlf s who)
      (let ((len (string-length s)))
        (let loop ((i 0))
          (when (< i len)
            (let ((ch (string-ref s i)))
              (when (or (char=? ch #\return) (char=? ch #\newline))
                (error who "CRLF not allowed in HTTP header" s)))
            (loop (+ i 1))))))

    (define (write-headers-and-body sock start-line headers body)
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
            (assert-no-crlf (car h) "http")
            (assert-no-crlf (cdr h) "http")
            (write-string (car h) out)
            (write-string ": " out)
            (write-string (cdr h) out)
            (write-string "\r\n" out))
          hdrs)
        (write-string "\r\n" out)
        (let ((hdr-bv (string->utf8 (get-output-string out))))
          (cond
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
             (host (uri-host u))
             (port (or (uri-port u) 80))
             (target (uri-request-target u))
             (host-hdr (if (uri-port u)
                           (string-append host ":" (number->string port))
                           host))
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
              body)
            (let ((status-line (socket-read-line sock)))
              (when (eof-object? status-line)
                (error "http: server closed connection without response"))
              (call-with-values
                (lambda () (parse-status-line status-line))
                (lambda (status reason)
                  (let* ((resp-hdrs (read-headers sock))
                         (no-body? (or (string=? method "HEAD")
                                       (= status 204) (= status 304)))
                         (resp-body (if no-body?
                                        #u8()
                                        (read-body sock resp-hdrs #t))))
                    (%make-http-response status reason resp-hdrs resp-body))))))
          (lambda () (socket-close sock)))))

    (define (redirect-status? code)
      (or (= code 301) (= code 302) (= code 303) (= code 307) (= code 308)))

    (define http-request
      (case-lambda
        ((method url) (http-request method url '() #u8() 5))
        ((method url headers) (http-request method url headers #u8() 5))
        ((method url headers body) (http-request method url headers body 5))
        ((method url headers body max-redirects)
         (let loop ((m method) (u url) (b body) (rem max-redirects))
           (let* ((resp (send-once m u headers b))
                  (code (http-response-status resp))
                  (loc (http-header-ref (http-response-headers resp) "location")))
             (if (and (> rem 0) (redirect-status? code) loc)
                 (let ((next-url (uri->string (uri-resolve u loc)))
                       (next-m (if (= code 303) "GET" m))
                       (next-b (if (= code 303) #u8() b)))
                   (loop next-m next-url next-b (- rem 1)))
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
        (unless (and sp1 sp2)
          (error "http: malformed request line" line))
        (values (substring line 0 sp1)
                (substring line (+ sp1 1) sp2)
                (substring line (+ sp2 1) (string-length line)))))

    (define (handle-connection conn handler)
      (dynamic-wind
        (lambda () (values))
        (lambda ()
          (let loop ()
            (let ((req-line (guard (exn (else (eof-object)))
                              (socket-read-line conn))))
              (unless (or (eof-object? req-line) (string=? req-line ""))
                (call-with-values
                  (lambda () (parse-request-line req-line))
                  (lambda (method target version)
                    (let* ((hdrs (read-headers conn))
                           (body (read-body conn hdrs #f))
                           (req (%make-http-request method target hdrs body))
                           (conn-hdr (http-header-ref hdrs "connection"))
                           (keep-alive?
                             (if conn-hdr
                                 (string=? (string-downcase (string-trim conn-hdr))
                                           "keep-alive")
                                 (string=? version "HTTP/1.1")))
                           (resp (guard (exn (else
                                              (make-http-response
                                                500 "Internal Server Error"
                                                '(("Content-Type" . "text/plain"))
                                                "Internal Server Error")))
                                   (handler req)))
                           (rhdrs0 (http-response-headers resp))
                           (rhdrs (if (http-header-ref rhdrs0 "connection")
                                      rhdrs0
                                      (http-header-set
                                        rhdrs0 "Connection"
                                        (if keep-alive? "keep-alive" "close")))))
                      (write-headers-and-body
                        conn
                        (string-append "HTTP/1.1 "
                                       (number->string (http-response-status resp))
                                       " "
                                       (http-response-reason resp))
                        rhdrs
                        (http-response-body resp))
                      (when keep-alive? (loop)))))))))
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
                                (virtual-thread-start! worker))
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
