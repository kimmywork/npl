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


(test-assert "open-exclusive-fails-on-existing"
  (call-with-temporary-filename
    (lambda (path)
      (let ((p (open-file path textual-output (+ open/create open/exclusive))))
        (write-string "first" p)
        (close-output-port p))
      (let ((ex-failed
              (guard (e (else (or (posix-error? e) (error-object? e))))
                (let ((p2 (open-file path textual-output (+ open/create open/exclusive))))
                  (close-output-port p2)
                  #f))))
        (delete-file path)
        ex-failed))))

(test-assert "binary-io-and-file-info-metadata"
  (call-with-temporary-filename
    (lambda (path)
      (let ((po (open-file path binary-output (+ open/create open/truncate))))
        (write-bytevector #u8(1 2 3 4 5) po)
        (close-output-port po))
      (let* ((fi (file-info path #t))
             (pi (open-file path binary-input 0))
             (bv (read-bytevector 10 pi)))
        (close-input-port pi)
        (delete-file path)
        (and (file-info? fi)
             (file-info-regular? fi)
             (not (file-info-directory? fi))
             (= (file-info:size fi) 5)
             (equal? bv #u8(1 2 3 4 5)))))))

(test-assert "directory-rename-and-error-path"
  (let ((ok #f))
    (call-with-temporary-filename
      (lambda (base)
        (let ((d1 (string-append base "-dir-a"))
              (d2 (string-append base "-dir-b")))
          (dynamic-wind
            (lambda () #f)
            (lambda ()
              (create-directory d1)
              (let ((is-dir (file-info-directory? (file-info d1 #t))))
                (rename-file d1 d2)
                (let ((exists-d2 (file-exists? d2))
                      (exists-d1 (file-exists? d1)))
                  (delete-directory d2)
                  (let ((del-err (guard (e (else #t)) (delete-directory d2) #f)))
                    (set! ok (and is-dir exists-d2 (not exists-d1) del-err))))))
            (lambda ()
              (when (file-exists? d1) (delete-directory d1))
              (when (file-exists? d2) (delete-directory d2)))))
        #t))
    ok))

(test-end "srfi-170")
(finish-tests "srfi-170")
