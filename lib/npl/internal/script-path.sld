;; (npl internal script-path) — current source-script identity for SRFI 193.
;;
;; The loader records the absolute pathname of a top-level script (and a
;; directly loaded source file when no outer script is active).  The value is
;; #f in standalone compiled programs and in the REPL between loads.  Path
;; resolution only makes a relative pathname absolute against the current
;; directory; it preserves symlink-sensitive ".." components and never
;; resolves symbolic links.
(define-library (npl internal script-path)
  (export current-script-file
          set-script-file!
          resolve-script-path)
  (import (npl internal primitive))
  (begin
    (native-package "npl_fs")

    (define-c-primitive (%cwd) any "npl_fs_cwd")

    (define script-file #f)

    (define (current-script-file) script-file)

    (define (set-script-file! path)
      (set! script-file path)
      #f)

    (define (script-path-separator-code? code)
      (cond-expand
        (windows (or (= code 47) (= code 92)))
        (else (= code 47))))

    (define (script-path-rooted? path)
      (let ((len (string-length path)))
        (cond-expand
          (windows
           (or (and (> len 0)
                    (script-path-separator-code?
                      (char->integer (string-ref path 0))))
               (and (>= len 3)
                    (= (char->integer (string-ref path 1)) 58)
                    (script-path-separator-code?
                      (char->integer (string-ref path 2))))))
          (else
           (and (> len 0)
                (script-path-separator-code?
                  (char->integer (string-ref path 0))))))))

    (define (script-path-ends-separator? path)
      (let ((len (string-length path)))
        (and (> len 0)
             (script-path-separator-code?
               (char->integer (string-ref path (- len 1)))))))

    (define (resolve-script-path path)
      (if (script-path-rooted? path)
          path
          (let ((cwd (%cwd)))
            (if (script-path-ends-separator? cwd)
                (string-append cwd path)
                (string-append cwd "/" path)))))))
