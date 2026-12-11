;; npli tools/fetch.scm URL OUTPUT
(import (scheme base) (scheme process-context) (npl http)
        (only (npl fs) write-file-bytevector))
(let ((args (cdr (command-line))))
  (unless (= (length args) 2) (error "usage: fetch.scm URL OUTPUT"))
  (let* ((response (http-get (car args))) (status (http-response-status response)))
    (unless (= status 200) (error "download failed" (car args) status))
    (write-file-bytevector (cadr args) (http-response-body response))))
