; Exit status mapping (R7RS 6.14), selected by the first argument.
; tools/check-full-compiler.scm checks each status.
(import (scheme base) (scheme write) (scheme process-context))

(define (wound thunk)
  (dynamic-wind
    (lambda () #f)
    (lambda ()
      (dynamic-wind (lambda () #f) thunk
                    (lambda () (display "inner") (newline))))
    (lambda () (display "outer") (newline))))

(let ((mode (car (cdr (command-line)))))
  (cond
    ((string=? mode "none") (exit))
    ((string=? mode "true") (exit #t))
    ((string=? mode "false") (exit #f))
    ((string=? mode "seven") (exit 7))
    ((string=? mode "symbol") (exit 'other))
    ((string=? mode "emergency") (emergency-exit))
    ((string=? mode "emergency-false") (emergency-exit #f))
    ((string=? mode "value") (exit (car (list exit))))
    ; exit runs the outstanding after thunks, innermost first (R7RS
    ; 6.14); emergency-exit runs none. Checked on standard output.
    ((string=? mode "wind") (wound (lambda () (exit 3))))
    ((string=? mode "emergency-wind") (wound (lambda () (emergency-exit 4))))
    (else (exit 9))))
