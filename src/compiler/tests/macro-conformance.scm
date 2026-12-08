(import (scheme base)
        (scheme write)
        (scheme process-context))

(include "framework.scm")

; M1: a macro that expands to one define must introduce a body binding.
(define-syntax define-one
  (syntax-rules ()
    ((_ name value) (define name value))))
(define-syntax define-procedure
  (syntax-rules ()
    ((_ name) (define (name) 'inner))))

; M2: a depth-0 pattern variable may occur in a repeated template.
(define-syntax map-call
  (syntax-rules ()
    ((_ function (item ...)) (list (function item) ...))))
(define-syntax quote-with
  (syntax-rules ()
    ((_ tag (item ...)) '((tag item) ...))))

; M4: template-introduced top-level definitions are renamed per expansion.
(define-syntax define-getter
  (syntax-rules ()
    ((_ name value)
     (begin
       (define hidden value)
       (define (name) hidden)))))

; M5: a macro defined later in a body is visible in an earlier lambda body.
(define (later-internal-macro)
  (define (get) (answer))
  (define-syntax answer
    (syntax-rules ()
      ((_) 42)))
  (get))

; A (begin (define-syntax ...)) is a body prefix, not an expression: its
; macro must be installed before earlier procedure definitions are expanded.
(define (begin-wrapped-internal-macro)
  (define (get) (answer))
  (begin
    (define-syntax answer
      (syntax-rules ()
        ((_) 42))))
  (get))

(define-syntax with-tmp
  (syntax-rules ()
    ((_ body) (let ((tmp 'inner)) body))))
(define tmp 'outer)
(define-syntax make-getter
  (syntax-rules ()
    ((_ getter body ...)
     (let ((secret 'inner))
       (let-syntax ((getter
                      (syntax-rules ()
                        ((_) secret))))
         body ...)))))

; Keyword literals are valid pattern and template data.
(define-syntax keyword-pattern
  (syntax-rules ()
    ((_ #:tag value) value)))
(define-syntax keyword-template
  (syntax-rules ()
    ((_ value) (list #:tag value))))

(define (single-define-body)
  (let ()
    (define-one local-value 41)
    (+ local-value 1)))

(define (single-procedure-body)
  (let ()
    (define-procedure generated)
    (generated)))

(define (definition-value-body)
  (define base 40)
  (define-syntax add-base
    (syntax-rules ()
      ((_ value) (+ base value))))
  (let ((base 1))
    (add-base 2)))

(define-getter first-getter 1)
(define-getter second-getter 2)

(define (main)
  (test-equal "macro single define in body"
              (lambda () (single-define-body))
              42)
  (test-identity "macro single procedure define in body"
                 (lambda () (equal? (single-procedure-body) 'inner))
                 #t)
  (test-equal "depth-0 variable in repeated template"
              (lambda () (map-call - (1 2 3)))
              '(-1 -2 -3))
  (test-equal "depth-0 variable with quote template"
              (lambda () (quote-with tag (1 2)))
              '((tag 1) (tag 2)))
  (test-equal "top-level macro definitions are hygienic"
              (lambda () (list (first-getter) (second-getter)))
              '(1 2))
  (test-equal "later internal macro in earlier lambda body"
              (lambda () (later-internal-macro))
              42)
  (test-equal "begin-wrapped internal macro in earlier lambda body"
              (lambda () (begin-wrapped-internal-macro))
              42)
  (test-identity "hygiene: user identifier in nested macro sees outer binding"
                 (lambda ()
                   (equal? (with-tmp
                            (let-syntax ((m (syntax-rules () ((_) tmp))))
                              (m)))
                           'outer))
                 #t)
  (test-identity "hygiene: macro-introduced binding is visible in body"
                 (lambda () (equal? (make-getter g (g)) 'inner))
                 #t)
  (test-equal "internal macro sees outer body binding"
              (lambda () (definition-value-body))
              42)
  (test-equal "keyword literal in pattern"
              (lambda () (keyword-pattern #:tag 7))
              7)
  (test-equal "keyword literal in template"
             (lambda () (keyword-template 5))
             '(#:tag 5))
  (finish-tests "macro-conformance"))
(main)
