;; Unit & end-to-end tests for (npl tls) and HTTPS client in (npl http).
(import (scheme base)
        (scheme file)
        (scheme write)
        (npl test)
        (npl fs)
        (npl net)
        (npl tls)
        (npl http)
        (npl process)
        (npl thread)
        (npl thread virtual))

(test-begin "npl-tls")

;; 1. Feature probe & version
(test-equal "tls-availability-and-version"
  '(#t #t 0)
  (list (boolean? (tls-available?))
        (string? (tls-version))
        (tls-open-session-count)))

(if (not (tls-available?))
    ;; Stub build (-DNPL_ENABLE_TLS=OFF): verify clean failure on TLS operations.
    (test-equal "tls-disabled-raises"
      '("" #t #t)
      (list (tls-version)
            (guard (exn (else #t)) (make-tls-config) #f)
            (guard (exn (else #t)) (default-tls-config) #f)))
    ;; Full Mbed TLS 3.6 build: end-to-end local HTTPS + TLS tests.
    (let* ((tmp (make-temporary-directory))
           (cert-path (path-join tmp "cert.pem"))
           (key-path (path-join tmp "key.pem"))
           (port-path (path-join tmp "port.txt"))
           (srv-script (path-join tmp "https_server.py"))
           ;; Plain HTTP server for https -> http cross-origin redirect check.
           (http-srv
             (http-server-start
               "127.0.0.1" 0
               (lambda (req)
                 (let ((auth (http-header-ref (http-request-headers req) "authorization"))
                       (cookie (http-header-ref (http-request-headers req) "cookie")))
                   (make-http-response
                     200 '(("Content-Type" . "text/plain"))
                     (string-append "auth=" (if auth auth "none")
                                    ";cookie=" (if cookie cookie "none")))))))
           (http-port (http-server-port http-srv)))
      (dynamic-wind
        (lambda () (values))
        (lambda ()
          ;; Generate ephemeral self-signed ECDSA cert with localhost + 127.0.0.1 SAN.
          (let ((rc (run-process
                      (list "openssl" "req" "-x509" "-newkey" "ec"
                            "-pkeyopt" "ec_paramgen_curve:prime256v1"
                            "-keyout" key-path "-out" cert-path
                            "-days" "1" "-nodes"
                            "-subj" "/CN=localhost"
                            "-addext" "subjectAltName=DNS:localhost,IP:127.0.0.1")
                      #f)))
            (unless (= rc 0)
              (error "tls-test: openssl cert generation failed" rc)))

          ;; Write minimal local Python 3 TLS 1.2/1.3 HTTPS server.
          (call-with-output-file srv-script
            (lambda (p)
              (write-string
                "import http.server, ssl, sys, threading, os\n" p)
              (write-string
                "cert, key, port_file, http_port = sys.argv[1:5]\n" p)
              (write-string
                "class H(http.server.BaseHTTPRequestHandler):\n" p)
              (write-string
                "    protocol_version = 'HTTP/1.1'\n" p)
              (write-string
                "    def log_message(self, *a): pass\n" p)
              (write-string
                "    def do_GET(self):\n" p)
              (write-string
                "        if self.path == '/hello':\n" p)
              (write-string
                "            b = b'hello-https'\n" p)
              (write-string
                "            self.send_response(200)\n" p)
              (write-string
                "            self.send_header('Content-Length', str(len(b)))\n" p)
              (write-string
                "            self.send_header('Connection', 'close')\n" p)
              (write-string
                "            self.end_headers()\n" p)
              (write-string
                "            self.wfile.write(b)\n" p)
              (write-string
                "        elif self.path == '/chunked':\n" p)
              (write-string
                "            self.send_response(200)\n" p)
              (write-string
                "            self.send_header('Transfer-Encoding', 'chunked')\n" p)
              (write-string
                "            self.send_header('Connection', 'close')\n" p)
              (write-string
                "            self.end_headers()\n" p)
              (write-string
                "            self.wfile.write(b'7\\r\\nchunked\\r\\n6\\r\\n-https\\r\\n0\\r\\n\\r\\n')\n" p)
              (write-string
                "        elif self.path == '/downgrade':\n" p)
              (write-string
                "            self.send_response(302)\n" p)
              (write-string
                "            self.send_header('Location', f'http://127.0.0.1:{http_port}/check')\n" p)
              (write-string
                "            self.send_header('Content-Length', '0')\n" p)
              (write-string
                "            self.send_header('Connection', 'close')\n" p)
              (write-string
                "            self.end_headers()\n" p)
              (write-string
                "        elif self.path == '/truncate':\n" p)
              (write-string
                "            self.send_response(200)\n" p)
              (write-string
                "            self.send_header('Connection', 'close')\n" p)
              (write-string
                "            self.end_headers()\n" p)
              (write-string
                "            self.wfile.write(b'partial')\n" p)
              (write-string
                "            self.wfile.flush()\n" p)
              (write-string
                "            os.close(self.connection.fileno())\n" p)
              (write-string
                "            return\n" p)
              (write-string
                "        elif self.path == '/__shutdown':\n" p)
              (write-string
                "            b = b'bye'\n" p)
              (write-string
                "            self.send_response(200)\n" p)
              (write-string
                "            self.send_header('Content-Length', str(len(b)))\n" p)
              (write-string
                "            self.send_header('Connection', 'close')\n" p)
              (write-string
                "            self.end_headers()\n" p)
              (write-string
                "            self.wfile.write(b)\n" p)
              (write-string
                "            threading.Thread(target=self.server.shutdown, daemon=True).start()\n" p)
              (write-string
                "        else:\n" p)
              (write-string
                "            b = self.path[1:].encode()\n" p)
              (write-string
                "            self.send_response(200)\n" p)
              (write-string
                "            self.send_header('Content-Length', str(len(b)))\n" p)
              (write-string
                "            self.send_header('Connection', 'close')\n" p)
              (write-string
                "            self.end_headers()\n" p)
              (write-string
                "            self.wfile.write(b)\n" p)
              (write-string
                "    def do_POST(self):\n" p)
              (write-string
                "        if self.path == '/early-response':\n" p)
              (write-string
                "            self.send_response(200)\n" p)
              (write-string
                "            self.send_header('Content-Length', '0')\n" p)
              (write-string
                "            self.end_headers()\n" p)
              (write-string
                "            self.wfile.flush()\n" p)
              (write-string
                "            import time; time.sleep(0.5)\n" p)
              (write-string
                "            return\n" p)
              (write-string
                "        n = int(self.headers.get('Content-Length', '0'))\n" p)
              (write-string
                "        body = self.rfile.read(n)\n" p)
              (write-string
                "        b = b'echo:' + body\n" p)
              (write-string
                "        self.send_response(200)\n" p)
              (write-string
                "        self.send_header('Content-Length', str(len(b)))\n" p)
              (write-string
                "        self.send_header('Connection', 'close')\n" p)
              (write-string
                "        self.end_headers()\n" p)
              (write-string
                "        self.wfile.write(b)\n" p)
              (write-string
                "class S(http.server.ThreadingHTTPServer):\n" p)
              (write-string
                "    allow_reuse_address = True\n" p)
              (write-string
                "    daemon_threads = True\n" p)
              (write-string
                "    def close_request(self, request):\n" p)
              (write-string
                "        try: super().close_request(request)\n" p)
              (write-string
                "        except OSError: pass\n" p)
              (write-string
                "srv = S(('127.0.0.1', 0), H)\n" p)
              (write-string
                "ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)\n" p)
              (write-string
                "ctx.load_cert_chain(certfile=cert, keyfile=key)\n" p)
              (write-string
                "srv.socket = ctx.wrap_socket(srv.socket, server_side=True)\n" p)
              ;; Terminate the tunnel at the local TLS handler. The client must
              ;; still use the authority in CONNECT as its TLS peer name.
              (write-string
                "class Tunnel(http.server.BaseHTTPRequestHandler):\n    def log_message(self, *args): pass\n    def do_CONNECT(self):\n        if self.path not in ('localhost:443', 'wrong.invalid:443'):\n            self.send_error(403)\n            return\n        self.send_response(200)\n        self.end_headers()\n        self.wfile.flush()\n        try:\n            with ctx.wrap_socket(self.connection, server_side=True) as tls:\n                H(tls, self.client_address, self.server)\n        except ssl.SSLError: pass\nproxy = S(('127.0.0.1', 0), Tunnel)\nthreading.Thread(target=proxy.serve_forever, daemon=True).start()\n" p)
              (write-string
                "tmp_p = port_file + '.tmp'\n" p)
              (write-string
                "open(tmp_p, 'w').write(str(srv.server_address[1]) + '\\n' + str(proxy.server_address[1]))\n" p)
              (write-string
                "os.replace(tmp_p, port_file)\n" p)
              (write-string
                "srv.serve_forever()\n" p)
              (write-string
                "srv.server_close()\n" p)))

          (let ((srv-thread
                  (thread-start!
                    (make-thread
                      (lambda ()
                        (run-process
                          (list "python3" srv-script cert-path key-path
                                port-path (number->string http-port))
                          #f))))))
            ;; Wait for port file to appear (up to 5s).
            (let wait ((tries 0))
              (cond
                ((file-exists? port-path) (values))
                ((>= tries 100) (error "tls-test: HTTPS server failed to start"))
                (else
                  (thread-sleep! 0.05)
                  (wait (+ tries 1)))))

            (let* ((https-port
                     (string->number
                       (call-with-input-file port-path read-line)))
                   (proxy-url
                     (string-append "http://127.0.0.1:"
                       (call-with-input-file port-path (lambda (p) (read-line p) (read-line p)))))
                   (https-base
                     (string-append "https://127.0.0.1:"
                                    (number->string https-port)))
                   (cfg-file (make-tls-config))
                   (cfg-pem (make-tls-config))
                   (cfg-untrusted (make-tls-config))
                   (cfg-noverify (make-tls-config))
                   (cert-pem (read-file-bytevector cert-path)))
              (tls-config-add-ca-file! cfg-file cert-path)
              (tls-config-add-ca-pem! cfg-pem cert-pem)
              (tls-config-verify-set! cfg-noverify #f)

              (dynamic-wind
                (lambda () (values))
                (lambda ()
                  ;; 2. Config API & default-tls-config (system CAs + recreate after free)
                  (test-equal "tls-config-api"
                    '(#t #t #t #t)
                    (let ((sys-cfg (make-tls-config))
                          (def1 (default-tls-config)))
                      (tls-config-load-system-ca! sys-cfg)
                      (tls-config-free! sys-cfg)
                      (tls-config-free! def1)
                      (let ((def2 (default-tls-config)))
                        (list (tls-config? cfg-file)
                              (tls-config? def2)
                              (not (eq? def1 def2))
                              #t))))

                  (parameterize ((current-http-proxy proxy-url) (current-http-tls-config cfg-file))
                    (test-equal "CONNECT uses origin-form after TLS handshake" "hello-https"
                      (utf8->string (http-response-body (http-get "https://localhost/hello"))))
                    (test-error "CONNECT verifies the target hostname"
                      (http-get "https://wrong.invalid/hello")))

                  ;; 3. Low-level tls-connect, tls-wrap-client, read/write/line/exact, timeout, metadata
                  (test-equal "tls-lowlevel-stream"
                    '(#t #t #t #t 2500 "HTTP/1.1 200 OK" "hello-https" #t)
                    (let* ((tcp (tcp-connect "127.0.0.1" https-port))
                           (s (tls-wrap-client tcp "localhost" cfg-pem)))
                      (dynamic-wind
                        (lambda () (values))
                        (lambda ()
                          (tls-timeout-set! s 2500)
                          (let ((to (tls-timeout s))
                                (verified (tls-peer-verified? s))
                                (proto (tls-protocol-version s))
                                (cipher (tls-cipher-suite s)))
                            (tls-write s "GET ")
                            (tls-write-all s "/hello HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n")
                            (let ((status-line (tls-read-line s)))
                              ;; Skip response headers until blank line.
                              (let skip ()
                                (let ((h (tls-read-line s)))
                                  (unless (or (eof-object? h) (string=? h ""))
                                    (skip))))
                              (let* ((part1 (tls-read-exact s 5))
                                     (part2 (tls-read s 64))
                                     (body (string-append (utf8->string part1)
                                                          (utf8->string part2))))
                                (list (tls-socket? s)
                                      verified
                                      (> (string-length proto) 0)
                                      (> (string-length cipher) 0)
                                      to
                                      status-line
                                      body
                                      (> (tls-open-session-count) 0))))))
                        (lambda () (tls-close s)))))

                  ;; 4. Certificate verification: untrusted CA rejected, wrong SNI rejected, verify=#f allowed
                  (test-equal "tls-verification-and-sni"
                    '(#t #t #t #f)
                    (let* ((untrusted-rejected
                             (guard (exn (else #t))
                               (let ((s (tls-connect "127.0.0.1" https-port cfg-untrusted)))
                                 (tls-close s)
                                 #f)))
                           (wrong-sni-rejected
                             (guard (exn (else #t))
                               (let ((tcp (tcp-connect "127.0.0.1" https-port)))
                                 (dynamic-wind
                                   (lambda () (values))
                                   (lambda ()
                                     (let ((s (tls-wrap-client tcp "wrong.example.invalid" cfg-file)))
                                       (tls-close s)
                                       #f))
                                   (lambda ()
                                     (guard (e (else #f)) (socket-close tcp)))))))
                           (noverify-res
                             (let ((s (tls-connect "127.0.0.1" https-port cfg-noverify)))
                               (dynamic-wind
                                 (lambda () (values))
                                 (lambda () (list (tls-socket? s) (tls-peer-verified? s)))
                                 (lambda () (tls-close s))))))
                      (list untrusted-rejected
                            wrong-sni-rejected
                            (car noverify-res)
                            (cadr noverify-res))))

                  ;; 5. HTTPS client in (npl http): GET, POST, chunked, downgrade redirect, concurrent vthreads
                  (test-equal "https-client-end-to-end"
                    '(200 "hello-https"
                      200 "echo:payload-123"
                      200 "chunked-https"
                      200 "auth=none;cookie=none"
                      ("0" "1" "2" "3" "4" "5"))
                    (parameterize ((current-http-tls-config cfg-file) (current-http-proxy #f))
                      (let* ((r-get (http-get (string-append https-base "/hello")))
                             (r-post (http-post (string-append https-base "/echo")
                                                "payload-123"))
                             (r-chunk (http-request "GET" (string-append https-base "/chunked")))
                             (r-down (http-get
                                       (string-append https-base "/downgrade")
                                       '(("Authorization" . "Bearer secret-token")
                                         ("Cookie" . "sid=topsecret"))))
                             (vts (let loop ((i 0) (acc '()))
                                    (if (= i 6)
                                        (reverse acc)
                                        (let ((vt (make-virtual-thread
                                                    (lambda ()
                                                      (let ((r (http-get
                                                                 (string-append
                                                                   https-base "/"
                                                                   (number->string i)))))
                                                        (utf8->string (http-response-body r)))))))
                                          (virtual-thread-start! vt)
                                          (loop (+ i 1) (cons vt acc))))))
                             (results (map virtual-thread-join! vts)))
                        (list (http-response-status r-get)
                              (utf8->string (http-response-body r-get))
                              (http-response-status r-post)
                              (utf8->string (http-response-body r-post))
                              (http-response-status r-chunk)
                              (utf8->string (http-response-body r-chunk))
                              (http-response-status r-down)
                              (utf8->string (http-response-body r-down))
                              results))))

                  ;; 5b. CodeRabbit regressions: TCP truncation without close_notify,
                  ;;     early-response POST cleanup, and thread-terminate! during handshake
                  (test-equal "tls-coderabbit-regressions"
                    '(#t 200 #t)
                    (let* ((trunc-rejected
                             (parameterize ((current-http-tls-config cfg-file) (current-http-proxy #f))
                               (guard (exn (else #t))
                                 (http-get (string-append https-base "/truncate"))
                                 #f)))
                           (early-status
                             (parameterize ((current-http-tls-config cfg-file) (current-http-proxy #f))
                               (let ((r (http-post (string-append https-base "/early-response")
                                                   (make-string 16384 #\x))))
                                 (http-response-status r))))
                           (cancel-ok
                             (let* ((silent-srv (tcp-listen "127.0.0.1" 0))
                                    (silent-port (tcp-local-port silent-srv)))
                               (dynamic-wind
                                 (lambda () (values))
                                 (lambda ()
                                   (let ((t (thread-start!
                                              (make-thread
                                                (lambda ()
                                                  (let ((s (tls-connect "127.0.0.1" silent-port cfg-file)))
                                                    (tls-close s)))))))
                                     (let ((peer (tcp-accept silent-srv)))
                                       (thread-sleep! 0.05)
                                       (thread-terminate! t)
                                       (guard (exn (else #f)) (thread-join! t))
                                       (guard (exn (else #f)) (socket-close peer))
                                       #t)))
                                 (lambda ()
                                   (guard (exn (else #f)) (tcp-close silent-srv)))))))
                      (list trunc-rejected early-status cancel-ok))))
                (lambda ()
                  ;; Shut down local HTTPS server cleanly and free configs.
                  (guard (exn (else #f))
                    (parameterize ((current-http-tls-config cfg-file) (current-http-proxy #f))
                      (http-get (string-append https-base "/__shutdown"))))
                  (guard (exn (else #f)) (thread-join! srv-thread))
                  (tls-config-free! cfg-file)
                  (tls-config-free! cfg-pem)
                  (tls-config-free! cfg-untrusted)
                  (tls-config-free! cfg-noverify))))))
        (lambda ()
          (guard (exn (else #f)) (http-server-stop http-srv))
          (for-each (lambda (f) (guard (exn (else #f)) (delete-file f)))
                    (list cert-path key-path port-path srv-script))
          (guard (exn (else #f)) (delete-directory tmp))))))

;; 6. Zero leaked TLS sessions after all tests & error paths
(test-equal "tls-zero-session-leaks"
  0
  (tls-open-session-count))

(test-end "npl-tls")
(finish-tests "npl-tls")
