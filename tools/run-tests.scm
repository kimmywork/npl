; NPL test-suite orchestrator.  Replaces the append-only shell lists with a
; fixture manifest, NPL expect runner, and property-suite discovery.  Legacy
; compiler/runtime checks are still shell adapters; they are listed here as
; explicit migration debt, not hidden in a growing shell loop.
(import (scheme base)
        (scheme file)
        (scheme process-context)
        (scheme read)
        (scheme write)
        (only (npl internal primitive) read-file)
        (only (npl util) path-join)
        (npl process)
        (npl platform)
        (npl unix)
        (npl test expect)
        (tools libraries)
        (tools link-modes)
        (tools repl-suites)
        (tools toolchain))

(define ROOT (current-directory))
; Every program the suites spawn is bounded, so a test that loses a wakeup or
; deadlocks fails in two minutes with a message naming it, instead of stalling
; the job until the CI harness timeout. The runner itself is not bounded: it
; arms nothing at its own init and only exports this to children.
(child-process-deadline! 120)

; Guile encodes non-ASCII output according to the locale; keep the gate
; independent of the caller's environment unless NPL_TEST_LC_ALL overrides it.
(if (get-environment-variable "NPL_TEST_LC_ALL")
    (set-environment-variable! "LC_ALL"
                               (get-environment-variable "NPL_TEST_LC_ALL"))
    (set-environment-variable! "LC_ALL"
                               (if (platform-feature? 'darwin)
                                   "en_US.UTF-8"
                                   "C.UTF-8")))
(define NPLC (if (get-environment-variable "NPLC")
                 (get-environment-variable "NPLC")
                 "build/bin/nplc"))
(define NPLI (if (get-environment-variable "NPLI")
                 (get-environment-variable "NPLI")
                 "build/bin/npli"))
(define FAILED 0)
(define SKIP-FIXED-POINT #f)
(define SKIP-LEGACY #f)
(define ONLY-PROPERTIES #f)
(define SELECTED-SUITES '())
(define SHARD-INDEX 1)
(define SHARD-TOTAL 1)

(define VALID-SUITES
  '("fixed-point" "libraries" "runtime" "toolchain" "repl"
    "compiler" "fixtures" "unit" "property"))

(define (report name passed)
  (display name)
  (if passed
      (display " PASS")
      (begin
        (display " FAIL")
        (set! FAILED (+ FAILED 1))))
  (newline)
  (flush-output-port))

(define (run-program name arguments)
  (report name (= (run-process* arguments #f #f #f) 0)))

(define (run-script name script . rest)
  (run-program name (cons "bash" (cons script rest))))

(define (read-manifest)
  (call-with-input-file "tests/fixtures/manifest.scm" read))

(define (fixture-directories)
  (cdr (read-manifest)))

(define (zlib-built?)
  (if (file-exists? "build/lib/npl/native/libnpl_demo_zlib.so") #t
      (file-exists? "build/lib/npl/native/libnpl_demo_zlib.dylib")))

; The optional GPU UI package needs wgpu-native; nplc links its static
; archive, so skip its unit tests when the package was not built.
(define (ui-built?)
  (if (file-exists? "build/lib/npl/native/libnpl_ui.a") #t
      (file-exists? "build/lib/npl/native/libnpl_ui.lib")))

(define (ui-unit-test? name)
  (if (>= (string-length name) 3)
      (string=? (substring name 0 3) "ui_")
      #f))

(define (run-fixture name)
  (if (if (string=? name "native-zlib") (not (zlib-built?)) #f)
      (begin
        (display "R7RS ")
        (display name)
        (display " SKIP (zlib not built)")
        (newline)
        (flush-output-port))
      (begin
        (display "R7RS ")
        (display name)
        (newline)
        (flush-output-port)
        (if (run-fixture-directory (path-join "tests/fixtures" name)
                                   NPLC NPLI)
            (begin (display "  PASS") (newline) (flush-output-port))
            (begin
              (display "  FAIL")
              (newline)
              (flush-output-port)
              (set! FAILED (+ FAILED 1)))))))

(define (shard-select items)
  (if (= SHARD-TOTAL 1)
      items
      (let ((target (- SHARD-INDEX 1)))
        (let loop ((rest items) (index 0) (out '()))
          (if (null? rest)
              (reverse out)
              (loop (cdr rest)
                    (+ index 1)
                    (if (= (modulo index SHARD-TOTAL) target)
                        (cons (car rest) out)
                        out)))))))

(define (run-fixtures)
  (let loop ((names (shard-select (fixture-directories))))
    (if (null? names)
        0
        (begin
          (run-fixture (car names))
          (loop (cdr names))))))

(define (run-unit-tests)
  (let ((files (glob "tests/unit/*.scm")))
    (let loop ((rest files))
      (if (null? rest)
          0
          (let* ((path (car rest))
                 (name (path-stem path)))
            (if (if (not (ui-built?)) (ui-unit-test? name) #f)
                (begin
                  (display "unit ")
                  (display name)
                  (display " SKIP (npl_ui not built)")
                  (newline)
                  (flush-output-port)
                  (loop (cdr rest)))
                (let* ((directory (make-temporary-directory))
                       (binary (path-join directory name))
                       (output (path-join directory "out"))
                       (error (path-join directory "err"))
                       (compile (run-process* (list NPLC path "-o" binary)
                                              #f output error))
                       (status (if (= compile 0)
                                   (run-process* (list binary) #f output error)
                                   compile)))
                  (if (= status 0)
                      (begin
                        (report (string-append "unit " name) #t)
                        (display (read-file output)))
                      (begin
                        (display (read-file output))
                        (display (read-file error))
                        (report (string-append "unit " name) #f)))
                  (if (file-exists? binary) (delete-file binary))
                  (if (file-exists? output) (delete-file output))
                  (if (file-exists? error) (delete-file error))
                  (delete-directory directory)
                  (loop (cdr rest)))))))))

(define (run-properties)
  (let ((files (glob "tests/property/*.scm")))
    (let loop ((rest files))
      (if (null? rest)
          0
          (let* ((path (car rest))
                 (name (path-stem path))
                 (directory (make-temporary-directory))
                 (binary (path-join directory name))
                 (output (path-join directory "out"))
                 (error (path-join directory "err"))
                 (compile (run-process* (list NPLC path "-o" binary)
                                        #f output error))
                 (status (if (= compile 0)
                             (run-process* (list binary) #f output error)
                             compile)))
            (if (= status 0)
                (report (string-append "property " name) #t)
                (begin
                  (display "--- property output: ") (display path)
                  (newline)
                  (display (read-file output))
                  (display (read-file error))
                  (report (string-append "property " name) #f)))
            (if (file-exists? binary) (delete-file binary))
            (if (file-exists? output) (delete-file output))
            (if (file-exists? error) (delete-file error))
            (delete-directory directory)
            (loop (cdr rest)))))))

(define (path-stem path)
  (let* ((slash (let loop ((index (- (string-length path) 1)))
                  (if (< index 0)
                      0
                      (if (char=? (string-ref path index) #\/)
                          (+ index 1)
                          (loop (- index 1))))))
         (name (substring path slash (string-length path)))
         (dot (let loop ((index (- (string-length name) 1)))
                (if (< index 0)
                    (string-length name)
                    (if (char=? (string-ref name index) #\.)
                        index
                        (loop (- index 1)))))))
    (substring name 0 dot)))

(define (run-fixed-point-suite)
  (if SKIP-FIXED-POINT
      (begin
        (display "current compiler fixed point SKIP\n")
        (flush-output-port))
      (report "current compiler fixed point"
              (check-current-fixed-point ROOT))))

(define (run-libraries-suite)
  (report "library metadata" (check-libraries ROOT))
  (report "duplicate definitions" (check-duplicate-definitions ROOT))
  (report "export origins" (check-export-origins ROOT))
  (report "library test coverage" (check-library-test-coverage ROOT))
  ; The checker's own tests import (tools libraries) from the checkout
  ; root, which npli resolves from the working directory.
  (run-program "library checker tests" (list NPLI "tools/libraries-tests.scm")))

(define (run-runtime-suite)
  (report "runtime threads" (check-runtime-threads ROOT))
  (report "runtime GC" (check-gc ROOT))
  (report "exact numeric substrate" (check-numeric-reference ROOT)))

(define (run-toolchain-suite)
  (report "native link modes" (check-link-modes ROOT NPLC))
  (report "unified nplc driver" (check-driver ROOT))
  (report "install layout" (check-install ROOT))
  (run-program "CI change classifier tests"
               (list NPLI "tools/ci-changes-tests.scm"))
  (run-script "relay orchestration" "tools/check_relay_scripts.sh"))

(define (run-repl-suite)
  (report "npli REPL and scripts" (check-repl-suites ROOT NPLC NPLI))
  (report "core semantic consistency" (check-core-consistency ROOT)))

(define (run-compiler-suite)
  (run-script "full compiler language"
              "tools/check_full_compiler.sh" "--skip-runtime-tests"))

(define (suite-selected? name)
  (if (null? SELECTED-SUITES)
      (cond
        ((string=? name "fixed-point") (not SKIP-LEGACY))
        ((string=? name "libraries") (not SKIP-LEGACY))
        ((string=? name "runtime") (not SKIP-LEGACY))
        ((string=? name "toolchain") (not SKIP-LEGACY))
        ((string=? name "repl") (not SKIP-LEGACY))
        ((string=? name "compiler") (not SKIP-LEGACY))
        ((string=? name "fixtures") (not ONLY-PROPERTIES))
        ((string=? name "unit") (not ONLY-PROPERTIES))
        ((string=? name "property") #t)
        (else #f))
      (if (member name SELECTED-SUITES) #t #f)))

(define (parse-shard spec)
  (let ((slash (let loop ((index 0))
                 (cond
                   ((= index (string-length spec)) #f)
                   ((char=? (string-ref spec index) #\/) index)
                   (else (loop (+ index 1)))))))
    (if (not slash)
        #f
        (let ((left (string->number (substring spec 0 slash)))
              (right (string->number
                       (substring spec (+ slash 1) (string-length spec)))))
          (if (if (integer? left)
                  (if (integer? right)
                      (if (exact? left)
                          (if (exact? right)
                              (if (>= left 1)
                                  (if (>= right 1) (<= left right) #f)
                                  #f)
                              #f)
                          #f)
                      #f)
                  #f)
              (cons left right)
              #f)))))

(define (usage-error message)
  (if message
      (begin
        (display "run-tests.scm: " (current-error-port))
        (display message (current-error-port))
        (newline (current-error-port))))
  (display "usage: run-tests.scm [--suite NAME]... [--shard K/N] [--skip-current-fixed-point] [--skip-legacy] [--properties-only]"
           (current-error-port))
  (newline (current-error-port))
  (exit 2))

(define (main)
  (let ((arguments (cdr (command-line))))
    (let loop ((rest arguments))
      (cond
        ((null? rest) #t)
        ((string=? (car rest) "--skip-current-fixed-point")
         (set! SKIP-FIXED-POINT #t)
         (loop (cdr rest)))
        ((string=? (car rest) "--skip-legacy")
         (set! SKIP-LEGACY #t)
         (loop (cdr rest)))
        ((string=? (car rest) "--properties-only")
         (set! SKIP-LEGACY #t)
         (set! ONLY-PROPERTIES #t)
         (loop (cdr rest)))
        ((string=? (car rest) "--suite")
         (if (null? (cdr rest))
             (usage-error "--suite requires a suite name")
             (let ((name (car (cdr rest))))
               (if (member name VALID-SUITES)
                   (begin
                     (set! SELECTED-SUITES (cons name SELECTED-SUITES))
                     (loop (cdr (cdr rest))))
                   (usage-error (string-append "unknown suite: " name))))))
        ((string=? (car rest) "--shard")
         (if (null? (cdr rest))
             (usage-error "--shard requires K/N")
             (let ((parsed (parse-shard (car (cdr rest)))))
               (if parsed
                   (begin
                     (set! SHARD-INDEX (car parsed))
                     (set! SHARD-TOTAL (cdr parsed))
                     (loop (cdr (cdr rest))))
                   (usage-error (string-append "invalid shard: " (car (cdr rest))))))))
        (else
         (usage-error (string-append "unknown option: " (car rest)))))))
  (if (suite-selected? "fixed-point") (run-fixed-point-suite))
  (if (suite-selected? "libraries") (run-libraries-suite))
  (if (suite-selected? "runtime") (run-runtime-suite))
  (if (suite-selected? "toolchain") (run-toolchain-suite))
  (if (suite-selected? "repl") (run-repl-suite))
  (if (suite-selected? "compiler") (run-compiler-suite))
  (if (suite-selected? "fixtures") (run-fixtures))
  (if (suite-selected? "unit") (run-unit-tests))
  (if (suite-selected? "property") (run-properties))
  (if (= FAILED 0)
      (begin
        (display "all suites: PASS")
        (newline)
        (flush-output-port)
        (exit 0))
      (begin
        (display "suite failures: ")
        (display FAILED)
        (newline)
        (flush-output-port)
        (exit 1))))

(main)
