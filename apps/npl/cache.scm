(define (file-inputs directory)
  (let ((files '()))
    (directory-walk directory
      (lambda (path stat)
        (when (fs-file? path) (set! files (cons path files)))))
    (map (lambda (path) (list path (sha256 path))) (list-sort string<? files))))

(define (environment-value name)
  (let ((value (get-environment-variable name)))
    (and value (not (string=? value "")) value)))

(define (qbe-external-path)
  (let ((configured (get-environment-variable "NPL_QBE")))
    (if (and configured (not (string=? configured "")))
        configured
        (let ((installed (sdk-path "libexec/npl/qbe")))
          (if (fs-exists? installed) installed "qbe")))))

(define (qbe-backend-fingerprint)
  (let ((configured (get-environment-variable "NPL_QBE"))
        (external (environment-value "NPL_QBE_EXTERNAL")))
    (if (or configured (and external (string=? external "1")))
        (let ((path (qbe-external-path)))
          (list 'external path
                (if (fs-file? path) (sha256 path) #f)))
        (list 'embedded))))

(define (cache-toolchain compiler cc)
  (list (sha256 compiler)
        (qbe-backend-fingerprint)
        (sha256 (sdk-path "lib/npl/libnpl_runtime.a"))
        (capture (list cc "--version")) (capture (list cc "-dumpmachine"))
        (file-inputs (sdk-path "lib/npl/native"))
        (file-inputs (sdk-path "include/npl"))))

(define (module-artifacts directory)
  (map (lambda (name) (path-join directory name)) '("unit.o" "unit.nplm")))

(define (dependency-input-path input)
  (if (and (pair? input)
           (or (eq? (car input) 'source) (eq? (car input) 'interface)))
      (cdr input)
      input))

(define (dependency-source-input? input)
  (if (and (pair? input) (eq? (car input) 'source)) #t
      (if (and (pair? input) (eq? (car input) 'interface)) #f #t)))

(define (dependency-source-inputs inputs)
  (if (null? inputs)
      '()
      (let ((rest (dependency-source-inputs (cdr inputs))))
        (if (dependency-source-input? (car inputs))
            (cons (car inputs) rest)
            rest))))

(define (verified-module? directory key)
  (let ((manifest (path-join directory "manifest")) (files (module-artifacts directory)))
    (and (fs-file? manifest) (every fs-file? files)
         (guard (problem (else #f))
           (equal? (read-datum-file manifest) (cons key (map sha256 files)))))))

(define (build-module root key name source compiler options interfaces)
  (let ((destination (path-join root key)))
    (unless (verified-module? destination key)
      (with-stage root
        (lambda (stage)
          (let* ((files (module-artifacts stage)) (object (car files)) (interface (cadr files)))
            (display (string-append "compile " name "\n") (current-error-port))
            (checked (append (list compiler) options
                             (list "-I" interfaces "-c" source "-o" object "--nplm-out" interface)) #f)
            (write-datums (path-join stage "manifest") (list (cons key (map sha256 files))))
            (cond
              ((verified-module? destination key) #t)
              ((fs-exists? destination)
               (error "invalid cache entry; remove it before rebuilding" destination))
              (else
                (guard (problem (else (unless (verified-module? destination key) (raise problem))))
                  (fs-rename stage destination))))))))
    (module-artifacts destination)))

(define (read-dependencies compiler options source work)
  (let ((file (path-join work "dependencies")))
    (checked (append (list compiler) options (list "--emit=deps" source)) file)
    (let loop ((records (call-with-input-file file read-data))
               (graph '()) (availability '()))
      (if (null? records)
          (cons (reverse graph) availability)
          (let ((record (car records)))
            (if (and (list? record) (pair? record)
                     (eq? (car record) 'npl-cond-expand-availability))
                (begin
                  (unless (and (= (length record) 2) (list? (cadr record)))
                    (error "invalid cond-expand availability report" record))
                  (loop (cdr records) graph (cadr record)))
                (loop (cdr records) (cons record graph) availability)))))))

(define (build-with-modules compiler options source output)
  (with-work
    (lambda (work)
      (let* ((cc (environment "NPL_CC" (environment "CC" "cc")))
             (toolchain (cache-toolchain compiler cc))
             (interfaces (path-join work "interfaces"))
             (dependencies (read-dependencies compiler options source work))
             (graph (car dependencies))
             (availability (cdr dependencies))
             (root (path-join (npl-home) "cache/build"
                              (hash-datum
                                (list 'modules-v2 toolchain options availability))))
             (objects '()) (digests '()))
        (make-directory* interfaces)
        (if (pair? availability)
            (checked (append (list compiler) options (list source "-o" output)) #f)
            (begin
              (for-each
                (lambda (row)
                  (let* ((name (car row)) (files (cadr row)) (imports (caddr row))
                         (source-files (dependency-source-inputs files)))
                    (when (pair? files)
                      (unless (and (not (path-absolute? name)) (every component? (path-split name)))
                        (error "invalid module name" name))
                      (let* ((deps (filter-map (lambda (dependency) (assoc dependency digests)) imports))
                             (inputs
                               (map (lambda (input)
                                      (let ((path (dependency-input-path input)))
                                        (list (if (dependency-source-input? input) 'source 'interface)
                                              path (sha256 path))))
                                    files))
                             (key (hash-datum (list name inputs deps))))
                        (if (pair? source-files)
                            (let* ((artifacts
                                     (build-module root key name
                                       (dependency-input-path (car source-files))
                                       compiler options interfaces))
                                   (interface (cadr artifacts))
                                   (link (path-join interfaces (string-append name ".nplm"))))
                              (make-directory* (path-dirname link))
                              (fs-symlink interface link)
                              (set! objects (cons (car artifacts) objects))
                              (set! digests (cons (cons name (sha256 interface)) digests)))
                            (let* ((interface (dependency-input-path (car files)))
                                   (link (path-join interfaces (string-append name ".nplm"))))
                              (make-directory* (path-dirname link))
                              (fs-symlink interface link)
                              (set! digests (cons (cons name (sha256 interface)) digests))))))))
                graph)
              (checked (append (list compiler) options (list "-I" interfaces source "-o" output)
                               (reverse objects)) #f)))))))
