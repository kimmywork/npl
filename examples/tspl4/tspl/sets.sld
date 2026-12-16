; TSPL4 Section 12.3, ported from (rnrs) to R7RS/NPL.
;
; set-of-help is defined before set-of because NPL expands the referenced
; transformer when the caller's template is expanded; a forward reference
; between hygienic macros loses the binding introduced by the pattern
; variable (see ../tspl4.md).
(define-library (tspl sets)
  (export set-of set-cons in is)
  (import (scheme base))
  (begin
    ; set-of-help recognizes in, is, and predicate expressions and changes
    ; them into nested named let, let, and if expressions.
    (define-syntax set-of-help
      (syntax-rules (in is)
        ((_ e base) (set-cons e base))
        ((_ e base (x in s) m ...)
         (let loop ((set s))
           (if (null? set)
               base
               (let ((x (car set)))
                 (set-of-help e (loop (cdr set)) m ...)))))
        ((_ e base (x is y) m ...)
         (let ((x y)) (set-of-help e base m ...)))
        ((_ e base p m ...)
         (if p (set-of-help e base m ...) base))))

    ; set-of uses helper syntactic extension set-of-help, passing it an
    ; initial base expression of '().
    (define-syntax set-of
      (syntax-rules ()
        ((_ e m ...)
         (set-of-help e '() m ...))))

    ; Since in and is are used as auxiliary keywords by set-of, the library
    ; must export definitions for them as well.
    (define-syntax in
      (lambda (x)
        (syntax-violation 'in "misplaced auxiliary keyword" x)))

    (define-syntax is
      (lambda (x)
        (syntax-violation 'is "misplaced auxiliary keyword" x)))

    ; set-cons returns the original set y if x is already in y.
    (define (set-cons x y)
      (if (memv x y)
          y
          (cons x y)))))
