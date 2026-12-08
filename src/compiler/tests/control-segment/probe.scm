; Structural probe for frontend/control.scm: a non-tail if binds an inline
; continuation, which must carry a semantic segment frame (control-segment).
; tools/check_full_compiler.sh inspects the emitted SSA for _npl_fn_f.
(import (scheme base) (scheme write))
(define (f) (let ((v (if #t 1 2))) (+ v 1)))
(display (f))
(newline)
