;; Security, buffer-boundary, and malformed-input tests for
;; (npl net), (npl http), (npl json), (npl sxml), and (npl uri).
(import (scheme base)
        (scheme char)
        (npl test)
        (npl net)
        (npl fs)
        (npl http)
        (npl json)
        (npl sxml)
        (npl uri)
        (npl thread)
        (npl thread virtual))

(define (direct-http-get . args)
  (parameterize ((current-http-proxy #f)) (apply http-get args)))

(test-begin "net-web-security")

;; 1. Buffered socket-read-line across the 8192-byte boundary (CRLF split at 8191/8192)
(test-equal "net-crlf-split-at-8k-boundary"
  '(#t #t #u8(9 8 7 6))
  (let* ((srv (tcp-listen "127.0.0.1" 0))
         (port (tcp-local-port srv))
         (big1 (make-string 8191 #\a))
         (big2 (make-string 10000 #\b))
         (server-vt
           (make-virtual-thread
             (lambda ()
               (let ((conn (tcp-accept srv)))
                 (let ((l1 (socket-read-line conn))
                       (l2 (socket-read-line conn))
                       (tail (socket-read-exact conn 4)))
                   (socket-close conn)
                   (tcp-close srv)
                   (list (string=? l1 big1)
                         (string=? l2 big2)
                         tail)))))))
    (virtual-thread-start! server-vt)
    (let ((cli (tcp-connect "127.0.0.1" port)))
      (socket-write-all cli (string-append big1 "\r\n" big2 "\n"))
      (socket-write-all cli #u8(9 8 7 6))
      (socket-close cli)
      (virtual-thread-join! server-vt))))

;; 2. socket-read-line max-len enforcement (both buffered fast path and slow path)
(test-assert "net-max-len-enforced"
  (let* ((srv (tcp-listen "127.0.0.1" 0))
         (port (tcp-local-port srv))
         (server-vt
           (make-virtual-thread
             (lambda ()
               (let ((conn (tcp-accept srv)))
                 (let* ((first (socket-read-line conn 16)) ; populates 8KB rbuf with line 2
                        (fast-ok (guard (exn (else #t))
                                   (socket-read-line conn 8) ; hits buffered fast path!
                                   #f)))
                   (socket-close conn)
                   (tcp-close srv)
                   (and (string=? first "ok") fast-ok)))))))
    (virtual-thread-start! server-vt)
    (let ((cli (tcp-connect "127.0.0.1" port)))
      (socket-write-all cli "ok\nthis-line-is-way-longer-than-8-bytes\n")
      (socket-close cli)
      (virtual-thread-join! server-vt))))

;; 3. Out-of-bounds buffer slices and negative counts rejected
(test-assert "net-bounds-checked"
  (let* ((srv (tcp-listen "127.0.0.1" 0))
         (port (tcp-local-port srv))
         (cli (tcp-connect "127.0.0.1" port))
         (conn (tcp-accept srv))
         (bv (make-bytevector 4 0)))
    (dynamic-wind
      (lambda () (values))
      (lambda ()
        (and (guard (exn (else #t)) (socket-read conn bv -1 2) #f)
             (guard (exn (else #t)) (socket-read conn bv 2 5) #f)
             (guard (exn (else #t)) (socket-write cli bv 3 2) #f)
             (guard (exn (else #t)) (socket-read-exact conn -1) #f)))
      (lambda ()
        (socket-close cli)
        (socket-close conn)
        (tcp-close srv)))))

;; 4. HTTP CRLF header injection rejected + >64KB large body roundtrip
(test-assert "http-crlf-rejection-and-large-body"
  (let* ((large-body (make-string 70000 #\Z))
         (srv (http-server-start
                "127.0.0.1" 0
                (lambda (req)
                  (make-http-response 200 '(("Content-Type" . "text/plain")) large-body))))
         (url (string-append "http://127.0.0.1:"
                             (number->string (http-server-port srv))
                             "/large")))
    (dynamic-wind
      (lambda () (values))
      (lambda ()
        (let ((crlf-rejected
                (guard (exn (else #t))
                  (direct-http-get url '(("X-Evil" . "foo\r\nX-Injected: bar")))
                  #f))
              (resp (direct-http-get url)))
          (and crlf-rejected
               (= (http-response-status resp) 200)
               (= (bytevector-length (http-response-body resp)) 70000)
               (string=? (utf8->string (http-response-body resp)) large-body))))
      (lambda () (http-server-stop srv)))))

;; 5. Strict RFC 8259 JSON malformed inputs rejected
(test-assert "json-malformed-rejected"
  (let ((bad '("" "   " "01" "-01" "[1,]" "{\"a\":1,}"
               "\"\\uD800\"" "\"\\uDC00\"" "\"\\uD800abc\""
               "1 2" "[1 2]" "{\"a\" 1}" "tru" "nul" "1." "1e")))
    (let loop ((xs bad))
      (if (null? xs)
          #t
          (and (guard (exn ((json-error? exn) #t) (else #f))
                 (string->json (car xs))
                 #f)
               (loop (cdr xs)))))))

;; 6. Malformed XML & dangerous/invalid numeric character references rejected
(test-assert "sxml-malformed-rejected"
  (let ((bad '("<a></b>" "<a>" "<a attr=\"unterminated>"
               "<a>&unknown;</a>" "<a>&#0;</a>"
               "<a>&#xD800;</a>" "<a>&#x110000;</a>"
               "<!-- unterminated" "<![CDATA[unterminated")))
    (let loop ((xs bad))
      (if (null? xs)
          #t
          (and (guard (exn (else #t))
                 (xml->sxml (car xs))
                 #f)
               (loop (cdr xs)))))))

;; 7. URI dot-segment traversal clamping and malformed authority rejection
(test-equal "uri-traversal-and-malformed"
  '("http://a/etc/passwd" #t #t "%2" "%ZZ")
  (list (uri->string (uri-resolve "http://a/b/c" "../../../../etc/passwd"))
        (guard (exn (else #t)) (string->uri "http://host:notaport/x") #f)
        (guard (exn (else #t)) (string->uri "http://[::1/x") #f)
        (uri-decode "%2")
        (uri-decode "%ZZ")))

;; 8. Unsupported URI scheme rejected (no silent plaintext), HEAD/204 body suppressed, generational handle safety, copy-file self-copy rejected
(test-assert "coderabbit-regressions"
  (let* ((scheme-rejected
           (guard (exn (else #t))
             (http-get "ftp://example.com/")
             #f))
         ;; Generational handle safety: closing A twice after opening B must not close B
         (u1 (udp-open))
         (_ (udp-close u1))
         (u2 (udp-open))
         (_ (udp-bind! u2 "127.0.0.1" 0))
         (_ (udp-close u1)) ; stale handle A must be a no-op, NOT close u2!
         (u2-still-alive (> (udp-local-port u2) 0))
         (_ (udp-close u2))
         ;; copy-file self-copy must raise without truncating source
         (tmp (path-join (fs-current-directory) ".tmp-self-copy.txt"))
         (self-copy-safe
           (dynamic-wind
             (lambda () (write-file-string tmp "keep-content"))
             (lambda ()
               (let ((raised (guard (exn (else #t)) (copy-file tmp tmp) #f)))
                 (and raised (string=? (read-file-string tmp) "keep-content"))))
             (lambda () (when (fs-exists? tmp) (fs-delete-file tmp))))))
    (and scheme-rejected u2-still-alive self-copy-safe)))

;; 9. Deep security audit regressions:
;;    - NUL-byte rejection in FS paths & net hostnames
;;    - Port range validation (0..65535)
;;    - HTTP CL.CL & TE.CL request smuggling rejected with 400 Bad Request
;;    - HTTP header name injection rejected
;;    - XML deep nesting DoS (>512) & XML 1.0 illegal char ref (&#1;, &#xFFFF;) rejected
;;    - URI CRLF control chars & IPv6 out-of-range port rejected
;;    - JSON exact rational (1/2) serializes as valid JSON number
(test-assert "security-audit-hardening"
  (let* ((nul-str (string-append "safe" (string (integer->char 0)) ".txt"))
         (fs-nul-rej (guard (exn (else #t)) (fs-stat nul-str) #f))
         (net-nul-rej (guard (exn (else #t)) (tcp-connect nul-str 80) #f))
         (port-rej (and (guard (exn (else #t)) (tcp-listen "127.0.0.1" -1) #f)
                        (guard (exn (else #t)) (tcp-listen "127.0.0.1" 65536) #f)))
         (uri-sec (and (guard (exn (else #t)) (string->uri "http://a.test/\r\nX: y") #f)
                       (guard (exn (else #t)) (string->uri "http://[::1]:99999/x") #f)
                       (guard (exn (else #t)) (string->uri "http://[::1]junk/x") #f)))
         (xml-sec (and (guard (exn (else #t)) (xml->sxml "<a>&#1;</a>") #f)
                       (guard (exn (else #t)) (xml->sxml "<a>&#xFFFF;</a>") #f)
                       (guard (exn (else #t))
                         (let loop ((i 0) (s ""))
                           (if (= i 520)
                               (xml->sxml s)
                               (loop (+ i 1) (string-append "<a>" s "</a>"))))
                         #f)))
         (json-rat (string=? (json->string 1/2) "0.5"))
         (hdr-name-rej (guard (exn (else #t))
                         (direct-http-get "http://127.0.0.1:1/" '(("Bad:Name" . "v")))
                         #f))
         ;; Raw TCP test against HTTP server: CL.CL & TE.CL must return 400
         (srv (http-server-start
                "127.0.0.1" 0
                (lambda (req) (make-http-response 200 '() "ok"))))
         (port (http-server-port srv))
         (smuggle-400
           (dynamic-wind
             (lambda () (values))
             (lambda ()
               (define (send-raw raw)
                 (let ((c (tcp-connect "127.0.0.1" port)))
                   (dynamic-wind
                     (lambda () (values))
                     (lambda ()
                       (socket-write-all c raw)
                       (socket-read-line c))
                     (lambda () (socket-close c)))))
               (let ((r1 (send-raw "POST / HTTP/1.1\r\nHost: a\r\nContent-Length: 1\r\nContent-Length: 2\r\n\r\na"))
                     (r2 (send-raw "POST / HTTP/1.1\r\nHost: a\r\nTransfer-Encoding: chunked\r\nContent-Length: 1\r\n\r\n0\r\n\r\n")))
                 (and (string=? r1 "HTTP/1.1 400 Bad Request")
                      (string=? r2 "HTTP/1.1 400 Bad Request"))))
             (lambda () (http-server-stop srv)))))
    (and fs-nul-rej net-nul-rej port-rej uri-sec xml-sec json-rat hdr-name-rej smuggle-400)))

;; ---- HTTP wire-protocol hardening (RFC 9110 / RFC 9112) ----
;;
;; Each case is one malformed or hostile request line / field, sent over a
;; real socket to a real server. A smuggling vector has to be rejected at the
;; connection, not merely discouraged by a library helper.

;; string-ci=? is not in (scheme base) here, and the tests only need a
;; case-insensitive prefix test for header names.
(define (ci-prefix? s prefix)
  (and (>= (string-length s) (string-length prefix))
       (let loop ((i 0))
         (or (= i (string-length prefix))
             (and (char=? (char-downcase (string-ref s i))
                          (char-downcase (string-ref prefix i)))
                  (loop (+ i 1)))))))

(define (read-response-head conn)
  (let loop ((acc '()))
    (let ((line (socket-read-line conn)))
      (if (or (eof-object? line) (string=? line ""))
          (reverse acc)
          (loop (cons line acc))))))

(define (wire-request port raw)
  (let ((cli (tcp-connect "127.0.0.1" port)))
    (socket-write-all cli raw)
    (let ((status (socket-read-line cli)))
      (let ((head (read-response-head cli)))
        (socket-close cli)
        (cons status head)))))

(test-equal "http-wire-hardening"
  '("HTTP/1.1 400 Bad Request"     ; field name with a space before ':'
    "HTTP/1.1 400 Bad Request"     ; space inside the method
    "HTTP/1.1 400 Bad Request"     ; space inside the target
    "HTTP/1.1 400 Bad Request"     ; HTTP/1.1 without Host
    "HTTP/1.1 400 Bad Request"     ; two Host fields
    "HTTP/1.1 200 OK"              ; Connection: keep-alive, Upgrade
    "HTTP/1.1 200 OK")             ; one leading blank line is ignored
  (let ((srv (http-server-start
               "127.0.0.1" 0
               (lambda (req) (make-http-response 200 '() "ok")))))
    (let ((port (http-server-port srv)))
      (dynamic-wind
        (lambda () (values))
        (lambda ()
          (list
            (car (wire-request port
                   "GET / HTTP/1.1\r\nHost: a\r\nContent-Length : 5\r\n\r\n"))
            (car (wire-request port
                   "GE T / HTTP/1.1\r\nHost: a\r\n\r\n"))
            (car (wire-request port
                   "GET /a b HTTP/1.1\r\nHost: a\r\n\r\n"))
            (car (wire-request port "GET / HTTP/1.1\r\n\r\n"))
            (car (wire-request port
                   "GET / HTTP/1.1\r\nHost: a\r\nHost: b\r\n\r\n"))
            (car (wire-request port
                   "GET / HTTP/1.1\r\nHost: a\r\nConnection: keep-alive, Upgrade\r\n\r\n"))
            (car (wire-request port
                   "\r\nGET / HTTP/1.1\r\nHost: a\r\n\r\n"))))
        (lambda () (http-server-stop srv))))))

;; A multi-token Connection header must keep the connection alive: two
;; pipelined requests on one connection have to get two answers.
(test-equal "http-connection-token-list"
  '("HTTP/1.1 200 OK" "HTTP/1.1 200 OK")
  (let ((srv (http-server-start
               "127.0.0.1" 0
               (lambda (req) (make-http-response 200 '() "")))))
    (let ((port (http-server-port srv)))
      (dynamic-wind
        (lambda () (values))
        (lambda ()
          (let ((cli (tcp-connect "127.0.0.1" port)))
            (socket-write-all
              cli
              (string-append
                "GET /one HTTP/1.1\r\nHost: a\r\nConnection: keep-alive, Upgrade\r\n\r\n"
                "GET /two HTTP/1.1\r\nHost: a\r\nConnection: close\r\n\r\n"))
            (let ((s1 (socket-read-line cli)))
              (read-response-head cli)
              (let ((s2 (socket-read-line cli)))
                (socket-close cli)
                (list s1 s2)))))
        (lambda () (http-server-stop srv))))))

;; A 204 response must not carry Content-Length (RFC 9110 §8.6).
(test-equal "http-204-no-content-length"
  #f
  (let ((srv (http-server-start
               "127.0.0.1" 0
               (lambda (req) (make-http-response 204 '() "")))))
    (let ((port (http-server-port srv)))
      (dynamic-wind
        (lambda () (values))
        (lambda ()
          (let* ((response (wire-request port "GET / HTTP/1.1\r\nHost: a\r\n\r\n"))
                 (head (cdr response)))
            (let loop ((xs head))
              (cond
                ((null? xs) #f)
                ((ci-prefix? (car xs) "Content-Length:") #t)
                (else (loop (cdr xs)))))))
        (lambda () (http-server-stop srv))))))

;; A trailer section over the limit must raise the parser's limit error.
(test-equal "http-chunked-trailer-bound"
  "http: too many chunked trailers"
  (let* ((srv (tcp-listen "127.0.0.1" 0))
         (port (tcp-local-port srv))
         (response
           (let loop ((i 0) (lines '("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n")))
             (if (= i 200)
                 (apply string-append (reverse (cons "\r\n" lines)))
                 (loop (+ i 1) (cons "X-Trailer: v\r\n" lines)))))
         (server (make-virtual-thread
                   (lambda ()
                     (let ((conn (tcp-accept srv)))
                       (dynamic-wind
                         (lambda () (values))
                         (lambda ()
                           (socket-read-line conn)
                           (read-response-head conn)
                           (socket-write-all conn response))
                         (lambda () (socket-close conn))))))))
    (dynamic-wind
      (lambda () (virtual-thread-start! server))
      (lambda ()
        (let ((result
                (guard (exn ((error-object? exn) (error-object-message exn)))
                  (direct-http-get (string-append "http://127.0.0.1:"
                                                  (number->string port) "/"))
                  #f)))
          (virtual-thread-join! server)
          result))
      (lambda () (tcp-close srv)))))

;; A connection that never sends a request must be closed by the idle
;; timeout, not held open (and not left pinning a worker).
(test-equal "http-idle-timeout-closes"
  #t
  (let ((srv (http-server-start
               "127.0.0.1" 0
               (lambda (req) (make-http-response 200 '() "ok"))
               8        ; max connections
               0.2)))   ; idle timeout in seconds
    (let ((port (http-server-port srv)))
      (dynamic-wind
        (lambda () (values))
        (lambda ()
          (let ((cli (tcp-connect "127.0.0.1" port)))
            ;; Say nothing at all: the server's read has to time out.
            (thread-sleep! 1)
            (let ((line (socket-read-line cli)))
              (socket-close cli)
              (eof-object? line))))
        (lambda () (http-server-stop srv))))))

(define (string-has? s sub)
  (let ((n (string-length sub)) (m (string-length s)))
    (let loop ((i 0))
      (cond ((> (+ i n) m) #f)
            ((string=? (substring s i (+ i n)) sub) #t)
            (else (loop (+ i 1)))))))

;; Only a response line has a status code. A POST whose path happens to put
;; three digits at 9..11 (`/ab/204`) used to be read as a 204 response and
;; lost its Content-Length, which changes the request body framing.
(test-equal "http-request-path-with-status-digits"
  "4"
  (let ((srv (http-server-start
               "127.0.0.1" 0
               (lambda (req)
                 (make-http-response
                   200 '()
                   (number->string (bytevector-length
                                     (http-request-body req))))))))
    (dynamic-wind
      (lambda () (values))
      (lambda ()
        (parameterize ((current-http-proxy #f))
          (utf8->string
            (http-response-body
              (http-post (string-append "http://127.0.0.1:"
                                        (number->string (http-server-port srv))
                                        "/ab/204")
                         "body")))))
      (lambda () (http-server-stop srv)))))

;; Truncated markup must be reported as a syntax error, not as a char=?
;; type error from peeking past the end of the input.
(test-equal "sxml-truncated-input"
  '(#t #t)
  (list
    (guard (e (#t (and (error-object? e)
                       (string-has? (error-object-message e) "unterminated"))))
      (xml->sxml "<!-- x --")
      #f)
    (guard (e (#t (and (error-object? e)
                       (string-has? (error-object-message e) "unterminated"))))
      (xml->sxml "<!DOCTYPE a <!")
      #f)))

;; ---- URI authority and character rules ----

(test-equal "uri-authority-hardening"
  '(#t #t "example.com" "::1")
  (list
    ;; A second '@' means the authority can be read two ways.
    (guard (exn (else #t)) (string->uri "http://a@trusted.example@evil.example/") #f)
    ;; A space is not allowed in a URI.
    (guard (exn (else #t)) (string->uri "http://example.com/a b") #f)
    ;; Host is case-insensitive and normalized.
    (uri-host (string->uri "http://ExAmPle.COM/"))
    (uri-host (string->uri "http://[::1]:80/"))))

;; ---- JSON numeric limits and writer hardening ----

(test-equal "json-number-limit"
  '(#t #t)
  (list
    (parameterize ((json-number-of-character-limit 8))
      (guard (exn (else #t)) (string->json "1234567890123") #f))
    (guard (exn (else #t)) (string->json "1e999999999") #f)))

(test-equal "json-writer-hardening"
  '(#t #t)
  (list
    ;; Improper alist is a json error, not a raw type error.
    (guard (exn (else #t)) (json->string (cons (cons 'a 1) 2)) #f)
    ;; Depth is bounded on the way out too.
    (parameterize ((json-nesting-depth-limit 4))
      (guard (exn (else #t))
        (json->string (vector (vector (vector (vector (vector 1))))))
        #f))))

;; ---- SXML/XML 1.0 well-formedness ----

(test-equal "sxml-doctype-and-injection"
  '((a) (a) #t #t #t #t #t #t)
  (list
    ;; A '>' inside a quoted entity value must not end the DOCTYPE, and a
    ;; comment in the internal subset may contain '>' and ']'.
    (cadr (xml->sxml "<!DOCTYPE a [ <!ENTITY x \">\"> ]><a/>"))
    (cadr (xml->sxml "<!DOCTYPE a [ <!-- ] > --> ]><a/>"))
    ;; A tag name that is not an XML Name cannot be serialized.
    (guard (exn (else #t)) (sxml->xml (list (string->symbol "a b"))) #f)
    ;; Neither can an attribute name.
    (guard (exn (else #t))
      (sxml->xml (list 'a (list '@ (list (string->symbol "on load") "x"))))
      #f)
    ;; '?>' inside a processing instruction would end it early.
    (guard (exn (else #t)) (sxml->xml (list '*PI* 'xml "a?>b")) #f)
    ;; Duplicate attributes and a literal '<' in a value are not well formed.
    (guard (exn (else #t)) (xml->sxml "<a x=\"1\" x=\"2\"/>") #f)
    (guard (exn (else #t)) (xml->sxml "<a x=\"<\"/>") #f)
    ;; '--' in a comment, ']]>' in text, and two root elements are errors.
    (and (guard (exn (else #t)) (xml->sxml "<a><!-- x -- y --></a>") #f)
         (guard (exn (else #t)) (xml->sxml "<a>x]]>y</a>") #f)
         (guard (exn (else #t)) (xml->sxml "<a/><b/>") #f))))

;; An attribute value holding a newline must survive a round trip: the parser
;; normalizes a literal one to a space, so the writer has to emit &#xA;.
(test-equal "sxml-attr-newline-roundtrip"
  #t
  (let* ((value (string-append "a" (string #\newline) "b"))
         (xml (sxml->string (list 'a (list '@ (list 'x value)))))
         (back (xml->sxml xml)))
    (let* ((attrs (cadr (cadr back)))
           (pair (assq 'x (cdr attrs))))
      (string=? (cadr pair) value))))

(test-end "net-web-security")
(finish-tests "net-web-security")
