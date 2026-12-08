; Shared test-framework core.  Keep this file dependent only on bindings the
; compiler exposes in its default environment: historical suites include it
; without imports, and partial-import suites include it too.

(define TEST-RUNNER-ACTIVE #f)
(define TEST-NAME "test")
(define TEST-TOTAL 0)
(define TEST-PASS 0)
(define TEST-FAIL 0)
(define TEST-SKIP 0)
(define TEST-XFAIL 0)
(define TEST-EXPECT 0)
(define TEST-SKIP-NEXT 0)

(define (ensure-runner)
  (set! TEST-RUNNER-ACTIVE #t)
  #t)

(define (test-runner? value)
  (if (eq? value 'test-runner) #t #f))

(define (test-runner-current)
  (if TEST-RUNNER-ACTIVE 'test-runner #f))

(define (test-runner-factory)
  'test-runner)

(define (test-runner-simple) 'test-runner)
(define (test-runner-null) 'test-runner)

(define (test-runner-reset runner)
  (set! TEST-TOTAL 0)
  (set! TEST-PASS 0)
  (set! TEST-FAIL 0)
  (set! TEST-SKIP 0)
  (set! TEST-XFAIL 0)
  runner)

(define (test-runner-pass-count . rest) TEST-PASS)
(define (test-runner-fail-count . rest) TEST-FAIL)
(define (test-runner-skip-count . rest) TEST-SKIP)
(define (test-runner-xfail-count . rest) TEST-XFAIL)
(define (test-runner-total-count . rest) TEST-TOTAL)
(define (test-runner-result . rest) '())

(define (test-record! name passed . rest)
  (ensure-runner)
  (set! TEST-TOTAL (+ TEST-TOTAL 1))
  (if (= TEST-SKIP-NEXT 0)
      (if (= TEST-EXPECT 0)
          (if passed
              (set! TEST-PASS (+ TEST-PASS 1))
              (begin
                (set! TEST-FAIL (+ TEST-FAIL 1))
                (display "FAIL ")
                (display name)
                (if (null? rest)
                    #f
                    (begin
                      (display ": ")
                      (display (car rest))))
                (newline)))
          (begin
            (set! TEST-EXPECT (- TEST-EXPECT 1))
            (set! TEST-XFAIL (+ TEST-XFAIL 1))
            (if passed
                (begin
                  (set! TEST-FAIL (+ TEST-FAIL 1))
                  (display "FAIL ")
                  (display name)
                  (display ": expected failure, got pass")
                  (newline))
                (set! TEST-PASS (+ TEST-PASS 1)))))
      (begin
        (set! TEST-SKIP-NEXT (- TEST-SKIP-NEXT 1))
        (set! TEST-SKIP (+ TEST-SKIP 1))
        (display "SKIP ")
        (display name)
        (newline))))

(define (test-record-skip! name)
  (ensure-runner)
  (set! TEST-TOTAL (+ TEST-TOTAL 1))
  (set! TEST-SKIP (+ TEST-SKIP 1))
  (display "SKIP ")
  (display name)
  (newline))

(define (test-expect-fail! count)
  (set! TEST-EXPECT (+ TEST-EXPECT count))
  count)

(define (test-skip! count)
  (set! TEST-SKIP-NEXT (+ TEST-SKIP-NEXT count))
  count)

(define (%test-begin name)
  (ensure-runner)
  (set! TEST-NAME name)
  #t)

(define (%test-end name)
  (if name (set! TEST-NAME name))
  #t)

(define (test-skip-pending? name)
  (if (> TEST-SKIP-NEXT 0)
      (begin
        (ensure-runner)
        (set! TEST-TOTAL (+ TEST-TOTAL 1))
        (set! TEST-SKIP-NEXT (- TEST-SKIP-NEXT 1))
        (set! TEST-SKIP (+ TEST-SKIP 1))
        (display "SKIP ")
        (display name)
        (newline)
        #t)
      #f))

(define (%test-assert name thunk)
  (if (not (test-skip-pending? name))
      (guard (condition
              (#t (test-record! name #f "raised an exception")))
        (test-record! name (if (thunk) #t #f) ""))))

; Structural equality for test-equal.  Importless suites include this file in
; the compiler's default environment, where equal? is a (scheme base) binding
; rather than a builtin, so the comparison must be implemented here.  A pair or
; vector already compared on both sides is treated as equal, which keeps
; shared and cyclic datums from looping.
(define (test-value-equal? actual expected)
  (let ((seen '()))
    (letrec
        ((seen-pair?
          (lambda (left right entries)
            (if (null? entries)
                #f
                (if (if (eq? left (car (car entries)))
                        (eq? right (cdr (car entries)))
                        #f)
                    #t
                    (seen-pair? left right (cdr entries))))))
         (walk
          (lambda (left right)
            (cond
              ((eqv? left right) #t)
              ((pair? left)
               (if (pair? right)
                   (if (seen-pair? left right seen)
                       #t
                       (begin
                         (set! seen (cons (cons left right) seen))
                         (if (walk (car left) (car right))
                             (walk (cdr left) (cdr right))
                             #f)))
                   #f))
              ((vector? left)
               (if (if (vector? right)
                       (= (vector-length left) (vector-length right))
                       #f)
                   (if (seen-pair? left right seen)
                       #t
                       (begin
                         (set! seen (cons (cons left right) seen))
                         (let loop ((index 0))
                           (if (= index (vector-length left))
                               #t
                               (if (walk (vector-ref left index)
                                         (vector-ref right index))
                                   (loop (+ index 1))
                                   #f)))))
                   #f))
              ((string? left)
               (if (string? right) (string=? left right) #f))
              ((bytevector? left)
               (if (if (bytevector? right)
                       (= (bytevector-length left) (bytevector-length right))
                       #f)
                   (let loop ((index 0))
                     (if (= index (bytevector-length left))
                         #t
                         (if (= (bytevector-u8-ref left index)
                                (bytevector-u8-ref right index))
                             (loop (+ index 1))
                             #f)))
                   #f))
              (else #f)))))
      (walk actual expected))))

(define (%test-equal name thunk expected)
  (if (not (test-skip-pending? name))
      (guard (condition
              (#t (test-record! name #f "raised an exception")))
        (test-record! name (test-value-equal? (thunk) expected) "values differ"))))

(define (%test-eqv name thunk expected)
  (if (not (test-skip-pending? name))
      (guard (condition
              (#t (test-record! name #f "raised an exception")))
        (test-record! name (eqv? (thunk) expected) "values differ"))))

(define (%test-eq name thunk expected)
  (if (not (test-skip-pending? name))
      (guard (condition
              (#t (test-record! name #f "raised an exception")))
        (test-record! name (eq? (thunk) expected) "values differ"))))

(define (%test-inexact name thunk expected)
  (if (not (test-skip-pending? name))
      (guard (condition
              (#t (test-record! name #f "raised an exception")))
        (test-record! name (= (thunk) expected) "values differ"))))

(define (%test-error name error-type thunk)
  (if (not (test-skip-pending? name))
      (if (not error-type)
          (test-record! name #f "invalid error-type")
          (guard (condition
                  (#t (if (eq? error-type #t)
                          (test-record! name #t "")
                          (if (error-type condition)
                              (test-record! name #t "")
                              (test-record! name #f "raised unexpected error type")))))
            (thunk)
            (test-record! name #f "expected an error")))))

(define (%test-group name thunk)
  (let ((saved-name TEST-NAME)
        (saved-total TEST-TOTAL)
        (saved-pass TEST-PASS)
        (saved-fail TEST-FAIL)
        (saved-skip TEST-SKIP)
        (saved-xfail TEST-XFAIL)
        (saved-expect TEST-EXPECT)
        (saved-skip-next TEST-SKIP-NEXT))
    (set! TEST-NAME name)
    (set! TEST-TOTAL 0)
    (set! TEST-PASS 0)
    (set! TEST-FAIL 0)
    (set! TEST-SKIP 0)
    (set! TEST-XFAIL 0)
    (guard (condition
            (#t (test-record! name #f "raised an exception")))
      (thunk))
    (set! TEST-TOTAL (+ saved-total TEST-TOTAL))
    (set! TEST-PASS (+ saved-pass TEST-PASS))
    (set! TEST-FAIL (+ saved-fail TEST-FAIL))
    (set! TEST-SKIP (+ saved-skip TEST-SKIP))
    (set! TEST-XFAIL (+ saved-xfail TEST-XFAIL))
    (set! TEST-EXPECT saved-expect)
    (set! TEST-SKIP-NEXT saved-skip-next)
    (set! TEST-NAME saved-name)
    #t))

(define (finish-tests name)
  (set! TEST-NAME name)
  (if (= TEST-FAIL 0)
      (begin
        (display "PASS ")
        (display name)
        (display " ")
        (display TEST-TOTAL)
        (newline)
        (exit 0))
      (begin
        (display "FAILED ")
        (display name)
        (display " ")
        (display TEST-FAIL)
        (display "/")
        (display TEST-TOTAL)
        (newline)
        (exit 1))))

(define-syntax test-begin
  (syntax-rules ()
    ((_) (%test-begin "test"))
    ((_ name) (%test-begin name))))

(define-syntax test-end
  (syntax-rules ()
    ((_) (%test-end #f))
    ((_ name) (%test-end name))))

(define-syntax test-assert
  (syntax-rules ()
    ((_ expr) (%test-assert 'expr (lambda () expr)))
    ((_ name expr) (%test-assert name (lambda () expr)))))

(define-syntax test-equal
  (syntax-rules (lambda)
    ((_ name (lambda formals body ...) expected)
     (%test-equal name (lambda formals body ...) expected))
    ((_ expected expr) (%test-equal 'test-equal (lambda () expr) expected))
    ((_ name expected expr) (%test-equal name (lambda () expr) expected))))

(define-syntax test-eqv
  (syntax-rules (lambda)
    ((_ name (lambda formals body ...) expected)
     (%test-eqv name (lambda formals body ...) expected))
    ((_ expected expr) (%test-eqv 'test-eqv (lambda () expr) expected))
    ((_ name expected expr) (%test-eqv name (lambda () expr) expected))))

(define-syntax test-eq
  (syntax-rules (lambda)
    ((_ name (lambda formals body ...) expected)
     (%test-eq name (lambda formals body ...) expected))
    ((_ expected expr) (%test-eq 'test-eq (lambda () expr) expected))
    ((_ name expected expr) (%test-eq name (lambda () expr) expected))))

(define-syntax test-inexact
  (syntax-rules (lambda)
    ((_ name (lambda formals body ...) expected)
     (%test-inexact name (lambda formals body ...) expected))
    ((_ expected expr)
     (%test-inexact 'test-inexact (lambda () expr) expected))
    ((_ name expected expr)
     (%test-inexact name (lambda () expr) expected))))

(define-syntax test-identity
  (syntax-rules ()
    ((_ name thunk expected) (%test-eq name thunk expected))))

(define-syntax test-error
  (syntax-rules ()
    ((_ expr) (%test-error 'test-error #t (lambda () expr)))
    ((_ name expr) (%test-error name #t (lambda () expr)))
    ((_ name error-type expr) (%test-error name error-type (lambda () expr)))))

(define-syntax test-expect-fail
  (syntax-rules ()
    ((_ count) (test-expect-fail! count))))

(define-syntax test-skip
  (syntax-rules ()
    ((_ count) (test-skip! count))))

(define-syntax test-group
  (syntax-rules ()
    ((_ name body ...) (%test-group name (lambda () body ...)))))

(define-syntax test-group-with-cleanup
  (syntax-rules ()
    ((_ name body ... cleanup)
     (%test-group name
       (lambda ()
         (dynamic-wind
           (lambda () #f)
           (lambda () body ...)
           (lambda () cleanup)))))))

; ---- Shared condition helpers -------------------------------------------
; These were redefined privately in ~26 suites. Prefer `test-error` for a
; plain "this must raise" assertion; use these only when the condition itself
; has to be inspected, or when a raise-predicate is composed into a value
; (for example into a differential fixture's reported output).

; #t when the thunk raises, #f when it returns normally.
(define (test-raises? thunk)
  (guard (condition (#t #t))
    (thunk)
    #f))

; The raised condition, or #f when the thunk returns normally.
(define (test-caught thunk)
  (guard (condition (#t condition))
    (thunk)
    #f))
; NOTE: a message/irritants extractor is deliberately NOT defined here.
; error-object? is not bound in the importless default environment that the
; historical (include "framework.scm") suites compile in, so core.scm may only
; rely on `guard`. Suites that need to inspect an error object import
; (scheme base) and keep a local helper.
