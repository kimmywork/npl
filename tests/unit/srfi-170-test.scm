;; Unit tests for (srfi 170) export completeness including open/* flags.
(import (scheme base)
        (scheme file)
        (npl test)
        (srfi 170))

(test-begin "srfi-170")

(test-assert "open-flags-exported"
  (and (exact-integer? open/append)
       (exact-integer? open/create)
       (exact-integer? open/exclusive)
       (exact-integer? open/nofollow)
       (exact-integer? open/truncate)))

(test-equal "open-file-create-truncate-append"
  "hello world"
  (call-with-temporary-filename
    (lambda (path)
      (let ((p1 (open-file path textual-output (+ open/create open/truncate))))
        (write-string "hello" p1)
        (close-output-port p1))
      (let ((p2 (open-file path textual-output open/append)))
        (write-string " world" p2)
        (close-output-port p2))
      (let* ((p3 (open-file path textual-input 0))
             (txt (read-line p3)))
        (close-input-port p3)
        (delete-file path)
        txt))))

(test-end "srfi-170")
(finish-tests "srfi-170")
