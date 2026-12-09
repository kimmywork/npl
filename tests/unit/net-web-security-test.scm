;; Security, buffer-boundary, and malformed-input tests for
;; (npl net), (npl http), (npl json), (npl sxml), and (npl uri).
(import (scheme base)
        (npl test)
        (npl net)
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

;; 2. socket-read-line max-len enforcement (both fast path and slow path)
(test-assert "net-max-len-enforced"
  (let* ((srv (tcp-listen "127.0.0.1" 0))
         (port (tcp-local-port srv))
         (server-vt
           (make-virtual-thread
             (lambda ()
               (let ((conn (tcp-accept srv)))
                 (let ((ok (guard (exn (else #t))
                             (socket-read-line conn 8)
                             #f)))
                   (socket-close conn)
                   (tcp-close srv)
                   ok))))))
    (virtual-thread-start! server-vt)
    (let ((cli (tcp-connect "127.0.0.1" port)))
      (socket-write-all cli "this-line-is-way-longer-than-8-bytes\n")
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

(test-end "net-web-security")
(finish-tests "net-web-security")
