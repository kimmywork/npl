;; A unit that defines or references a stack-allocation intrinsic name keeps
;; its own source binding: mir/lower.scm disables the stack rewrite for the
;; unit and every pass resolves the name as an ordinary source call.
(import (scheme base) (scheme write))

(define (%stack-cons a b) (+ a b))

(define (user-stack-cons)
  (%stack-cons 1 2))

(display (user-stack-cons))
(newline)
