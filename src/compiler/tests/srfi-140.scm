(import (except (scheme base)
                string string-append substring list->string vector->string
                string-map utf8->string)
        (scheme write)
        (scheme process-context)
        (npl string immutable)
        (prefix (srfi 140) s140:))

(include "framework.scm")

(define (main)
  (define immutable (string-append "ab" "cd"))
  (define mutable (string-copy immutable))
  (test-identity "literal is an istring"
                 (lambda () (istring? "literal"))
                 #t)
  (test-identity "string-append returns an istring"
                 (lambda () (istring? immutable))
                 #t)
  (test-identity "string-copy returns a mutable string"
                 (lambda () (istring? mutable))
                 #f)
  (test-identity "substring returns an istring"
                 (lambda () (istring? (substring immutable 1 3)))
                 #t)
  (test-identity "mutating an istring is an error"
                 (lambda ()
                   (guard (e (#t #t))
                     (string-set! immutable 0 #\x)
                     #f))
                 #t)
  (test-equal "string-append"
               (lambda () immutable)
               "abcd")
  (test-equal "substring"
               (lambda () (substring immutable 1 3))
               "bc")
  (test-equal "string-upcase"
               (lambda () (string-upcase "abC"))
               "ABC")
  (test-equal "string-map accepts string results"
               (lambda () (string-map (lambda (c) "xy") "ab"))
               "xyxy")
  (test-equal "string-map-index accepts string results"
               (lambda () (string-map-index (lambda (i) "xy") "ab"))
               "xyxy")
  (test-equal "string-skip"
              (lambda () (string-skip "aaab" (lambda (c) (char=? c #\a))))
              3)
  (test-equal "string-skip-right"
              (lambda () (string-skip-right "baaa" (lambda (c) (char=? c #\a))))
              0)
  (test-equal "utf16 little-endian BOM"
               (lambda () (utf16->string #u8(255 254 65 0)))
               "A")
  (test-equal "utf16 supplementary character"
               (lambda ()
                 (utf16->string
                  (string->utf16 (string (integer->char #x1F600)))))
               (string (integer->char #x1F600)))
  (test-equal "string-foldcase"
               (lambda () (string-foldcase "AbC"))
               "abc")
  (test-identity "string-split returns istrings"
                 (lambda ()
                   (let loop ((items (string-split "a,b" #\,)))
                     (or (null? items)
                         (and (istring? (car items)) (loop (cdr items))))))
                 #t)
  (test-equal "string-repeat"
               (lambda () (string-repeat "ab" 3))
               "ababab")
  (test-equal "string-map-index"
               (lambda ()
                 (string-map-index
                  (lambda (i) (integer->char (+ 97 i))) "xyz"))
               "abc")
  (test-identity "utf8 round trip"
                 (lambda ()
                   (equal? (utf8->string (string->utf8 "héllo")) "héllo"))
                 #t)
  (test-equal "utf16 round trip"
               (lambda () (utf16->string (string->utf16 "héllo")))
               "héllo")
  (test-equal "utf16be round trip"
               (lambda () (utf16be->string (string->utf16be "héllo")))
               "héllo")
  (test-equal "utf16le round trip"
               (lambda () (utf16le->string (string->utf16le "héllo")))
               "héllo")
  (test-identity "utf16 result is an istring"
                 (lambda () (istring? (utf16->string (string->utf16 "ab"))))
                 #t)
  (test-equal "srfi 140 alias"
               (lambda () (s140:string-append "a" "b"))
               "ab")
  (finish-tests "srfi-140"))
(main)
