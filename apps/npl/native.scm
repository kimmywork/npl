(define (package-root pkg)
  (path-dirname (package-path pkg)))

(define (package-cmake? pkg)
  (fs-file? (path-join (package-root pkg) "CMakeLists.txt")))

(define (package-in-store? pkg)
  (string-prefix? (path-join (npl-home) "store" "") (package-root pkg)))

(define (native-generator)
  (if (program-available? "ninja") "ninja" "default"))

(define (package-native-cache-dir pkg generator)
  (let* ((root (package-root pkg))
         (tag (substring (hash-datum (list 'native-v2 root (sdk-root) generator)) 0 16)))
    (path-join (npl-home) "cache" "native"
               (string-append (package-name pkg) "-" tag))))

(define (package-native-out-dir pkg)
  (cond
    ((package-cmake? pkg)
     (if (package-in-store? pkg)
         (path-join (package-native-cache-dir pkg (native-generator)) "native")
         (path-join (package-root pkg) "lib" "npl" "native")))
    ((fs-directory? (path-join (package-root pkg) "lib" "npl" "native"))
     (path-join (package-root pkg) "lib" "npl" "native"))
    (else #f)))

(define (project-has-native? project)
  (and project
       (find (lambda (pkg) (and (package-native-out-dir pkg) #t))
             (project-packages project))
       #t))

(define (native-configured? build-dir sentinel use-ninja?)
  (and (fs-file? sentinel)
       (fs-file? (path-join build-dir "CMakeCache.txt"))
       (fs-file? (path-join build-dir (if use-ninja? "build.ninja" "Makefile")))))

(define (ensure-native-package! pkg)
  (when (package-cmake? pkg)
    (let* ((src-dir (package-root pkg))
           (generator (native-generator))
           (use-ninja? (string=? generator "ninja"))
           (cache-dir (package-native-cache-dir pkg generator))
           (build-dir (path-join cache-dir "build"))
           (out-dir (package-native-out-dir pkg))
           (sentinel (path-join build-dir ".npl-configured"))
           (gen-args (if use-ninja? '("-G" "Ninja") '())))
      (make-directory* build-dir)
      (make-directory* out-dir)
      (unless (native-configured? build-dir sentinel use-ninja?)
        (when (fs-file? sentinel) (delete-file sentinel))
        (display (string-append "configure native " (package-name pkg) "\n") (current-error-port))
        (checked
          (append (list "cmake" "-S" src-dir "-B" build-dir)
                  gen-args
                  (list (string-append "-DNPL_PREFIX=" (sdk-root))
                        (string-append "-DNPL_NATIVE_OUTPUT_DIR=" out-dir)))
          #f)
        (write-file-string sentinel "ok\n"))
      (checked (list "cmake" "--build" build-dir) #f)))
  (package-native-out-dir pkg))

(define (dedupe-strings items)
  (let loop ((rest items) (acc '()))
    (cond
      ((null? rest) (reverse acc))
      ((member (car rest) acc) (loop (cdr rest) acc))
      (else (loop (cdr rest) (cons (car rest) acc))))))

(define (ensure-project-native! project)
  (if (not project)
      '()
      (let loop ((pkgs (project-packages project)) (dirs '()))
        (if (null? pkgs)
            (dedupe-strings (reverse dirs))
            (let ((dir (ensure-native-package! (car pkgs))))
              (loop (cdr pkgs) (if dir (cons dir dirs) dirs)))))))

(define (with-native-paths dirs thunk)
  (if (null? dirs)
      (thunk)
      (let* ((existing (environment "NPL_NATIVE_PATH" #f))
             (parts (if existing (append dirs (list existing)) dirs)))
        (with-variable "NPL_NATIVE_PATH" (string-join parts (path-list-separator-string)) thunk))))
