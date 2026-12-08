; T4-D D0/D1: snapshot default cells and same-thread thread-parameter cells.
(import (scheme base) (scheme write) (scheme process-context)
        (rename (npl control parameters)
                (make-parameter make-ordinary-parameter)))

(define failures 0)
(define (check name expected actual)
  (if (equal? expected actual)
      (begin (display name) (display " PASS") (newline))
      (begin (display name) (display " FAIL expected ")
             (write expected) (display " got ") (write actual) (newline)
             (set! failures (+ failures 1)))))

(define thread-parameter (make-thread-parameter 1))
(define thread-snapshot
  (parameterize ((thread-parameter 2)) (current-parameterization)))
(check "thread-parameter snapshot same thread"
       2 (call-with-parameterization thread-snapshot thread-parameter))
(check "thread-parameter snapshot leaves surrounding cell"
       1 (thread-parameter))

(define late (make-ordinary-parameter 0))
(define snapshot (current-parameterization))
(call-with-parameterization snapshot (lambda () (late 11)))
(check "snapshot default cell persists"
       11 (call-with-parameterization snapshot late))
(check "surrounding mapping shares late cell" 11 (late))

(define unread (make-thread-parameter 0))
(define before-read (current-parameterization))
(check "capture before first read selects the default cell"
       '(0 1)
       (parameterize ((unread 1))
         (let ((seen (call-with-parameterization before-read
                       (lambda () (let ((v (unread))) (unread 8) v)))))
           (list seen (unread)))))
(check "writes through the lazy mapping persist" 8 (unread))

(if (= failures 0)
    (begin (display "control-parameter-snapshot: PASS") (newline) (exit 0))
    (begin (display "control-parameter-snapshot: FAIL") (newline) (exit 1)))
