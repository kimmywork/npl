(include "framework.scm")

(define (main)
  (let ((path "/tmp/npl-port-step61.data"))
    (let ((output (open-output-file path)))
      (test-identity "output port predicate"
                     (lambda () (output-port? output))
                     #t)
      (write-char #\A output)
      (write-char #\B output)
      (flush-output-port output)
      (close-output-port output)
      (let ((input (open-input-file path)))
        (test-identity "input port predicate"
                       (lambda () (input-port? input))
                       #t)
        (test-identity "port predicate"
                       (lambda () (port? input))
                       #t)
        (test-identity "peek-char does not consume"
                       (lambda () (eq? (peek-char input) #\A))
                       #t)
        (test-identity "read-char"
                       (lambda () (eq? (read-char input) #\A))
                       #t)
        (test-identity "read-char second"
                       (lambda () (eq? (read-char input) #\B))
                       #t)
        (test-identity "eof object"
                       (lambda () (eof-object? (read-char input)))
                       #t)
        (close-input-port input))))
  (finish-tests "ports"))
(main)
