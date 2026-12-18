; package.meta v2 parser & linker flag generator (P1.3, npl_ir_v4 §3.2).
;
; Parses (package (schema-version 2) ... (native ...)) declarations, evaluates
; (when (feature? ...)) guards against platform features, and translates
; prebuilt binaries and system-libs (including macOS frameworks) into linker
; arguments for driver.scm.

(define (pkg-current-os)
  (cond
    ((npl_platform_feature "darwin") "darwin")
    ((npl_platform_feature "windows") "windows")
    (else "linux")))

(define (pkg-eval-feature-expr expr)
  (cond
    ((raw-form? expr "feature?")
     (let ((arg (car (cdr expr))))
       (if (datum-symbol? arg)
           (npl_platform_feature (datum-symbol-name arg))
           (if (datum-string? arg)
               (npl_platform_feature (datum-string-text arg))
               #f))))
    ((raw-form? expr "not")
     (not (pkg-eval-feature-expr (car (cdr expr)))))
    ((raw-form? expr "and")
     (let loop ((xs (cdr expr)))
       (if (null? xs)
           #t
           (if (pkg-eval-feature-expr (car xs)) (loop (cdr xs)) #f))))
    ((raw-form? expr "or")
     (let loop ((xs (cdr expr)))
       (if (null? xs)
           #f
           (if (pkg-eval-feature-expr (car xs)) #t (loop (cdr xs))))))
    ((datum-symbol? expr)
     (npl_platform_feature (datum-symbol-name expr)))
    (else #f)))

(define (pkg-section-active? clauses)
  (let loop ((xs clauses))
    (if (null? xs)
        #t
        (if (raw-form? (car xs) "when")
            (if (pkg-eval-feature-expr (car (cdr (car xs))))
                (loop (cdr xs))
                #f)
            (loop (cdr xs))))))

(define (pkg-find-clause name clauses)
  (if (null? clauses)
      #f
      (if (raw-form? (car clauses) name)
          (cdr (car clauses))
          (pkg-find-clause name (cdr clauses)))))

(define (pkg-system-lib-flags items)
  (if (null? items)
      ()
      (let ((item (car items)))
        (cond
          ((datum-string? item)
           (cons (string-append "-l" (datum-string-text item))
                 (pkg-system-lib-flags (cdr items))))
          ((raw-form? item "framework")
           (cons "-framework"
                 (cons (datum-string-text (car (cdr item)))
                       (pkg-system-lib-flags (cdr items)))))
          (else (pkg-system-lib-flags (cdr items)))))))

(define (pkg-resolve-string-list base items)
  (if (null? items)
      ()
      (if (datum-string? (car items))
          (cons (resolve-include-path base (datum-string-text (car items)))
                (pkg-resolve-string-list base (cdr items)))
          (fatal "package.meta: expected file path string"))))

(define (pkg-prebuilt-args native-clauses base mode)
  (let ((prebuilt (pkg-find-clause "prebuilt" native-clauses)))
    (if (not prebuilt)
        ()
        (let* ((triple (npl_platform_triple))
               (arch (cond ((npl_platform_feature "arm64") "arm64")
                           ((npl_platform_feature "x86_64") "x86_64")
                           (else #f)))
               (plat-clause (or (pkg-find-clause triple prebuilt)
                                (and arch (pkg-find-clause
                                  (string-append (pkg-current-os) "-" arch) prebuilt)))))
          (if (not plat-clause)
              ()
              (let ((mode-clause (pkg-find-clause mode plat-clause)))
                (if mode-clause
                    (pkg-resolve-string-list base mode-clause)
                    (if (string=? mode "static")
                        (fatal (string-append
                                 "package.meta: no static prebuilt archive for "
                                 (pkg-current-os)))
                        ()))))))))

(define (pkg-system-libs-args native-clauses)
  (let ((sys (pkg-find-clause "system-libs" native-clauses)))
    (if (not sys)
        ()
        (let ((os-clause (pkg-find-clause (pkg-current-os) sys)))
          (if (if os-clause (pair? (car os-clause)) #f)
              (pkg-system-lib-flags (car os-clause))
              ())))))

(define (pkg-active-native path)
  (let ((forms (parse-source-file path)))
    (if (or (null? forms) (pair? (cdr forms)) (not (raw-form? (car forms) "package")))
        (fatal (string-append "malformed package.meta: " path)))
    (let* ((clauses (cdr (car forms)))
           (version (pkg-find-clause "schema-version" clauses))
           (native (pkg-find-clause "native" clauses)))
      (if (and version
               (not (and (pair? version) (null? (cdr version))
                         (number? (car version))
                         (or (= (car version) 1) (= (car version) 2) (= (car version) 3)))))
          (fatal (string-append "unsupported package.meta schema-version: " path)))
      (and native (pkg-section-active? native) native))))

(define (pkg-runtime-files path)
  (let* ((native (pkg-active-native path))
         (files (and native (pkg-find-clause "runtime-files" native)))
         (platform (and files (pkg-find-clause (pkg-current-os) files))))
    (if platform
        (pkg-resolve-string-list (path-dir path) (car platform))
        ())))

(define (package-meta-shared-files path)
  (let ((native (pkg-active-native path)))
    (if native (pkg-prebuilt-args native (path-dir path) "shared") ())))

(define (package-meta-link-args path mode)
  (let ((native (pkg-active-native path)))
    (if native
        (append (pkg-prebuilt-args native (path-dir path) mode)
                (pkg-system-libs-args native))
        ())))

(define (package-meta-all-link-args paths mode)
  (if (null? paths)
      ()
      (append (package-meta-link-args (car paths) mode)
              (package-meta-all-link-args (cdr paths) mode))))
