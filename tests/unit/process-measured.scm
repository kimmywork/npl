(import (scheme base) (scheme file) (npl process) (npl test))
(test-begin "process-measured")
(cond-expand
 ((or linux darwin)
  (let* ((dir (make-temporary-directory)) (out (string-append dir "/out")))
    (dynamic-wind (lambda () #f)
      (lambda ()
        (let ((result (run-process/measured '("printf" "%s" "a b") #f out #f 5000)))
          (test-equal "status" 0 (car result))
          (test-assert "child CPU microseconds" (and (exact-integer? (cdr result)) (>= (cdr result) 0)))
          (test-equal "argv and redirected stdout" "a b" (call-with-input-file out read-line)))
        (test-equal "external process deadline" 124
          (car (run-process/measured '("sleep" "10") #f #f #f 25)))
        ;; The grandchild would leave a marker after the leader times out.
        (let ((marker (string-append dir "/survived")))
          (test-equal "timeout reaches the process group" 124
            (car (run-process/measured
                   (list "sh" "-c" "(sleep 1 && touch \"$1\") & wait" "sh" marker)
                   #f #f #f 150)))
          (test-equal "wait beyond grandchild deadline" 0 (run-process '("sleep" "1") #f))
          (test-assert "grandchild did not survive" (not (file-exists? marker))))
        (test-equal "child signal" 143
          (car (run-process/measured '("sh" "-c" "kill -TERM $$") #f #f #f 5000)))
        (test-equal "spawn failure" '(127 . 0)
          (run-process/measured (list (string-append dir "/absent")) #f #f #f 5000))
        (test-assert "reject zero deadline"
          (guard (e (else #t)) (run-process/measured '("true") #f #f #f 0) #f)))
      (lambda () (when (file-exists? out) (delete-file out)) (delete-directory dir)))))
 (else (begin)))
(test-end "process-measured")
(finish-tests "process-measured")
