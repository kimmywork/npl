;; Unit tests for (npl uri) — RFC 3986 parsing, serialization, resolution, codec.
(import (scheme base)
        (npl test)
        (npl uri))

(test-begin "npl-uri")

(test-equal "parse-and-serialize-full-uri"
  '(#t "https" "user:pass" "example.com" 8443 "/a/b" "k=1&m=2" "sec"
    "https://user:pass@example.com:8443/a/b?k=1&m=2#sec")
  (let ((u (string->uri "HTTPS://user:pass@example.com:8443/a/b?k=1&m=2#sec")))
    (list (uri? u)
          (uri-scheme u)
          (uri-userinfo u)
          (uri-host u)
          (uri-port u)
          (uri-path u)
          (uri-query u)
          (uri-fragment u)
          (uri->string u))))

(test-equal "build-uri-and-ipv6"
  '("http://[::1]:8080/api" "http://example.com/x")
  (list (uri->string (string->uri "http://[::1]:8080/api"))
        (uri->string (build-uri "http" "example.com" "/x"))))

(test-equal "rfc3986-uri-resolve"
  '("http://a/b/c/g"
    "http://a/g"
    "http://a/b/g"
    "http://a/b/c/d;p?y"
    "http://a/b/c/d;p?q#s")
  (let ((base (string->uri "http://a/b/c/d;p?q")))
    (list (uri->string (uri-resolve base "g"))
          (uri->string (uri-resolve base "/g"))
          (uri->string (uri-resolve base "../g"))
          (uri->string (uri-resolve base "?y"))
          (uri->string (uri-resolve base "#s")))))

(test-equal "uri-encode-decode-utf8-and-query"
  '("hello%20%E4%B8%96%E7%95%8C" "hello 世界"
    (("a" . "1 2") ("b" . "世界"))
    "a=1+2&b=%E4%B8%96%E7%95%8C")
  (let* ((enc (uri-encode "hello 世界"))
         (dec (uri-decode enc))
         (al (uri-query->alist "a=1+2&b=%E4%B8%96%E7%95%8C"))
         (q (alist->uri-query al)))
    (list enc dec al q)))

(test-end "npl-uri")
(finish-tests "npl-uri")
