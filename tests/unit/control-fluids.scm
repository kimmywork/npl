; T4-D D2: fluid definitions, fluid set!, fluid-let/fluid-let*, converter
; count and exceptions, lexical shadowing, and continuation re-entry.
(import (except (scheme base) set! make-parameter)
        (scheme write) (scheme process-context)
        (npl thread)
        (only (npl control parameters) make-parameter parameter?)
        (npl control fluids))

(define failures 0)
(define (check name expected actual)
  (if (equal? expected actual)
      (begin (display name) (display " PASS") (newline))
      (begin (display name) (display " FAIL expected ")
             (write expected) (display " got ") (write actual) (newline)
             (set! failures (+ failures 1)))))

(define conversions 0)
(define ordinary 1)
(define-fluid x 1)
(define-fluid y 10 (lambda (value)
                     (set! conversions (+ conversions 1))
                     (if (< value 0)
                         (raise 'negative)
                         (* value 2))))
(define-thread-fluid thread-fluid 5)
(define-fluidified associated (make-parameter 3))

(check "initial" (list 1 20 5 3) (list x y thread-fluid associated))
(check "associated parameter identity"
       #t (parameter? (fluid-parameter associated)))
(check "lexical shadow" (list 99 1) (list (let ((x 99)) x) x))

(set! x 2)
(check "fluid set!" 2 x)
(set! ordinary 7)
(check "ordinary set! through fluid syntax" 7 ordinary)

(check "fluid-let parallel" '(3 8) (fluid-let ((x 3) (y 4)) (list x y)))
(check "fluid-let restored" '(2 20) (list x y))
(check "fluid-let* sequential" '(7 16)
       (fluid-let* ((x 7) (y (+ x 1))) (list x y)))
(check "fluid-let* restored" '(2 20) (list x y))

(check "converter runs for fluid-let"
       4 (begin (fluid-let ((y 1)) y) conversions))
(check "converter exception leaves no binding"
       '(caught 20 5)
       (list (guard (condition (#t 'caught))
               (fluid-let ((y -1)) y))
             y conversions))

; A captured continuation re-enters the extent's cell, not the surrounding
; parameterization, and the after thunk restores the exact outer value.
; finish is captured outside the test so the re-entered top-level
; continuation completes the test instead of replaying later suite forms.
(define saved #f)
(define visited '())
(define reentry-result
  (call/cc
    (lambda (finish)
      (fluid-let ((x 5))
        (call/cc (lambda (continuation) (set! saved continuation)))
        (set! visited (cons x visited))
        (if (= (length visited) 2)
            (finish (list x visited))
            'first))
      (saved 'again))))
(check "re-entered extent uses its own cell"
       '(5 (5 5)) reentry-result)
(check "captured cell did not read surrounding value"
       '(5 5) visited)
(check "outer value after re-entry" 2 x)

(check "thread fluid isolation"
       '((5 6) 5)
       (let ((child (make-thread
                      (lambda ()
                        (let ((before thread-fluid))
                          (set! thread-fluid 6)
                          (list before thread-fluid))))))
         (thread-start! child)
         (let ((child-value (thread-join! child)))
           (list child-value thread-fluid))))

(check "thread fluid inherits parameterized value"
       '(9 9)
       (fluid-let ((thread-fluid 9))
         (let ((child (make-thread (lambda () thread-fluid))))
           (thread-start! child)
           (list (thread-join! child) thread-fluid))))

(if (= failures 0)
    (begin (display "control-fluids: PASS") (newline) (exit 0))
    (begin (display "control-fluids: FAIL") (newline) (exit 1)))
