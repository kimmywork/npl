; Structural probe for frontend/control.scm: a non-tail if binds an inline
; continuation, which must carry a semantic segment frame (control-segment).
; tools/check-full-compiler.scm inspects the emitted SSA for _npl_fn_f.
; The condition is a runtime parameter so MIR cp0 does not constant-fold the if.
(import (scheme base) (scheme write))
(define (f x g) (let ((v (if x (g 1) 2))) (+ v 1)))
(display (f #t (lambda (n) n)))
(newline)
