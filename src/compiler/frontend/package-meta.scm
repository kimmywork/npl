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

(define (pkg-current-arch)
  (cond
    ((npl_platform_feature "arm64") "arm64")
    ((npl_platform_feature "aarch64") "arm64")
    (else "x86_64")))

(define (pkg-current-platform)
  (string-append (pkg-current-os) "-" (pkg-current-arch)))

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

(define (pkg-resolve-path base rel)
  (if (if (> (string-length rel) 0) (= (string-byte-ref rel 0) 47) #f)
      rel
      (string-append base rel)))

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
          (cons (pkg-resolve-path base (datum-string-text (car items)))
                (pkg-resolve-string-list base (cdr items)))
          (pkg-resolve-string-list base (cdr items)))))

(define (pkg-prebuilt-args native-clauses base mode)
  (let ((prebuilt (pkg-find-clause "prebuilt" native-clauses)))
    (if (not prebuilt)
        ()
        (let ((plat-clause (pkg-find-clause (pkg-current-platform) prebuilt)))
          (if (not plat-clause)
              ()
              (let ((mode-clause (pkg-find-clause mode plat-clause)))
                (if mode-clause
                    (pkg-resolve-string-list base mode-clause)
                    ())))))))

(define (pkg-system-libs-args native-clauses)
  (let ((sys (pkg-find-clause "system-libs" native-clauses)))
    (if (not sys)
        ()
        (let ((os-clause (pkg-find-clause (pkg-current-os) sys)))
          (if (if os-clause (pair? (car os-clause)) #f)
              (pkg-system-lib-flags (car os-clause))
              ())))))

(define (pkg-runtime-files path)
  (let ((forms (parse-source-file path)))
    (if (if (null? forms) #t (not (raw-form? (car forms) "package")))
        ()
        (let* ((base (path-dir path))
               (clauses (cdr (car forms)))
               (native (pkg-find-clause "native" clauses)))
          (if (if native (pkg-section-active? native) #f)
              (let ((rt (pkg-find-clause "runtime-files" native)))
                (if rt
                    (let ((os-clause (pkg-find-clause (pkg-current-os) rt)))
                      (if (if os-clause (pair? (car os-clause)) #f)
                          (let loop ((xs (car os-clause)) (acc ()))
                            (if (null? xs)
                                (rev acc)
                                (loop (cdr xs)
                                  (if (datum-string? (car xs))
                                      (cons (pkg-resolve-path base
                                              (datum-string-text (car xs)))
                                            acc)
                                      acc))))
                          ()))
                    ()))
              ())))))

(define (package-meta-schema-version path)
  (let ((forms (parse-source-file path)))
    (if (if (null? forms) #t (not (raw-form? (car forms) "package")))
        0
        (let ((ver (pkg-find-clause "schema-version" (cdr (car forms)))))
          (if (if ver (number? (car ver)) #f) (car ver) 1)))))

(define (package-meta-link-args path mode)
  (let ((forms (parse-source-file path)))
    (if (if (null? forms) #t (not (raw-form? (car forms) "package")))
        (fatal (string-append "malformed package.meta: " path))
        (let* ((base (path-dir path))
               (clauses (cdr (car forms)))
               (native (pkg-find-clause "native" clauses)))
          (if (if native (pkg-section-active? native) #f)
              (append
                (pkg-prebuilt-args native base mode)
                (pkg-system-libs-args native))
              ())))))

(define (package-meta-all-link-args paths mode)
  (if (null? paths)
      ()
      (append (package-meta-link-args (car paths) mode)
              (package-meta-all-link-args (cdr paths) mode))))
