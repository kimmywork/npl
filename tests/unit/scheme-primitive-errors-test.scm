;; Unit tests for Scheme-level primitive error propagation in (scheme base)
;; (Issue #41 item 3): verifies that core R7RS data primitives validate
;; arguments and raise catchable R7RS error objects via Scheme/CPS raise,
;; preserving dynamic-wind cleanup across both nplc and npli.
(import (scheme base)
        (npl test))

(test-begin "scheme-primitive-errors")

(define (raises-arg-error? thunk)
  (guard (e ((error-object? e)
             (and (string? (error-object-message e))
                  (pair? (error-object-irritants e)))))
    (thunk)
    #f))

(test-group "pairs-vectors-bytevectors"
  (test-assert (raises-arg-error? (lambda () (car 42))))
  (test-assert (raises-arg-error? (lambda () (cdr '()))))
  (test-assert (raises-arg-error? (lambda () (set-car! 1 2))))
  (test-assert (raises-arg-error? (lambda () (set-cdr! "x" 2))))
  (test-assert (raises-arg-error? (lambda () (vector-length 99))))
  (test-assert (raises-arg-error? (lambda () (vector-ref 99 0))))
  (test-assert (raises-arg-error? (lambda () (vector-ref (vector 1 2) -1))))
  (test-assert (raises-arg-error? (lambda () (vector-ref (vector 1 2) 2))))
  (test-assert (raises-arg-error? (lambda () (vector-ref (vector 1 2) 'a))))
  (test-assert (raises-arg-error? (lambda () (vector-set! 99 0 1))))
  (test-assert (raises-arg-error? (lambda () (vector-set! (vector 1 2) 5 1))))
  (test-assert (raises-arg-error? (lambda () (list->vector '(1 . 2)))))
  (let ((cyc (list 1)))
    (set-cdr! cyc cyc)
    (test-assert (raises-arg-error? (lambda () (list->vector cyc)))))
  (test-assert (raises-arg-error? (lambda () (bytevector-length "abc"))))
  (test-assert (raises-arg-error? (lambda () (bytevector-u8-ref "abc" 0))))
  (test-assert (raises-arg-error? (lambda () (bytevector-u8-ref (bytevector 1 2) 2))))
  (test-assert (raises-arg-error? (lambda () (bytevector-u8-set! (bytevector 1 2) 0 256))))
  (test-assert (raises-arg-error? (lambda () (bytevector-u8-set! (bytevector 1 2) 0 -1))))
  (test-assert (raises-arg-error? (lambda () (bytevector-u8-set! (bytevector 1 2) 3 0)))))

(test-group "strings-chars-symbols"
  (test-assert (raises-arg-error? (lambda () (string-length 123))))
  (test-assert (raises-arg-error? (lambda () (string-ref 123 0))))
  (test-assert (raises-arg-error? (lambda () (string-ref "ab" 2))))
  (test-assert (raises-arg-error? (lambda () (string-ref "ab" -1))))
  (test-assert (raises-arg-error? (lambda () (string-set! (string-copy "ab") 0 65))))
  (test-assert (raises-arg-error? (lambda () (string-set! (string-copy "ab") 5 #\a))))
  (test-assert (raises-arg-error? (lambda () (substring 123 0 1))))
  (test-assert (raises-arg-error? (lambda () (substring "abc" 2 1))))
  (test-assert (raises-arg-error? (lambda () (substring "abc" 0 4))))
  (test-assert (raises-arg-error? (lambda () (char->integer 65))))
  (test-assert (raises-arg-error? (lambda () (integer->char -1))))
  (test-assert (raises-arg-error? (lambda () (integer->char #xD800))))
  (test-assert (raises-arg-error? (lambda () (integer->char #x110000))))
  (test-assert (raises-arg-error? (lambda () (symbol->string "abc"))))
  (test-assert (raises-arg-error? (lambda () (string->symbol 'abc)))))

(test-group "dynamic-wind-and-recovery"
  (let ((unwound #f))
    (let ((res (guard (e ((error-object? e) 'caught))
                 (dynamic-wind
                   (lambda () #f)
                   (lambda () (vector-ref (vector 10 20) 99))
                   (lambda () (set! unwound #t))))))
      (test-equal 'caught res)
      (test-equal #t unwound))))

(test-end "scheme-primitive-errors")
(finish-tests "scheme-primitive-errors")
