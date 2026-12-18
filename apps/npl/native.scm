(define (package-root pkg)
  (path-dirname (package-path pkg)))

(define (package-cmake? pkg)
  (fs-file? (path-join (package-root pkg) "CMakeLists.txt")))

(define (package-in-store? pkg)
  (string-prefix? (path-join (npl-home) "store" "") (package-root pkg)))

(define (validate-native-link-mode mode)
  (if (and (string? mode) (member mode '("static" "shared")))
      mode
      (error "unknown native link mode (expected static or shared)" mode)))

(define (resolve-native-link-mode project explicit-mode)
  (cond
    (explicit-mode (validate-native-link-mode explicit-mode))
    ((environment "NPL_NATIVE_LINK" #f)
     => validate-native-link-mode)
    ((project-has-native? project) "shared")
    (else "static")))

(define (native-generator)
  (if (program-available? "ninja") "ninja" "default"))

(define (native-platform-tag)
  (let ((os (cond ((platform-feature? 'darwin) "darwin")
                  ((platform-feature? 'windows) "windows")
                  (else "linux")))
        (arch (cond ((platform-feature? 'arm64) "arm64")
                    ((platform-feature? 'x86_64) "x86_64")
                    (else "unknown"))))
    (string-append os "-" arch)))

(define *native-cc-cache* #f)

(define (native-c-compiler-info)
  (let* ((configured (or (environment "NPL_CC" #f) (environment "CC" #f)))
         (cc (or configured (if (windows-host?) "clang" "cc"))))
    (if (and *native-cc-cache* (string=? (car *native-cc-cache*) cc))
        *native-cc-cache*
        (let ((ver (guard (err (else ""))
                     (capture (list cc "--version")))))
          (set! *native-cc-cache* (list cc configured ver))
          *native-cc-cache*))))

(define (package-native-cache-dir pkg generator link-mode)
  (let* ((root (package-root pkg))
         (cc-info (native-c-compiler-info))
         (tag (substring
                (hash-datum
                  (list 'native-v3 root (sdk-root) (native-platform-tag)
                        generator link-mode (car cc-info) (caddr cc-info)))
                0 16)))
    (path-join (npl-home) "cache" "native"
               (string-append (package-name pkg) "-" tag))))

(define (package-native-out-dir pkg . rest)
  (let ((link-mode (if (pair? rest) (car rest) "shared")))
    (cond
      ((package-cmake? pkg)
       (if (package-in-store? pkg)
           (path-join (package-native-cache-dir pkg (native-generator) link-mode) "native")
           (path-join (package-root pkg) "lib" "npl" "native")))
      ((fs-directory? (path-join (package-root pkg) "lib" "npl" "native"))
       (path-join (package-root pkg) "lib" "npl" "native"))
      (else #f))))

(define (project-has-native? project)
  (and project
       (find (lambda (pkg)
               (or (and (package-native-out-dir pkg) #t)
                   (and (package-native pkg) #t)))
             (project-packages project))
       #t))

(define (project-native-meta-paths project)
  (if (not project)
      '()
      (filter-map (lambda (pkg)
                    (and (package-native pkg) (package-path pkg)))
                  (project-packages project))))

(define (native-configured? build-dir sentinel use-ninja?)
  (and (fs-file? sentinel)
       (fs-file? (path-join build-dir "CMakeCache.txt"))
       (fs-file? (path-join build-dir (if use-ninja? "build.ninja" "Makefile")))))

(define (ensure-native-package! pkg link-mode reconfigure?)
  (when (package-cmake? pkg)
    (let* ((src-dir (package-root pkg))
           (generator (native-generator))
           (use-ninja? (string=? generator "ninja"))
           (cache-dir (package-native-cache-dir pkg generator link-mode))
           (build-dir (path-join cache-dir "build"))
           (out-dir (package-native-out-dir pkg link-mode))
           (sentinel (path-join build-dir ".npl-configured"))
           (gen-args (if use-ninja? '("-G" "Ninja") '()))
           (cc-info (native-c-compiler-info))
           (cc-args (if (cadr cc-info)
                        (list (string-append "-DCMAKE_C_COMPILER=" (cadr cc-info)))
                        '())))
      (when (and reconfigure? (fs-exists? build-dir))
        (display (string-append "reconfigure native " (package-name pkg) "\n") (current-error-port))
        (delete-directory* build-dir))
      (make-directory* build-dir)
      (make-directory* out-dir)
      (unless (native-configured? build-dir sentinel use-ninja?)
        (when (fs-file? sentinel) (delete-file sentinel))
        (display (string-append "configure native " (package-name pkg) "\n") (current-error-port))
        (checked
          (append (list "cmake" "-S" src-dir "-B" build-dir)
                  gen-args
                  cc-args
                  (list (string-append "-DNPL_PREFIX=" (sdk-root))
                        (string-append "-DNPL_NATIVE_LINK=" link-mode)
                        (string-append "-DNPL_NATIVE_OUTPUT_DIR=" out-dir)))
          #f)
        (write-file-string sentinel "ok\n"))
      (checked (list "cmake" "--build" build-dir) #f)))
  (package-native-out-dir pkg link-mode))

(define (dedupe-strings items)
  (let loop ((rest items) (acc '()))
    (cond
      ((null? rest) (reverse acc))
      ((member (car rest) acc) (loop (cdr rest) acc))
      (else (loop (cdr rest) (cons (car rest) acc))))))

(define (ensure-project-native! project link-mode reconfigure?)
  (if (not project)
      '()
      (let loop ((pkgs (project-packages project)) (dirs '()))
        (if (null? pkgs)
            (dedupe-strings (reverse dirs))
            (let ((dir (ensure-native-package! (car pkgs) link-mode reconfigure?)))
              (loop (cdr pkgs) (if dir (cons dir dirs) dirs)))))))

(define (with-native-paths dirs thunk)
  (if (null? dirs)
      (thunk)
      (let* ((existing (environment "NPL_NATIVE_PATH" #f))
             (parts (if existing (append dirs (list existing)) dirs)))
        (with-variable "NPL_NATIVE_PATH" (string-join parts (path-list-separator-string)) thunk))))
