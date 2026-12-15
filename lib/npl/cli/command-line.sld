;; (npl cli command-line) — SRFI 193 Command line.
(define-library (npl cli command-line)
  (export command-line
          command-name
          command-args
          script-file
          script-directory)
  (import (scheme base)
          (scheme char)
          (scheme process-context)
          (only (npl fs)
                fs-current-directory
                fs-exists?
                path-absolute?
                path-basename
                path-dirname
                path-join
                path-normalize))
  (begin
    ;; Strip known executable/script extensions for friendly command-name.
    (define known-extensions '(".scm" ".sld" ".ss" ".sps" ".npl" ".exe" ".bat" ".cmd"))

    (define (strip-known-extension name)
      (let* ((lower (string-downcase name))
             (len (string-length lower)))
        (let loop ((exts known-extensions))
          (if (null? exts)
              name
              (let* ((ext (car exts))
                     (elen (string-length ext)))
                (if (and (> len elen)
                         (string=? (substring lower (- len elen) len) ext))
                    (substring name 0 (- len elen))
                    (loop (cdr exts))))))))

    (define (command-name)
      (let ((cl (command-line)))
        (if (or (null? cl) (string=? (car cl) ""))
            #f
            (let ((base (path-basename (car cl))))
              (if (string=? base "")
                  #f
                  (strip-known-extension base))))))

    (define (command-args)
      (let ((cl (command-line)))
        (if (pair? cl) (cdr cl) '())))

    ;; Capture absolute script path at load time (before any chdir),
    ;; without resolving symlinks per SRFI 193.
    (define resolved-script-file
      (let ((cl (command-line)))
        (if (or (null? cl) (string=? (car cl) ""))
            #f
            (let* ((arg0 (car cl))
                   (abs-path (if (path-absolute? arg0)
                                 (path-normalize arg0)
                                 (path-normalize (path-join (fs-current-directory) arg0)))))
              (if (fs-exists? abs-path)
                  abs-path
                  #f)))))

    (define (script-file) resolved-script-file)

    (define (script-directory)
      (let ((sf (script-file)))
        (if (not sf)
            #f
            (let* ((dir (path-dirname sf))
                   (len (string-length dir)))
              (if (and (> len 0)
                       (or (char=? (string-ref dir (- len 1)) #\/)
                           (char=? (string-ref dir (- len 1)) #\\)))
                  dir
                  (string-append dir "/"))))))))
