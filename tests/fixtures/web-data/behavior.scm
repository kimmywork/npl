;; Differential expect fixture for (npl uri), (npl json), (npl sxml),
;; (npl fs) paths, and (npl http) across native (nplc) and REPL (npli).
(define (report name value) (write (list name value)) (newline))

;; URI
(let ((u (string->uri "https://example.com:8443/a/b?k=1&m=hello+world#s")))
  (report 'uri (list (uri-scheme u) (uri-host u) (uri-port u)
                     (uri-query->alist (uri-query u))
                     (uri->string (uri-resolve u "../c")))))

;; JSON
(let* ((obj (string->json "{\"k\":\"v\",\"nums\":[1,2,3],\"ok\":true,\"nil\":null}"))
       (round (string->json (json->string obj))))
  (report 'json round))

;; SXML
(let* ((doc (xml->sxml "<root id=\"7\"><item>A &amp; B</item><item>C</item></root>"))
       (root (car (sxml-children doc))))
  (report 'sxml (list (sxml-tag root)
                      (sxml-attr root 'id)
                      (map sxml-text (sxml-find-all doc 'item))
                      (sxml->string '(*TOP* (p (@ (a "1")) "hi <3"))))))

;; FS paths
(report 'fs-paths (list (path-join "a" "b" "c.txt")
                        (path-dirname "a/b/c.txt")
                        (path-basename "a/b/c.txt")
                        (path-extension "a/b/c.txt")
                        (path-normalize "a/b/../c")))

;; HTTP client + virtual-thread server roundtrip
(let* ((srv (http-server-start
              "127.0.0.1" 0
              (lambda (req)
                (make-http-response
                  200
                  '(("Content-Type" . "application/json"))
                  (json->string `((method . ,(http-request-method req))
                                  (path . ,(http-request-uri req))))))))
       (url (string-append "http://127.0.0.1:"
                           (number->string (http-server-port srv))
                           "/hello")))
  (dynamic-wind
    (lambda () (values))
    (lambda ()
      (parameterize ((current-http-proxy #f))
        (let ((resp (http-get url)))
          (report 'http (list (http-response-status resp)
                              (string->json (utf8->string (http-response-body resp))))))))
    (lambda () (http-server-stop srv))))
