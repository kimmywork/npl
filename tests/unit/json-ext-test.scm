(import (scheme base)
        (npl decimal)
        (npl json)
        (npl test))

(test-begin "npl-json-ext")

(test-group "exact-and-raw-numbers"
  ;; Default 'inexact unchanged
  (test-assert (inexact? (string->json "0.1")))
  ;; 'exact mode: 0.1 + 0.2 == 0.3 as exact decimal, >2^53 integer stays exact
  (parameterize ((json-number-type 'exact))
    (let ((a (string->json "0.1"))
          (b (string->json "0.2"))
          (big (string->json "9007199254740993")))
      (test-assert (decimal? a))
      (test-assert (decimal=? (decimal-add a b) (string->decimal "0.3")))
      (test-assert (exact-integer? big))
      (test-equal 9007199254740993 big)
      (test-equal "9007199254740993" (json->string big))
      (test-equal "0.10" (json->string (string->json "0.10")))))
  ;; 'raw mode: preserves exact lexical representation
  (parameterize ((json-number-type 'raw))
    (let ((rn (string->json "1.2300e+2")))
      (test-assert (json-raw-number? rn))
      (test-equal "1.2300e+2" (json-raw-number-string rn))
      (test-equal "123.00" (decimal->string (json-raw-number->decimal rn)))
      (test-equal "1.2300e+2" (json->string rn)))))

(test-group "rfc8785-jcs-canonicalization"
  ;; Key sorting (including UTF-16 code unit ordering: U+E000 vs U+1D11E surrogate 0xD834)
  ;; In UTF-16: 0xD834 (U+1D11E) < 0xE000 (U+E000)!
  (let ((obj (list (cons "\xe000;" 1)
                   (cons "\x1d11e;" 2)
                   (cons "b" 3)
                   (cons "a" 4))))
    (test-equal "{\"a\":4,\"b\":3,\"\x1d11e;\":2,\"\xe000;\":1}"
                (json-canonicalize obj)))
  ;; Nested object, array, control char escaping, -0.0 -> 0
  (let ((obj (list (cons 'z (vector -0.0 1.0 #t #f 'null))
                   (cons 'a "hi\n\t\x0001;\"\\"))))
    (test-equal "{\"a\":\"hi\\n\\t\\u0001\\\"\\\\\",\"z\":[0,1,true,false,null]}"
                (json->canonical-string obj)))
  ;; Non-finite numbers rejected
  (test-error (json-canonicalize (/ 1.0 0.0)))
  (test-error (json-canonicalize (/ 0.0 0.0))))

(test-group "rfc6901-json-pointer"
  ;; RFC 6901 §5 document example
  (let ((doc (string->json "{\"foo\":[\"bar\",\"baz\"],\"\":0,\"a/b\":1,\"c%d\":2,\"e^f\":3,\"g|h\":4,\"i\\\\j\":5,\"k\\\"l\":6,\" \":7,\"m~n\":8}")))
    (test-equal '() (json-pointer-parse ""))
    (test-equal '("") (json-pointer-parse "/"))
    (test-equal '("a/b") (json-pointer-parse "/a~1b"))
    (test-equal '("m~n") (json-pointer-parse "/m~0n"))
    (test-equal "/a~1b/m~0n" (json-pointer-format '("a/b" "m~n")))
    (test-equal doc (json-pointer-get doc ""))
    (test-equal '#("bar" "baz") (json-pointer-get doc "/foo"))
    (test-equal "bar" (json-pointer-get doc "/foo/0"))
    (test-equal 0 (json-pointer-get doc "/"))
    (test-equal 1 (json-pointer-get doc "/a~1b"))
    (test-equal 7 (json-pointer-get doc "/ "))
    (test-equal 8 (json-pointer-get doc "/m~0n"))
    (test-equal 'miss (json-pointer-get doc "/foo/99" 'miss))
    (test-equal 'miss (json-pointer-get doc "/foo/-" 'miss))
    (test-equal 'miss (json-pointer-get doc "/foo/01" 'miss))
    ;; Missing without default raises json-pointer-error?
    (let ((caught #f))
      (guard (e ((json-pointer-error? e) (set! caught #t)))
        (json-pointer-get doc "/nope"))
      (test-equal #t caught))
    ;; Invalid pointer syntax rejected
    (test-error (json-pointer-parse "no-leading-slash"))
    (test-error (json-pointer-parse "/bad~2escape"))))

(test-end "npl-json-ext")
(finish-tests "npl-json-ext")
