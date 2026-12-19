; The evaluator behind (scheme eval) and (scheme load) in compiled programs.
; npli registers its own (scheme internal eval-runtime) bound to the running evaluator
; (EVAL-RUNTIME-LIBRARY-EXPORTS in lib/scheme/internal/evaluator-session.scm).
(define-library (scheme internal eval-runtime)
  (export (rename make-eval-environment-from-imports make-environment)
          (rename make-eval-environment make-interaction-environment)
          (rename eval-in-environment evaluate)
          load-file)
  (import (scheme base)
          (scheme file)
          (scheme process-context)
          (only (npl internal primitive) executable-path npl_platform_feature)
          (scheme internal evaluator))
  (begin
    (define (eval-env-nonempty name)
      (let ((value (get-environment-variable name)))
        (if (and value (> (string-length value) 0)) value #f)))

    (define (eval-path-separator? ch)
      (or (char=? ch #\/) (char=? ch #\\)))

    (define (eval-path-dir path)
      (let loop ((i (- (string-length path) 1)))
        (cond
          ((< i 0) "")
          ((eval-path-separator? (string-ref path i)) (substring path 0 i))
          (else (loop (- i 1))))))

    (define (eval-stdlib-dir? dir)
      (and dir
           (> (string-length dir) 0)
           (file-exists? (string-append dir "/scheme/base.sld"))))

    (define (eval-split-path text sep)
      (let ((len (string-length text)))
        (let loop ((i 0) (start 0) (acc '()))
          (cond
            ((>= i len) (reverse (cons (substring text start len) acc)))
            ((char=? (string-ref text i) sep)
             (loop (+ i 1) (+ i 1) (cons (substring text start i) acc)))
            (else (loop (+ i 1) start acc))))))

    (define (eval-stdlib-from-path)
      (let ((path-env (eval-env-nonempty "PATH")))
        (if (not path-env)
            #f
            (let* ((windows? (npl_platform_feature "windows"))
                   (sep (if windows? #\; #\:))
                   (tool (if windows? "nplc.exe" "nplc")))
              (let loop ((dirs (eval-split-path path-env sep)))
                (if (null? dirs)
                    #f
                    (let ((dir (car dirs)))
                      (if (and (> (string-length dir) 0)
                               (file-exists? (string-append dir "/" tool)))
                          (let ((installed (string-append dir "/../share/npl/lib"))
                                (source-tree (string-append dir "/../../lib")))
                            (cond
                              ((eval-stdlib-dir? installed) installed)
                              ((eval-stdlib-dir? source-tree) source-tree)
                              (else (loop (cdr dirs)))))
                          (loop (cdr dirs))))))))))

    (define (eval-first-stdlib candidates)
      (cond
        ((null? candidates) #f)
        ((eval-stdlib-dir? (car candidates)) (car candidates))
        (else (eval-first-stdlib (cdr candidates)))))

    (define (eval-default-standard-root)
      (or (eval-env-nonempty "NPL_STDLIB_ROOT")
          (let* ((self (executable-path))
                 (exe-dir (if self (eval-path-dir self) #f))
                 (npl-home (eval-env-nonempty "NPL_HOME"))
                 (home (or (eval-env-nonempty "HOME")
                           (eval-env-nonempty "USERPROFILE")))
                 (candidates
                   (list
                     (and exe-dir (> (string-length exe-dir) 0)
                          (string-append exe-dir "/../share/npl/lib"))
                     (and exe-dir (> (string-length exe-dir) 0)
                          (string-append exe-dir "/../../lib"))
                     (and npl-home
                          (string-append npl-home "/dist/current/share/npl/lib"))
                     (and home
                          (string-append home "/.npl/dist/current/share/npl/lib")))))
            (or (eval-first-stdlib candidates)
                (eval-stdlib-from-path)
                (and (not (npl_platform_feature "windows"))
                     (eval-first-stdlib
                       '("/opt/homebrew/share/npl/lib"
                         "/usr/local/share/npl/lib")))
                "lib/"))))

    (set-eval-standard-root! (eval-default-standard-root))

    (define load-environment (make-eval-environment))

    (define (load-file filename)
      (eval-load-file filename load-environment))))
