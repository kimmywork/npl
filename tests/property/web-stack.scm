;; Property-based tests for (npl uri), (npl json), (npl sxml), and (npl fs).
(import (scheme base)
        (npl test)
        (npl test property)
        (npl uri)
        (npl json)
        (npl sxml)
        (npl fs))

(test-begin "pbt-web-stack")

;; 1. URI percent-encoding roundtrip on arbitrary strings
(test-property
  (lambda (s) (string=? (uri-decode (uri-encode s)) s))
  (list (string-generator))
  150)

;; 2. URI query alist roundtrip
(test-property
  (lambda (k v)
    (let ((al (list (cons k v))))
      (equal? (uri-query->alist (alist->uri-query al)) al)))
  (list (string-generator) (string-generator))
  100)

;; 3. JSON integer, boolean, and string roundtrips
(test-property
  (lambda (n) (= (string->json (json->string n)) n))
  (list (exact-integer-generator))
  150)

(test-property
  (lambda (b) (eq? (string->json (json->string b)) b))
  (list (boolean-generator))
  50)

(test-property
  (lambda (s) (string=? (string->json (json->string s)) s))
  (list (string-generator))
  150)

;; 4. JSON nested object + vector roundtrip
(test-property
  (lambda (n s b)
    (let ((obj (list (cons 'num n)
                     (cons 'str s)
                     (cons 'flag b)
                     (cons 'vec (vector n s b)))))
      (equal? (string->json (json->string obj)) obj)))
  (list (exact-integer-generator) (string-generator) (boolean-generator))
  100)

;; 5. SXML text serialization + parse roundtrip
(test-property
  (lambda (s)
    (let* ((doc `(*TOP* (node ,s)))
           (parsed (xml->sxml (sxml->string doc))))
      (string=? (sxml-text parsed) s)))
  (list (string-generator))
  100)

;; 6. path-normalize idempotency
(test-property
  (lambda (a b)
    (let* ((p (path-join a ".." b "."))
           (n1 (path-normalize p))
           (n2 (path-normalize n1)))
      (string=? n1 n2)))
  (list (string-generator) (string-generator))
  100)

(finish-tests "pbt-web-stack")
