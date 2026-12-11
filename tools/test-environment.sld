(define-library (tools test-environment)
  (export configure-test-environment!)
  (import (scheme base) (scheme process-context) (npl platform)
          (only (npl unix) current-directory set-environment-variable!))
  (begin
    (define (configure-test-environment!)
      (let ((locale (get-environment-variable "NPL_TEST_LC_ALL")))
        (set-environment-variable! "LC_ALL"
          (if (and locale (not (string=? locale ""))) locale
              (if (platform-feature? 'darwin) "en_US.UTF-8" "C.UTF-8"))))
      (unless (get-environment-variable "NPL_NATIVE_PATH")
        (set-environment-variable! "NPL_NATIVE_PATH"
          (string-append (current-directory) "/build/lib/npl/native"))))))
