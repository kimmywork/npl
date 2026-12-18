(define *test-ignored-dirs* '(".git" ".npl" "build" "target" "external"))

(define (path-within-root? candidate root-real)
  (let ((resolved (guard (err (else #f)) (fs-realpath candidate))))
    (and resolved
         (or (string=? resolved root-real)
             (let ((rlen (string-length root-real)))
               (and (> (string-length resolved) rlen)
                    (string=? (substring resolved 0 rlen) root-real)
                    (path-separator? (string-ref resolved rlen))))))))

(define (discover-package-tests-and-subpackages root-dir)
  (let ((root-real (fs-realpath root-dir))
        (tests '())
        (sub-packages '()))
    (define (walk dir in-test-dir? top?)
      (let ((entries (guard (err (else '()))
                       (list-sort string<? (fs-list-directory dir)))))
        (for-each
          (lambda (name)
            (let ((full (path-join dir name)))
              (cond
                ((member name *test-ignored-dirs*) #f)
                ((and (fs-symlink? full) (not (path-within-root? full root-real))) #f)
                ((fs-directory? full)
                 (let ((nested-meta (path-join full "package.meta")))
                   (if (and (not top?) (fs-file? nested-meta) (schema-three? nested-meta))
                       (set! sub-packages (cons full sub-packages))
                       (walk full (or in-test-dir? (string=? name "test") (string=? name "tests")) #f))))
                ((and in-test-dir? (fs-file? full) (string-suffix? "_test.scm" name))
                 (set! tests (cons full tests))))))
          entries)))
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

(define (run-single-test path)
  (let ((status (run-process (list (sdk-tool "npli") path) #f)))
    (cons path status)))

(define (run-package-test-suite project root-dir jobs link-mode)
  (let* ((explicit (if project (package-tests (project-root project)) '()))
         (scan (discover-package-tests-and-subpackages root-dir))
         (discovered (car scan))
         (sub-dirs (cdr scan))
         (tests (merge-dedupe-tests explicit discovered)))
    (if (null? tests)
        (cons '() sub-dirs)
        (let ((results
                (in-project project link-mode #f
                  (lambda ()
                    (parallel-map-jobs jobs run-single-test tests)))))
          (cons results sub-dirs)))))

(define (test-command args manifest mode jobs link-mode)
  (let ((include-sub? #f)
        (effective-jobs jobs)
        (effective-link link-mode))
    (define (bad-option opt name arg . seeds)
      (if (and (string? name) (string=? name "reconfigure"))
          (error "--reconfigure is only valid for npl build")
          (error "unknown test option" name)))
    (define (bad-operand operand . seeds)
      (error "unexpected argument to npl test" operand))
    (args-fold args
      (list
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
    (let* ((cwd (fs-current-directory))
           (project (project-at cwd manifest mode))
           (root-dir (if project (package-root (project-root project)) cwd))
           (first-run (run-package-test-suite project root-dir effective-jobs effective-link))
           (all-results (car first-run))
           (sub-dirs (cdr first-run)))
      (when include-sub?
        (let loop ((pending sub-dirs))
          (unless (null? pending)
            (let* ((sub-dir (car pending))
                   (sub-meta (path-join sub-dir "package.meta"))
                   (sub-project (resolve-project sub-meta mode))
                   (sub-run (run-package-test-suite sub-project sub-dir effective-jobs effective-link)))
              (set! all-results (append all-results (car sub-run)))
              (loop (append (cdr sub-run) (cdr pending)))))))
      (if (null? all-results)
          (begin
            (display "no test found\n" (current-error-port))
            1)
          (let ((passed 0) (failed 0))
            (for-each
              (lambda (res)
                (let ((path (car res)) (status (cdr res)))
                  (if (zero? status)
                      (begin
                        (set! passed (+ passed 1))
                        (display (string-append "PASS " path "\n")))
                      (begin
                        (set! failed (+ failed 1))
                        (display (string-append "FAIL (" (number->string status) ") " path "\n")
                                 (current-error-port))))))
              all-results)
            (display (string-append "test summary: "
                                    (number->string passed) " passed, "
                                    (number->string failed) " failed, "
                                    (number->string (+ passed failed)) " total\n"))
            (if (zero? failed) 0 1))))))
