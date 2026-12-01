; Shared hash functions imported by (npl hashtable) and (npl comparator)
; so both libraries share binding identity without a circular import.
; This is a layer-2 library: it uses (scheme base) and (scheme char), so it
; cannot live under (npl internal ...), which only depends on primitives.
(define-library (npl hash)
  (export hash string-hash string-ci-hash hash-by-identity hash-by-eqv)
  (import (scheme base) (scheme char)
          (only (npl internal primitive) npl_hash_value))
  (begin
    (define (bounded-hash value . bound)
      (if (pair? bound) (modulo value (car bound)) value))
    (define (hash object . bound)
      (apply bounded-hash (npl_hash_value 2 object) bound))
    (define (string-hash string . bound)
      (apply bounded-hash (npl_hash_value 3 string) bound))
    (define (string-ci-hash string . bound)
      (apply bounded-hash (npl_hash_value 3 (string-foldcase string)) bound))
    (define (hash-by-identity object . bound)
      (apply bounded-hash (npl_hash_value 0 object) bound))
    (define (hash-by-eqv object . bound)
      (apply bounded-hash (npl_hash_value 1 object) bound))))
