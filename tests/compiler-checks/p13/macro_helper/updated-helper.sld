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
        ((outer-macro v) (+ 1 (private-helper v)))))
    (define (var-or-fn x . rest) x)))
