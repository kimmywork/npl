(import (scheme base) (scheme file) (scheme read) (scheme process-context) (scheme write)
        (npl platform) (npl process) (only (npl fs) copy-file make-directory* delete-directory* path-join)
        (only (npl string) string-contains string-replace)
        (only (npl test util) read-text-file write-text with-environment))
(define work (make-temporary-directory))
(define (tmp name) (path-join work name))
(define (source name) (path-join "tests/compiler-checks/p13" name))
(define compiler (or (get-environment-variable "NPLC") "build/bin/nplc"))
(define (command args out)
  (let ((rc (run-process* args #f out #f))) (unless (zero? rc) (error "command failed" args rc))))
(define (build . args)
  (command (append (list compiler "--stdlib-root" (or (get-environment-variable "NPL_STDLIB_ROOT") "lib")) args) #f))
(define (check-output args expected)
  (command args (tmp "out"))
  (unless (equal? expected (read-text-file (tmp "out"))) (error "unexpected output" args (read-text-file (tmp "out")))))
(define (edit-file input output before after)
  (let* ((text (read-text-file input)) (pos (string-contains text before)))
    (unless pos (error "edit target missing" before input))
    (write-text output (string-replace text after pos (+ pos (string-length before))))))
(define (iface file)
  (let* ((meta (call-with-input-file file read)) (field (assq 'iface-hash (cdr meta))))
    (unless (and field (string? (cadr field))) (error "missing interface hash" file)) (cadr field)))
(define (library name input)
  (build "-c" "-I" (tmp "iface") "--nplm-out" (tmp (string-append "iface/my/" name ".nplm"))
         "-o" (tmp (string-append name ".o")) input))
(define (diamond)
  (make-directory* (tmp "iface/my"))
  (for-each (lambda (name) (library name (source (string-append "src/my/" name ".sld")))) '("base" "a" "b"))
  (build "-c" "-I" (tmp "iface") "-o" (tmp "main.o") (source "src/main.scm"))
  (let ()
    (define (link options expected)
      (apply build (append options (map tmp '("main.o" "base.o" "a.o" "b.o")) (list "-o" (tmp "app"))))
      (with-environment "NPL_GC_VERIFY" "100" (lambda () (check-output (list (tmp "app")) expected))))
    (link '() "init-count=1\npt?=#t\ncheck-pt=45\nb-total=46\nwith-secret=1023\na-scaled=30\n")
    (let ((original (iface (tmp "iface/my/a.nplm"))))
      (edit-file (source "src/my/a.sld") (tmp "a.sld") "(* n 10)" "(* n 20)")
      (library "a" (tmp "a.sld"))
      (unless (equal? original (iface (tmp "iface/my/a.nplm"))) (error "private edit changed interface")))
    (link (list "--package-meta" (source "package.meta")) "init-count=1\npt?=#t\ncheck-pt=85\nb-total=86\nwith-secret=1023\na-scaled=60\n")))
(define (macro-helper)
  (define meta (tmp "iface/demo/helper.nplm"))
  (define (compile-helper file)
    (build "-c" "--nplm-out" meta "-o" (tmp "helper.o") file) (iface meta))
  (define (client options)
    (apply build (append options (list "-c" "-I" (tmp "iface") (source "macro_helper/use.scm") "-o" (tmp "use.o"))))
    (apply build (append options (list (tmp "use.o") (tmp "helper.o") "-o" (tmp "use"))))
    (check-output (list (tmp "use")) "43\n"))
  (make-directory* (tmp "iface/demo"))
  (let* ((first (compile-helper (source "macro_helper/helper.sld")))
         (updated (source "macro_helper/updated-helper.sld")))
    (unless (string-contains (read-text-file meta) "(syntax-rules") (error "missing serialized syntax-rules"))
    (let ((second (compile-helper updated)))
      (when (equal? first second) (error "macro and rest arity change left hash unchanged"))
      (client '())
      (edit-file updated (tmp "changed.sld") "(define (secret-add x) (+ x 10))"
                 "(define (secret-add x) (call/cc (lambda (k) (apply k (list (+ x 10))))))")
      (when (equal? second (compile-helper (tmp "changed.sld"))) (error "helper convention change left hash unchanged"))
      (client '("--native=shared")))))
(define (packages)
  (for-each (lambda (src obj) (build "--module" "-c" (source src) "-o" (tmp obj)))
            '("scm_mod/dir1/mod_a.scm" "scm_mod/dir2/mod_b.scm") '("a.o" "b.o"))
  (build "-c" (source "scm_mod/main.scm") "-o" (tmp "main.o"))
  (build (tmp "main.o") (tmp "a.o") (tmp "b.o") "-o" (tmp "app"))
  (check-output (list (tmp "app")) "SCM-MOD-OK\n")
  (for-each (lambda (dir) (make-directory* (tmp dir))) '("assets" "staged"))
  (write-text (tmp "assets/example.txt") "deployment data")
  (copy-file (source "runtime.meta") (tmp "runtime.meta"))
  (build "--package-meta" (tmp "runtime.meta") (tmp "main.o") "-o" (tmp "staged/app"))
  (command (list "cmp" (tmp "assets/example.txt") (tmp "staged/example.txt")) #f)
  (write-text (tmp "unsupported.meta") "(package (schema-version 4))")
  (when (zero? (run-process* (list compiler "--package-meta" (tmp "unsupported.meta") (tmp "main.o") "-o" (tmp "bad")) #f #f (tmp "err")))
    (error "accepted unsupported package schema"))
  (unless (string-contains (read-text-file (tmp "err")) "unsupported package.meta schema-version") (error "missing schema diagnostic"))
  (let ((lib (if (platform-feature? 'darwin) "probe.dylib" "probe.so")))
    (command (list "cc" "-shared" "-fPIC" "-Iruntime" (source "native.c") "-o" (tmp lib)) #f)
    (call-with-output-file (tmp "native.meta") (lambda (port)
      (write `(package (schema-version 2) (native (prebuilt ,@(map (lambda (triple) (list triple (list 'shared lib)))
                  '(darwin-arm64 darwin-x86_64 linux-arm64 linux-x86_64))))) port)))
    (check-output (list (or (get-environment-variable "NPLI") "build/bin/npli") "--package-meta" (tmp "native.meta") (source "eval.scm")) "73\n")))
(define (symbol-identity)
  (make-directory* (tmp "iface/symid"))
  (write-text (tmp "symid-lib.sld")
    (string-append
      "(define-library (symid lib)\n"
      "  (export check-sym check-list check-vec check-kw check-ht check-ht-general)\n"
      "  (import (scheme base) (npl hashtable))\n"
      "  (begin\n"
      "    (define (check-sym s)\n"
      "      (list (eq? s 'on-click) (equal? s 'on-click) (and (memq s '(on-click on-mouse-move)) #t)))\n"
      "    (define (check-list xs)\n"
      "      (and (eq? (car xs) 'on-click) (eq? (cadr xs) 'on-mouse-move)))\n"
      "    (define (check-vec v)\n"
      "      (eq? (vector-ref v 1) 'on-mouse-move))\n"
      "    (define (check-kw k)\n"
      "      (eq? k #:alpha))\n"
      "    (define (check-ht pred)\n"
      "      (let ((ht (make-hash-table pred)))\n"
      "        (hash-table-set! ht 'on-click 42)\n"
      "        (hash-table-ref ht 'on-click)))\n"
      "    (define (check-ht-general pred hash-fn)\n"
      "      (let ((ht (make-hash-table pred hash-fn)))\n"
      "        (hash-table-set! ht 'a 42)\n"
      "        (hash-table-ref ht 'b)))))\n"))
  (write-text (tmp "symid-main.scm")
    (string-append
      "(import (scheme base) (scheme write) (symid lib))\n"
      "(write (list (check-sym 'on-click)\n"
      "             (check-list '(on-click on-mouse-move))\n"
      "             (check-vec #(foo on-mouse-move))\n"
      "             (check-kw #:alpha)\n"
      "             (check-ht eq?)\n"
      "             (check-ht equal?)))\n"
      "(newline)\n"))
  (write-text (tmp "shadow-eq.scm")
    (string-append
      "(import (except (scheme base) eq?) (scheme write) (symid lib))\n"
      "(define (eq? a b) #t)\n"
      "(write (check-ht-general eq? (lambda (_) 0)))\n"
      "(newline)\n"))
  (build "-c" "-I" (tmp "iface") "--nplm-out" (tmp "iface/symid/lib.nplm")
         "-o" (tmp "symid-lib.o") (tmp "symid-lib.sld"))
  (build "-I" (tmp "iface") (tmp "symid-main.scm") (tmp "symid-lib.o")
         "-o" (tmp "symid-app"))
  (check-output (list (tmp "symid-app")) "((#t #t #t) #t #t #t 42 42)\n")
  (build "-I" (tmp "iface") (tmp "shadow-eq.scm") (tmp "symid-lib.o") "-o" (tmp "shadow-eq-app"))
  (check-output (list (tmp "shadow-eq-app")) "42\n"))
(define (global-relocation)
  (make-directory* (tmp "iface/relocation"))
  (build "-c" "--nplm-out" (tmp "iface/relocation/state.nplm")
         "-o" (tmp "gc-state.o") (source "gc-roots/state.sld"))
  (build "-c" "-I" (tmp "iface") "-o" (tmp "gc-main.o") (source "gc-roots/main.scm"))
  (command (list "cc" "-O2" "-Iruntime" "-c" (source "gc-roots/native.c")
                 "-o" (tmp "gc-native.o")) #f)
  (build (tmp "gc-main.o") (tmp "gc-state.o") (tmp "gc-native.o") "-o" (tmp "gc-app"))
  (with-environment "NPL_GC_VERIFY" "10"
    (lambda ()
      (with-environment "NPL_GC_NURSERY_BYTES" "4096"
        (lambda () (check-output (list (tmp "gc-app")) "GC-ROOT-MODULE-OK\n"))))))

(dynamic-wind (lambda () #f)
              (lambda () (diamond) (macro-helper) (packages) (symbol-identity)
                (global-relocation) (display "p13 PASS\n"))
              (lambda () (delete-directory* work)))
