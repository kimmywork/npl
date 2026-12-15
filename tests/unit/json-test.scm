;; Unit tests for (npl json) and (srfi 180).
(import (scheme base)
        (npl test)
        (npl json)
        (prefix (srfi 180) s180:))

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
  '(("k" . none) #t #t)
  (parameterize ((json-object-key-type 'string)
                 (json-null 'none))
    (list (car (string->json "{\"k\":null}"))
          (= (json-nesting-depth-limit) +inf.0)
          (= (json-number-of-character-limit) +inf.0))))

(test-equal "json-null-predicate"
  '(#t #f #f #t)
  (list (json-null? 'null)
        (json-null? #f)
        (json-null? '())
        (s180:json-null? 'null)))

(test-equal "json-read-write-ports"
  #(10 20 30)
  (let ((out (open-output-string)))
    (json-write #(10 20 30) out)
    (json-read (open-input-string (get-output-string out)))))

(test-equal "json-read-from-char-generator"
  '((a . #(1 #t null)))
  (let* ((s "{\"a\":[1,true,null]}")
         (i 0)
         (n (string-length s))
         (cgen (lambda ()
                 (if (< i n)
                     (let ((ch (string-ref s i)))
                       (set! i (+ i 1))
                       ch)
                     (eof-object)))))
    (s180:json-read cgen)))

(test-equal "json-write-to-accumulator"
  "{\"x\":42,\"y\":[true,null]}"
  (let ((chunks '()))
    (s180:json-write
      '((x . 42) (y . #(#t null)))
      (lambda (x)
        (set! chunks (cons (if (char? x) (string x) x) chunks))))
    (apply string-append (reverse chunks))))

(test-equal "json-accumulator-streaming"
  "{\"items\":[1,\"two\",null,{}]}"
  (let* ((out (open-output-string))
         (acc (s180:json-accumulator out)))
    (acc 'object-start)
    (acc "items")
    (acc 'array-start)
    (acc 1)
    (acc "two")
    (acc 'null)
    (acc 'object-start)
    (acc 'object-end)
    (acc 'array-end)
    (acc 'object-end)
    (acc (eof-object))
    (get-output-string out)))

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
      #f)
    (guard (exn ((json-error? exn) #t) (else #f))
      (parameterize ((json-number-of-character-limit 5))
        (string->json "[1,2,3,4]"))
      #f)
    ;; json-accumulator protocol error: non-string object key
    (guard (exn ((s180:json-error? exn) #t) (else #f))
      (let ((acc (s180:json-accumulator (open-output-string))))
        (acc 'object-start)
        (acc 123))
      #f)
    ;; json-write validates before emitting output
    (let ((out (open-output-string)))
      (and (guard (exn ((json-error? exn) #t) (else #f))
             (json-write (vector 1 +nan.0) out)
             #f)
           (string=? (get-output-string out) "")))))


(test-equal "json-generator-lookahead-persists"
  (list 1 #(2) (eof-object))
  (let* ((text-ref "1[2]") (i 0) (n (string-length text-ref))
         (g (lambda ()
              (if (< i n)
                  (let ((c (string-ref text-ref i)))
                    (set! i (+ i 1))
                    c)
                  (eof-object)))))
    (list (json-read g) (json-read g) (json-read g))))

(test-equal "json-exponent-leading-zeros"
  10.0
  (string->json "1e00001"))

(test-assert "json-write-rejects-exact-rational-before-output"
  (let ((out (open-output-string)))
    (and (guard (exn ((json-error? exn) #t) (else #f))
           (json-write (vector 1 (/ (expt 10 400) 3)) out)
           #f)
         (string=? (get-output-string out) ""))))

(test-equal "json-accumulator-custom-eof-result"
  "[1]"
  (let* ((pieces '())
        (acc (json-accumulator
               (lambda (chunk)
                 (if (eof-object? chunk)
                     (apply string-append (reverse pieces))
                     (begin
                       (set! pieces
                             (cons (if (char? chunk) (string chunk) chunk)
                                   pieces))
                       #f))))))
    (acc 'array-start)
    (acc 1)
    (acc 'array-end)
    (acc (eof-object))))

(test-assert "json-accumulator-depth-limit"
  (guard (exn ((json-error? exn) #t) (else #f))
    (parameterize ((json-nesting-depth-limit 2))
      (let ((acc (json-accumulator (open-output-string))))
        (acc 'array-start)
        (acc 'array-start)
        (acc 'array-start)))
    #f))

(test-end "npl-json")
(finish-tests "npl-json")
