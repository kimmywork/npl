;; Security, buffer-boundary, and malformed-input tests for
;; (npl net), (npl http), (npl json), (npl sxml), and (npl uri).
(import (scheme base)
        (npl test)
        (npl net)
        (npl fs)
        (npl http)
        (npl json)
        (npl sxml)
        (npl uri)
        (npl thread virtual))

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
                  (http-get url '(("X-Evil" . "foo\r\nX-Injected: bar")))
                  #f))
              (resp (http-get url)))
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

;; 8. HTTPS rejected (no silent plaintext), HEAD/204 body suppressed, generational handle safety, copy-file self-copy rejected
(test-assert "coderabbit-regressions"
  (let* ((https-rejected
           (guard (exn (else #t))
             (http-get "https://example.com/")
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
    (and https-rejected u2-still-alive self-copy-safe)))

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
                         (http-get "http://127.0.0.1:1/" '(("Bad:Name" . "v")))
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

(test-end "net-web-security")
(finish-tests "net-web-security")
