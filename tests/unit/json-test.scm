;; Unit tests for (npl json) and (srfi 180).
(import (scheme base)
        (npl test)
        (npl json))

(test-begin "npl-json")

(test-equal "roundtrip-complex-json"
  '((name . "NPL") (ver . 1) (ok . #t) (no . #f) (empty . null)
    (arr . #(1 2.5 "hi\n\"\\")))
  (let* ((src "{\"name\":\"NPL\",\"ver\":1,\"ok\":true,\"no\":false,\"empty\":null,\"arr\":[1,2.5,\"hi\\n\\\"\\\\\"]}")
         (val (string->json src))
         (out (json->string val)))
    (string->json out)))

(test-equal "utf16-surrogate-pair-and-escapes"
  "A😀中"
  (string->json "\"A\\uD83D\\uDE00\\u4E2D\""))

(test-equal "json-parameters"
  '(("k" . none) 1000 #f)
  (parameterize ((json-object-key-type 'string)
                 (json-null 'none))
    (list (car (string->json "{\"k\":null}"))
          (json-nesting-depth-limit)
          (json-number-of-character-limit))))

(test-equal "json-read-write-ports"
  #(10 20 30)
  (let ((out (open-output-string)))
    (json-write #(10 20 30) out)
    (json-read (open-input-string (get-output-string out)))))

(test-equal "json-generator-and-fold"
  '((array-start 1 2 array-end) 6)
  (let* ((gen (json-generator (open-input-string "[1, 2]")))
         (toks (let loop ((acc '()))
                 (let ((t (gen)))
                   (if (eof-object? t) (reverse acc) (loop (cons t acc))))))
         (sum (json-fold
                (lambda (v seed) (if (number? v) (+ v seed) seed))
                (lambda (seed) seed)
                (lambda (seed) seed)
                (lambda (seed) seed)
                (lambda (seed) seed)
                0
                (open-input-string "[1, 2, 3]"))))
    (list toks sum)))

(test-equal "json-lines-and-sequence"
  '((1 2) (3 4))
  (let* ((lgen (json-lines-read (open-input-string "1\n2\n")))
         (l1 (lgen)) (l2 (lgen))
         (sgen (json-sequence-read
                 (open-input-string (string-append (string (integer->char 30)) "3\n"
                                                   (string (integer->char 30)) "4\n"))))
         (s1 (sgen)) (s2 (sgen)))
    (list (list l1 l2) (list s1 s2))))

(test-assert "json-error-handling"
  (and
    (guard (exn ((json-error? exn) (string? (json-error-reason exn)))
                (else #f))
      (string->json "01")
      #f)
    (guard (exn ((json-error? exn) #t) (else #f))
      (parameterize ((json-nesting-depth-limit 2))
        (string->json "[[[1]]]"))
      #f)))

(test-end "npl-json")
(finish-tests "npl-json")
