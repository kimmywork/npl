(define *test-ignored-dirs* '(".git" ".npl" "build" "target" "external"))

(define (path-within-root? candidate root-real)
  (let ((resolved (guard (err (else #f)) (fs-realpath candidate))))
    (and resolved
         (or (string=? resolved root-real)
             (let ((rlen (string-length root-real)))
               (and (> (string-length resolved) rlen)
                    (string=? (substring resolved 0 rlen) root-real)
                    (path-separator? (string-ref resolved rlen))))))))

(define (safe-schema-three? meta-path)
  (guard (err (else #f))
    (schema-three? meta-path)))

(define (discover-package-tests-and-subpackages root-dir)
  (let ((root-real (fs-realpath root-dir))
        (visited-dirs '())
        (tests '())
        (sub-packages '()))
    (define (walk dir in-test-dir? top?)
      (let* ((dir-real (fs-realpath dir))
             (ctx? (if in-test-dir? #t #f))
             (visit-key (cons dir-real ctx?)))
        (unless (or (member visit-key visited-dirs)
                    (and (not ctx?) (member (cons dir-real #t) visited-dirs)))
          (set! visited-dirs (cons visit-key visited-dirs))
          (let ((entries (list-sort string<? (fs-list-directory dir))))
            (for-each
              (lambda (name)
                (let ((full (path-join dir name)))
                  (cond
                    ((member name *test-ignored-dirs*) #f)
                    ((and (fs-symlink? full) (not (path-within-root? full root-real))) #f)
                    ((fs-directory? full)
                     (let ((nested-meta (path-join full "package.meta")))
                       (if (and (not top?) (fs-file? nested-meta) (safe-schema-three? nested-meta))
                           (set! sub-packages (cons full sub-packages))
                           (walk full (or in-test-dir? (string=? name "test") (string=? name "tests")) #f))))
                    ((and in-test-dir? (fs-file? full)
                          (or (string-suffix? "_test.scm" name) (string-suffix? "-test.scm" name)))
                     (set! tests (cons full tests))))))
              entries)))))
    (walk root-dir #f #t)
    (cons (list-sort string<? tests)
          (list-sort string<? sub-packages))))

(define (merge-dedupe-tests explicit discovered)
  (let ((seen '()) (out '()))
    (define (add! path)
      (let ((real (guard (err (else (absolute path))) (fs-realpath path))))
        (unless (member real seen)
          (set! seen (cons real seen))
          (set! out (cons path out)))))
    (for-each add! explicit)
    (for-each add! discovered)
    (reverse out)))

(define (run-single-test project link-mode meta-args path profile-backend)
  (cons path
    (if (equal? profile-backend "nplc")
        (with-work
          (lambda (work)
            (let* ((binary (path-join work (executable-name "test")))
                   (status (run-process (append (list (sdk-tool "nplc") "--profile")
                                            (compiler-options project #f link-mode)
                                            (list path "-o" binary)) #f)))
              (if (zero? status) (run-process (list binary) #f) status))))
        (run-process (append (list (sdk-tool "npli"))
                             (if profile-backend '("--profile") '())
                             meta-args (list path)) #f))))

(define (run-package-test-suite project root-dir jobs link-mode profile-backend)
  (let* ((explicit (if project (package-tests (project-root project)) '()))
         (scan (discover-package-tests-and-subpackages root-dir))
         (discovered (car scan))
         (sub-dirs (cdr scan))
         (tests (merge-dedupe-tests explicit discovered))
         (meta-args (npli-package-meta-args project link-mode)))
    (if (null? tests)
        (cons '() sub-dirs)
        (let ((results
                (in-project project link-mode #f
                  (lambda ()
                    (parallel-map-jobs jobs
                      (lambda (p) (run-single-test project link-mode meta-args p profile-backend))
                      tests)))))
          (cons results sub-dirs)))))

(define (collect-package-tests project root-dir jobs link-mode profile-backend include-sub? mode)
  (let* ((first (run-package-test-suite project root-dir jobs link-mode profile-backend)))
    (let loop ((pending (if include-sub? (cdr first) '())) (results (car first)))
      (if (null? pending)
          results
          (let* ((sub-dir (car pending))
                 (sub-meta (path-join sub-dir "package.meta"))
                 (sub-project (resolve-project sub-meta mode))
                 (sub-run (run-package-test-suite sub-project sub-dir jobs link-mode profile-backend)))
            (loop (append (cdr sub-run) (cdr pending)) (append results (car sub-run))))))))

(define (summarize-package-tests all-results)
  (if (null? all-results)
      (begin (display "no test found\n" (current-error-port)) 1)
      (let ((passed 0) (failed 0))
        (for-each
          (lambda (res)
            (let ((path (car res)) (status (cdr res)))
              (if (zero? status)
                  (begin (set! passed (+ passed 1)) (display (string-append "PASS " path "\n")))
                  (begin (set! failed (+ failed 1))
                         (display (string-append "FAIL (" (number->string status) ") " path "\n")
                                  (current-error-port))))))
          all-results)
        (display (string-append "test summary: "
                                (number->string passed) " passed, "
                                (number->string failed) " failed, "
                                (number->string (+ passed failed)) " total\n"))
        (if (zero? failed) 0 1))))

(define (coverage-source-modules dir)
  (let ((modules '()))
    (directory-walk dir
      (lambda (path stat)
        (when (and stat (eq? (fs-stat-type stat) 'file) (string-suffix? ".sld" path))
          (set! modules (cons path modules)))))
    (list-sort string<? modules)))

(define (coverage-test-source-dir root source)
  (let* ((chosen (or source (cond ((fs-directory? (path-join root "lib")) "lib")
                                   ((fs-directory? (path-join root "src")) "src")
                                   (else #f))))
         (dir (and chosen (fs-realpath (if (path-absolute? chosen) chosen
                                           (path-join root chosen))))))
    (when (and chosen (not (and dir (fs-directory? dir) (path-within-root? dir root))))
      (error "coverage source directory must be within the project" chosen))
    (cons dir
      (if (or (not dir) (string=? dir root))
          "." (substring dir (+ 1 (string-length root)) (string-length dir))))))

(define (coverage-test-raw work prefix)
  (filter-map (lambda (name)
                (if (and (string-prefix? prefix name) (string-suffix? ".nplprofraw" name))
                    (path-join work name) #f))
              (list-sort string<? (fs-list-directory work))))

(define (coverage-test-maps project link-mode work dir)
  (when dir
    (in-project project link-mode #f
      (lambda ()
        (let loop ((modules (coverage-source-modules dir)) (index 0))
          (unless (null? modules)
            (let* ((module (car modules))
                   (map-path (path-join work (string-append "map-" (number->string index) ".nplprofraw"))))
              (with-variable "NPL_PROFILE_OUT" map-path
                (lambda ()
                  (checked (append (list (sdk-tool "nplc") "--emit=profile-map")
                                   (compiler-options project #f link-mode) (list module)) #f)))
              (unless (file-exists? map-path)
                (error "coverage: compiler did not write a profile map" module))
              (loop (cdr modules) (+ index 1)))))))))

(define (with-coverage-environment variables thunk)
  (if (null? variables)
      (thunk)
      (with-variable (caar variables) (cdar variables)
        (lambda () (with-coverage-environment (cdr variables) thunk)))))

(define (finish-coverage-tests project root link-mode work scope ignore output results)
  (let ((status (summarize-package-tests results))
        (raw (coverage-test-raw work "run-")))
    (cond
      ((null? results) status)
      ((and (zero? status) (< (length raw) (length results)))
       (error "coverage: one or more test processes did not write a profile"))
      ((null? raw) status)
      (else
       (coverage-test-maps project link-mode work (car scope))
       (coverage-write-merged (coverage-merge (append raw (coverage-test-raw work "map-")) #f) output)
       (coverage-report-command
         (cons output (append-map (lambda (rule) (list "--ignore" rule)) ignore)) root)
       status))))

(define (run-tests-with-coverage project root link-mode source ignore output run)
  (let* ((root (fs-realpath root)) (scope (coverage-test-source-dir root source)))
    (with-work
      (lambda (work)
        (with-coverage-environment
          (list (cons "NPL_PROFILE_ROOT" root)
                (cons "NPL_PROFILE_SOURCE_DIR" (cdr scope))
                (cons "NPL_PROFILE_IGNORE" (string-join ignore "\n"))
                (cons "NPL_ENABLE_PROFILING" "1")
                (cons "NPL_PROFILE_OUT" (path-join work "run-%p.nplprofraw")))
          (lambda () (finish-coverage-tests project root link-mode work scope ignore output (run))))))))

(define (test-command args manifest mode jobs link-mode)
  (let ((include-sub? #f)
        (effective-jobs jobs)
        (effective-link link-mode)
        (coverage? #f)
        (backend #f)
        (output #f)
        (source #f)
        (ignore '()))
    (define (bad-option opt name arg . seeds)
      (if (and (string? name) (string=? name "reconfigure"))
          (error "--reconfigure is only valid for npl build")
          (error "unknown test option" name)))
    (define (bad-operand operand . seeds)
      (error "unexpected argument to npl test" operand))
    (args-fold args
      (list
        (option '("coverage") #f #f (lambda (opt name arg) (set! coverage? #t) (values)))
        (option '("coverage-out") #t #f (lambda (opt name arg) (set! output arg) (values)))
        (option '("source-dir") #t #f (lambda (opt name arg) (set! source arg) (values)))
        (option '("ignore") #t #f (lambda (opt name arg) (set! ignore (cons arg ignore)) (values)))
        (option '("backend") #t #f
          (lambda (opt name arg)
            (unless (member arg '("npli" "nplc")) (error "unknown test backend" arg))
            (set! backend arg) (values)))
        (option '("all" "sub-packages") #f #f
          (lambda (opt name arg) (set! include-sub? #t) (values)))
        (option '(#\j "jobs") #t #f
          (lambda (opt name arg)
            (let ((n (and arg (string->number arg))))
              (unless (and (exact-integer? n) (> n 0))
                (error "invalid jobs count" arg))
              (set! effective-jobs n))
            (values)))
        (option '("native") #t #f
          (lambda (opt name arg)
            (set! effective-link (validate-native-link-mode arg))
            (values))))
      bad-option
      bad-operand)
    (when (and (not coverage?) (or backend output source (pair? ignore)))
      (error "--backend, --coverage-out, --source-dir and --ignore require --coverage"))
    (let* ((cwd (fs-current-directory))
           (project (project-at cwd manifest mode))
           (root-dir (if project (package-root (project-root project)) cwd)))
      (define (run)
        (collect-package-tests project root-dir effective-jobs effective-link
                               (and coverage? (or backend "npli")) include-sub? mode))
      (if coverage?
          (run-tests-with-coverage project root-dir effective-link source (reverse ignore)
                                   (absolute (or output "coverage/coverage.nplprofraw")) run)
          (summarize-package-tests (run))))))
