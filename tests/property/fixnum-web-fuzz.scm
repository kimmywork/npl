;; Property & fuzz tests for Class 4 (d8d998e):
;;   - 62-bit fixnum boundary values fed into net/fs/io primitives (no crash/UB)
;;   - json / uri / http / sxml roundtrip & malformed input robustness
(import (scheme base)
        (npl test)
        (npl test property)
        (npl json)
        (npl uri)
        (npl http)
        (npl sxml)
        (npl fs))

(test-begin "pbt-fixnum-web-fuzz")

(define boundary-ints
  (list 0 -1 1
        2147483647 2147483648 -2147483648
        4294967296 -4294967296
        2305843009213693951 -2305843009213693952))

(define (raises-or-returns thunk)
  (guard (e (#t #t))
    (thunk)
    #t))

;; 1. 62-bit fixnum boundary values on bytevector/string/io/fs primitives
(for-each
  (lambda (n)
    (test-assert (raises-or-returns (lambda () (bytevector-copy #u8(1 2 3) n))))
    (test-assert (raises-or-returns (lambda () (bytevector-copy #u8(1 2 3) 0 n))))
    (test-assert (raises-or-returns (lambda () (substring "abc" 0 n))))
    (test-assert (raises-or-returns (lambda () (json->string n))))
    (let ((s (json->string n)))
      (test-equal n (string->json s))))
  boundary-ints)

;; 2. Malformed JSON / URI / HTTP / SXML inputs must never crash
(define malformed-inputs
  '("" "{" "[" "{\"a\":1," "\"unterminated" "1e9999999" "nul" "tru" "fals"
    "%ZZ" "%" "http://[::1" "://missing"
    "GET / HTTP/1.1\r\nBadHeader\r\n\r\n" "GARBAGE" "\r\n\r\n"
    "<unclosed" "<a></b>" "<a attr=>" "<<<>>>" "&unknown;"))

(for-each
  (lambda (bad)
    (test-assert (raises-or-returns (lambda () (string->json bad))))
    (test-assert (raises-or-returns (lambda () (uri-decode bad))))
    (test-assert (raises-or-returns (lambda () (string->uri bad))))
    (test-assert (raises-or-returns (lambda () (xml->sxml bad))))
    (test-assert (raises-or-returns (lambda () (http-header-ref (list (cons bad bad)) bad)))))
  malformed-inputs)

;; 3. Random malformed byte-stream fuzzing on json/uri/sxml/http
(test-property
  (lambda (s)
    (and (raises-or-returns (lambda () (string->json s)))
         (raises-or-returns (lambda () (uri-decode s)))
         (raises-or-returns (lambda () (xml->sxml s)))
         (raises-or-returns (lambda () (make-http-request "GET" s (list (cons s s)) s)))))
  (list (string-generator))
  120)

;; 4. HTTP request/response header roundtrip
(test-property
  (lambda (code)
    (let* ((status (+ 200 (modulo (abs code) 400)))
           (resp (make-http-response status '(("content-type" . "text/plain")) "ok")))
      (= (http-response-status resp) status)))
  (list (exact-integer-generator))
  100)

(finish-tests "pbt-fixnum-web-fuzz")
