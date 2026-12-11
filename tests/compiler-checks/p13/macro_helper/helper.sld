(define-library (demo helper)
  (export outer-macro var-or-fn)
  (import (scheme base))
  (begin
    (define (secret-add x) (+ x 10))
    (define-syntax private-helper
      (syntax-rules ()
        ((private-helper v) (secret-add v))))
    (define-syntax outer-macro
      (syntax-rules ()
        ((outer-macro v) (private-helper v))))
    (define (var-or-fn x) x)))
