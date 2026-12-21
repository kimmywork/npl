; Unified nplc command line: options, tool and library resolution, and the
; ssa -> asm -> obj/exe stage pipeline. SSA emission itself is program.scm.
;
; SSA to standard output is emitted in-process (this is the relay path). Any
; file-producing build re-runs this executable with --emit=ssa redirected into
; a temporary file, so a failing compilation (which exits) cannot leave the
; driver's temporary directory or a partial output behind.

(define DRIVER-USAGE
"usage: nplc [options] <source.scm>

Output kinds (default exe):
  --emit=ssa        QBE SSA (standard output unless -o is given)
  --emit=bundle     deterministic modular .nplb SSA bundle
  --emit=mir        NPL-MIR (ANF + Join Points, standard output unless -o)
  --emit=profile-map  write a zero-count source map to NPL_PROFILE_OUT
  --emit=asm, -S    assembly
  --emit=obj, -c    object file
  --emit=exe        executable
  --emit-qbe        same as --emit=ssa
  --emit=c-stubs    C stubs for define-c-function (standard output unless -o)
  --emit=c-structs  define-c-struct layout cache (standard output unless -o)

Options:
  -o PATH           output path (default: derived from the source name)
  --keep-temps      keep intermediate files and report their directory
  --stdlib-root DIR standard library root   (env NPL_STDLIB_ROOT)
  --qbe PATH        QBE executable          (env NPL_QBE)
  --cc PATH         C compiler and linker   (env NPL_CC, then CC)
  --runtime PATH    runtime archive         (env NPL_RUNTIME)
                    npl.h for C stubs: env NPL_INCLUDE, else the layout
  -l NAME, -lNAME   link library NAME into the executable
  -L DIR, -LDIR     search DIR for -l libraries
  --native=MODE     native packages: static (default) or shared
                    (env NPL_NATIVE_LINK)
  --strict-r7rs     reject cross-library import/define shadowing
  -I DIR            search DIR for .nplm interfaces (env NPL_IFACE_PATH)
  --module          compile as a separate module (emit .nplm + init fn)
  --emit=deps       list resolved libraries, source files and imports on stdout
  --prune           omit unreachable procedures (default)
  --no-prune        keep unreachable procedures
  --profile         instrument source for execution counts
  --strip-debug     omit debug descriptors for section collection
  -j N, --jobs=N    parallel compilation jobs (default 8, env NPL_JOBS)
  -h, --help        show this help
  --version         show the NPL release version
")

; Configuration slots.
(define DRIVER-KIND 0)
(define DRIVER-OUTPUT 1)
(define DRIVER-SOURCE 2)
(define DRIVER-STDLIB 3)
(define DRIVER-QBE 4)
(define DRIVER-CC 5)
(define DRIVER-RUNTIME 6)
(define DRIVER-KEEP 7)
; Linker arguments (-lNAME, -LDIR), most recent first.
(define DRIVER-LINK 8)
; Internal (--c-stubs-file PATH): the SSA child run also writes the
; define-c-function stubs there, so a build expands the program once.
(define DRIVER-STUBS 9)
(define DRIVER-NATIVE 10)
; Internal (--native-packages-file PATH): the SSA child run records the
; native-package declarations of the expanded program.
(define DRIVER-PACKAGES 11)
(define DRIVER-STRICT-R7RS 12)

; DRIVER-NATIVE is #f until --native is seen or the environment supplies the
; mode; a literal default would hide NPL_NATIVE_LINK.
(define (driver-config)
  (vector "exe" #f #f #f #f #f #f #f () #f #f #f #f))


(define (driver-message text)
  (display "nplc: " (current-error-port))
  (display text (current-error-port))
  (newline (current-error-port)))

(define (driver-error text)
  (driver-message text)
  (exit 2))

(define DRIVER-KINDS '("exe" "obj" "asm" "ssa" "bundle" "mir" "deps" "nplm" "c-stubs" "c-structs" "profile-map"))
(define DRIVER-RESERVED-KINDS '("staticlib" "dylib"))

(define (driver-set-kind! config kind)
  (cond
    ((string-member? kind DRIVER-KINDS)
     (vector-set! config DRIVER-KIND kind))
    ((string-member? kind DRIVER-RESERVED-KINDS)
     (driver-error
       (string-append "--emit=" kind
                      " is not yet supported (see docs/toolchain.md)")))
    (else (driver-error (string-append "unknown output kind: " kind)))))

(define (driver-check-native-mode mode)
  (if (or (string=? mode "static") (string=? mode "shared"))
      mode
      (driver-error (string-append "unknown native link mode: " mode))))

(define (driver-set-native-mode! config mode)
  (vector-set! config DRIVER-NATIVE (driver-check-native-mode mode)))

(define (driver-native-mode config)
  (let ((explicit (vector-ref config DRIVER-NATIVE)))
    (if explicit
        explicit
        (let ((environment (get-environment-variable "NPL_NATIVE_LINK")))
          (if (and environment (> (string-length environment) 0))
              (driver-check-native-mode environment)
              "static")))))

(define (driver-format-opt name)
  (if (char? name)
      (string-append "-" (string name))
      (string-append "--" name)))

(define (driver-require-arg name arg)
  (if arg
      arg
      (driver-error (string-append (driver-format-opt name) " needs a value"))))

(define (driver-slot-opt names slot)
  (option names #t #f
    (lambda (opt name arg config)
      (vector-set! config slot (driver-require-arg name arg))
      config)))

(define (driver-flag-opt names slot)
  (option names #f #f
    (lambda (opt name arg config)
      (vector-set! config slot #t)
      config)))

(define (driver-kind-opt names kind)
  (option names #f #f
    (lambda (opt name arg config)
      (driver-set-kind! config kind)
      config)))

(define (driver-cell-list-opt names target)
  (option names #t #f
    (lambda (opt name arg config)
      (cell-set! target (cons (driver-require-arg name arg) (cell-get target)))
      config)))

(define (driver-link-opt ch prefix)
  (option (list ch) #t #f
    (lambda (opt name arg config)
      (vector-set! config DRIVER-LINK
        (cons (string-append prefix (driver-require-arg name arg))
              (vector-ref config DRIVER-LINK)))
      config)))

(define (driver-options)
  (list
    (option '("version") #f #f
      (lambda (opt name arg config)
        (display "nplc ")
        (display NPL-VERSION)
        (newline)
        (exit 0)))
    (option '(#\h "help") #f #f
      (lambda (opt name arg config)
        (display DRIVER-USAGE)
        (exit 0)))
    (driver-kind-opt '("emit-qbe") "ssa")
    (driver-kind-opt '(#\S) "asm")
    (driver-kind-opt '(#\c) "obj")
    (option '("emit") #t #f
      (lambda (opt name arg config)
        (driver-set-kind! config (driver-require-arg name arg))
        config))
    (driver-flag-opt '("keep-temps") DRIVER-KEEP)
    (driver-slot-opt '(#\o) DRIVER-OUTPUT)
    (driver-slot-opt '("stdlib-root") DRIVER-STDLIB)
    (driver-slot-opt '("qbe") DRIVER-QBE)
    (driver-slot-opt '("cc") DRIVER-CC)
    (driver-slot-opt '("runtime") DRIVER-RUNTIME)
    (driver-slot-opt '("c-stubs-file") DRIVER-STUBS)
    (driver-slot-opt '("native-packages-file") DRIVER-PACKAGES)
    (option '("native") #t #f
      (lambda (opt name arg config)
        (driver-set-native-mode! config (driver-require-arg name arg))
        config))
    (driver-flag-opt '("strict-r7rs") DRIVER-STRICT-R7RS)
    (option '("profile") #f #f
      (lambda (opt name arg config)
        (profile-enable! 'nplc)
        config))
    (driver-link-opt #\l "-l")
    (driver-link-opt #\L "-L")
    (option '("prune") #f #f
      (lambda (opt name arg config)
        (cell-set! PRUNE-FUNCTIONS #t)
        config))
    (option '("no-prune") #f #f
      (lambda (opt name arg config)
        (cell-set! PRUNE-FUNCTIONS #f)
        config))
    (option '("strip-debug") #f #f
      (lambda (opt name arg config)
        (cell-set! OMIT-DESCRIPTORS #t)
        config))
    (option '("module") #f #f
      (lambda (opt name arg config)
        (cell-set! DRIVER-MODULE-FLAG #t)
        config))
    (option '("nplm-out") #t #f
      (lambda (opt name arg config)
        (cell-set! DRIVER-NPLM-OUT (driver-require-arg name arg))
        config))
    (option '(#\j "jobs") #t #f
      (lambda (opt name arg config)
        (driver-set-jobs! (driver-require-arg name arg))
        config))
    (driver-cell-list-opt '(#\I "iface-path") DRIVER-IFACE-PATHS)
    (driver-cell-list-opt '("package-meta") DRIVER-PACKAGE-METAS)))

(define (driver-parse! config arguments)
  (args-fold arguments
    (driver-options)
    (lambda (opt name arg cfg)
      (driver-error (string-append "unknown option " (driver-format-opt name))))
    (lambda (operand cfg)
      (cond
        ((driver-object-file? operand)
         (cell-set! DRIVER-EXTRA-OBJECTS
           (cons operand (cell-get DRIVER-EXTRA-OBJECTS)))
         cfg)
        ((vector-ref cfg DRIVER-SOURCE)
         (driver-error "multiple source files are not supported"))
        (else
         (vector-set! cfg DRIVER-SOURCE operand)
         cfg)))
    config))

; ---------------- tool and library resolution ----------------

(define (driver-environment name)
  (let ((value (get-environment-variable name)))
    (and (string? value) (> (string-length value) 0) value)))

; Installation layout relative to <prefix>/bin/nplc; #f when unknown.
(define (driver-layout relative)
  (let ((self (executable-path)))
    (if self
        (let ((candidate (string-append (path-dir self) "../" relative)))
          (if (file-exists? candidate) candidate #f))
        #f)))

; Explicit option, then environment, then the installation layout.
(define (driver-resolve config slot variable relative)
  (let ((explicit (vector-ref config slot)))
    (if explicit
        explicit
        (let ((environment (driver-environment variable)))
          (if environment
              environment
              (if relative (driver-layout relative) #f))))))

(define (driver-stdlib config)
  (let ((root (driver-resolve config DRIVER-STDLIB
                              "NPL_STDLIB_ROOT" "share/npl/lib")))
    (if root root "lib/")))

(define (driver-windows?)
  (npl_platform_feature "windows"))

(define (driver-qbe config)
  (let ((qbe (driver-resolve config DRIVER-QBE "NPL_QBE"
               (if (driver-windows?) "libexec/npl/qbe.exe" "libexec/npl/qbe"))))
    (if qbe qbe "qbe")))

(define (driver-cc config)
  (let ((cc (driver-resolve config DRIVER-CC "NPL_CC" #f)))
    (if cc cc (let ((fallback (driver-environment "CC")))
                (if fallback fallback
                    (if (driver-windows?) "clang" "cc"))))))

; Directory of npl.h for compiling define-c-function stubs: NPL_INCLUDE,
; then the install layout (the build tree mirrors it).
(define (driver-include config)
  (let ((environment (driver-environment "NPL_INCLUDE")))
    (if environment
        environment
        (let ((layout (driver-layout "include/npl/npl.h")))
          (if layout
              (path-dir layout)
              (driver-error
                "npl.h not found; set NPL_INCLUDE to its directory"))))))

(define (driver-runtime config)
  (let ((runtime (driver-resolve config DRIVER-RUNTIME "NPL_RUNTIME"
                                 "lib/npl/libnpl_runtime.a")))
    (if runtime
        runtime
        (driver-error
          "runtime archive not found; use --runtime or NPL_RUNTIME"))))

; ---------------- output naming ----------------

(define (driver-output config)
  (let ((explicit (vector-ref config DRIVER-OUTPUT))
        (kind (vector-ref config DRIVER-KIND))
        (stem (compiler-path-stem (vector-ref config DRIVER-SOURCE))))
    (cond
      (explicit explicit)
      ((string=? kind "asm") (string-append stem ".s"))
      ((string=? kind "obj") (string-append stem ".o"))
      (else (if (driver-windows?) (string-append stem ".exe") stem)))))

; ---------------- stage pipeline ----------------

(define (driver-delete-if-present path)
  (if (file-exists? path) (delete-file path) #f))

(define (driver-stage-failure stage status)
  (driver-message
    (string-append stage " failed (status " (number->string status) ")"))
  status)

(define (driver-self)
  (let ((self (executable-path)))
    (if self self (driver-error "cannot locate the nplc executable"))))

(define (driver-emit-ssa config ssa stubs packages output)
  (let ((tail (driver-module-child-args config output
                (if (vector-ref config DRIVER-STRICT-R7RS)
                    (cons "--strict-r7rs"
                          (cons (vector-ref config DRIVER-SOURCE) ()))
                    (cons (vector-ref config DRIVER-SOURCE) ())))))
  (let ((status
          (run-process
            (cons (driver-self)
              (cons "--emit=ssa"
                (cons "--stdlib-root"
                  (cons (driver-stdlib config)
                    (cons "--native"
                      (cons (driver-native-mode config)
                        (cons "--c-stubs-file"
                          (cons stubs
                            (cons "--native-packages-file"
                              (cons packages tail))))))))))
            ssa)))
    (if (= status 0)
        0
        (driver-stage-failure "compile" status)))))

(define (driver-compile-stubs config stubs object)
  (let ((status
          (run-process
            (cons (driver-cc config)
              (cons "-std=c99"
                (cons (string-append "-I" (driver-include config))
                  (cons "-c" (cons "-o" (cons object (cons stubs ())))))))
            #f)))
    (if (= status 0) 0 (driver-stage-failure "cc (c stubs)" status))))

; The stub object to link, () when the program declares no C functions
; (the SSA run wrote no stub file), or a failure status.
(define (driver-stub-objects config directory)
  (let ((stubs (string-append directory "/stubs.c"))
        (object (string-append directory "/stubs.o")))
    (if (file-exists? stubs)
        (let ((compiled (driver-compile-stubs config stubs object)))
          (if (= compiled 0) (cons object ()) compiled))
        ())))

(define (driver-object config assembly object)
  (let ((status
          (run-process
            (cons (driver-cc config)
              (cons "-c" (cons "-o" (cons object (cons assembly ())))))
            #f)))
    (if (= status 0) 0 (driver-stage-failure "cc" status))))

(define (driver-native-directory config)
  (let* ((runtime (driver-runtime config))
         (beside (string-append (path-dir runtime) "native"))
         (layout (string-append (path-dir runtime) "../lib/npl/native")))
    (if (if (file-exists? (string-append beside "/native.meta"))
            #t
            (file-exists? (string-append beside "/core.meta")))
        beside
        (if (if (file-exists? (string-append layout "/native.meta"))
                #t
                (file-exists? (string-append layout "/core.meta")))
            layout
            #f))))

; driver-runtime-shared and driver-runtime-slots live in driver-shared.scm.

(define (driver-native-meta-forms path)
  (let ((forms (parse-source-file path)))
    (if (null? forms)
        ()
        (let ((form (car forms)))
          (if (raw-form? form "native-packages")
              (cdr form)
              forms)))))

(define (driver-native-entries directory)
  (let ((path (string-append directory "/native.meta")))
    (if (file-exists? path)
        (let loop ((forms (driver-native-meta-forms path)) (entries ()))
          (if (null? forms)
              (rev entries)
              (let ((form (car forms)))
                (if (raw-form? form "native-package")
                    (let ((parts (cdr form)))
                      (if (not (= (raw-list-count parts 0) 5))
                          (driver-error "malformed native.meta entry"))
                      (let ((name (datum-string-text (car parts)))
                            (tier (car (cdr parts)))
                            (archive (datum-string-text (car (cdr (cdr parts)))))
                            (shared (datum-string-text
                                      (car (cdr (cdr (cdr parts))))))
                            (system (driver-native-system-list
                                      (car (cdr (cdr (cdr (cdr parts))))))))
                        (loop (cdr forms)
                              (cons (cons name
                                          (cons tier
                                                (cons archive
                                                      (cons shared
                                                            (cons system ())))))
                                    entries))))
                    (loop (cdr forms) entries)))))
        (let loop ((forms (parse-source-file
                            (string-append directory "/core.meta")))
                   (entries ()))
          (if (null? forms)
              (rev entries)
              (let ((form (car forms)))
                (if (raw-form? form "core-native")
                    (let ((name (datum-string-text (car (cdr form)))))
                      (loop (cdr forms)
                            (cons (cons name
                                        (cons 'core
                                              (cons (string-append "lib" name ".a")
                                                    (cons #f (cons () ())))))
                                  entries)))
                    (loop (cdr forms) entries))))))))

(define (driver-native-system-list values)
  (if (null? values)
      ()
      (if (not (datum-string? (car values)))
          (driver-error "native.meta system library must be a string")
          (cons (datum-string-text (car values))
                (driver-native-system-list (cdr values))))))

(define (driver-native-system-flags names)
  (if (null? names)
      ()
      (cons (string-append "-l" (car names))
            (driver-native-system-flags (cdr names)))))

(define (driver-native-system-args entry)
  (if entry
      (if (pair? (car (cdr (cdr (cdr (cdr entry))))))
          (driver-native-system-flags
            (car (cdr (cdr (cdr (cdr entry))))))
          ())
      ()))

(define (driver-native-entry name entries)
  (if (null? entries)
      #f
      (if (string=? name (car (car entries)))
          (car entries)
          (driver-native-entry name (cdr entries)))))

(define (driver-split-colon text)
  (let ((sep (if (driver-windows?) 59 58)))
    (let loop ((start 0) (index 0) (parts ()))
      (cond
        ((= index (string-length text))
         (rev (cons (substring text start index) parts)))
        ((= (string-byte-ref text index) sep)
         (loop (+ index 1) (+ index 1)
               (cons (substring text start index) parts)))
        (else (loop start (+ index 1) parts))))))

(define (driver-native-search-directories config)
  (let ((configured (get-environment-variable "NPL_NATIVE_PATH"))
        (primary (driver-native-directory config)))
    (append
      (if primary (cons primary ()) ())
      (if configured
          (let loop ((parts (driver-split-colon configured)) (out ()))
            (if (null? parts)
                (rev out)
                (loop (cdr parts)
                      (if (> (string-length (car parts)) 0)
                          (cons (car parts) out)
                          out))))
          ()))))

(define (driver-file-in-directories directories name)
  (if (null? directories)
      #f
      (let ((path (string-append (car directories) "/" name)))
        (if (file-exists? path)
            path
            (driver-file-in-directories (cdr directories) name)))))

(define (driver-native-static-name entry name)
  (if entry
      (car (cdr (cdr entry)))
      (string-append "lib" name ".a")))

(define (driver-native-shared-name entry name)
  (if entry
      (let ((shared (car (cdr (cdr (cdr entry))))))
        (if shared shared (string-append "lib" name ".dylib")))
      (string-append "lib" name ".dylib")))

(define (driver-native-static-file config entry name)
  (let ((file (driver-native-static-name entry name)))
    (let ((path (driver-file-in-directories
                  (driver-native-search-directories config) file)))
      (if path path
          (driver-error
            (string-append "native package " name
                           " has no static archive (" file ")"))))))

(define (driver-native-shared-file config entry name)
  (let ((pair (driver-resolve-native-shared-pair config entry name)))
    (if pair
        (car pair)
        (let ((file (driver-native-shared-name entry name)))
          (if (string=? file (string-append "lib" name ".dylib"))
              (driver-error
                (string-append "native package " name
                               " has no shared object"))
              (driver-error
                (string-append "native package " name
                               " has no shared object (" file ")")))))))

(define (driver-native-package-names directory)
  (let ((path (string-append directory "/native-packages.meta")))
    (if (not (file-exists? path))
        ()
        (let loop ((forms (parse-source-file path)) (names ()))
          (if (null? forms)
              (rev names)
              (let ((form (car forms)))
                (if (raw-form? form "native-package")
                    (loop (cdr forms)
                          (cons (datum-string-text (car (cdr form))) names))
                    (loop (cdr forms) names))))))))

(define (driver-native-static-args config directory names entries)
  (if (null? names)
      ()
      (let ((entry (driver-native-entry (car names) entries)))
        (append
          (cons (driver-native-static-file config entry (car names))
                (driver-native-system-args entry))
          (driver-native-static-args config directory (cdr names) entries)))))

(define (driver-native-shared-args config names entries)
  (if (null? names)
      ()
      (let ((entry (driver-native-entry (car names) entries)))
        (append
          (cons (driver-native-shared-file config entry (car names))
                (driver-native-system-args entry))
          (driver-native-shared-args config (cdr names) entries)))))

(define (driver-unique-dirs paths)
  (let loop ((rest paths) (seen ()))
    (if (null? rest)
        (rev seen)
        (let ((dir (path-dir (car rest))))
          (if (member dir seen)
              (loop (cdr rest) seen)
              (loop (cdr rest) (cons dir seen)))))))

(define (driver-package-shared-dirs)
  (let manifests ((paths (rev (cell-get DRIVER-PACKAGE-METAS))) (files ()))
    (if (null? paths)
        (driver-unique-dirs files)
        (manifests (cdr paths)
                   (append files (package-meta-shared-files (car paths)))))))

(define (driver-native-rpath-args config)
  (if (driver-windows?)
      ()
      (let ((runtime (driver-runtime-shared config))
            (native (driver-native-directory config))
            (pkg-dirs (driver-package-shared-dirs)))
        (let ((absolute
                (append
                  (cons (path-dir runtime) ())
                  (append
                    (if native (cons native ()) ())
                    pkg-dirs))))
          (if (npl_platform_feature "darwin")
              (append
                (cons "-Wl,-rpath,@loader_path"
                  (cons "-Wl,-rpath,@loader_path/../lib/npl"
                    (cons "-Wl,-rpath,@loader_path/../lib/npl/native" ())))
                (let loop ((rest absolute) (out ()))
                  (if (null? rest)
                      (rev out)
                      (loop (cdr rest)
                            (cons (string-append "-Wl,-rpath,"
                                                 (car rest))
                                  out)))))
              (append
                (cons "-Wl,-rpath,$ORIGIN"
                  (cons "-Wl,-rpath,$ORIGIN/../lib/npl"
                    (cons "-Wl,-rpath,$ORIGIN/../lib/npl/native" ())))
                (let loop ((rest absolute) (out ()))
                  (if (null? rest)
                      (rev out)
                      (loop (cdr rest)
                            (cons (string-append "-Wl,-rpath,"
                                                 (car rest))
                                  out))))))))))

(define (driver-shared-runtime-args config)
  (append (driver-runtime-slots config)
    (cons (driver-runtime-shared config) (driver-native-rpath-args config))))

(define (driver-native-link-args config directory)
  (let ((mode (driver-native-mode config)))
    (let ((native (driver-native-directory config)))
      (let ((names (driver-native-package-names directory))
            (entries (if native (driver-native-entries native) ())))
        (if (string=? mode "shared")
            (append
              (driver-native-shared-args config names entries)
              (driver-shared-runtime-args config))
            (driver-native-static-args config directory names entries))))))

(define (driver-link-extra)
  (cond
    ((npl_platform_feature "darwin")
     (if (cell-get PRUNE-FUNCTIONS) '("-Wl,-dead_strip" "-lm") '("-lm")))
    ((driver-windows?)
     (cons "-lm" (cons "-Wl,-Bstatic"
       (cons "-lpthread"
             (cons "-Wl,-Bdynamic"
                   (cons "-lpsapi" (cons "-lws2_32" ())))))))
    ;; Native programs that evaluate libraries with define-c-primitive need
    ;; the runtime symbols in the executable's dynamic symbol table on ELF;
    ;; -rdynamic is harmless for the other Unix linkers NPL supports.
    (else (if (cell-get PRUNE-FUNCTIONS)
              '("-Wl,--gc-sections" "-ldl" "-rdynamic" "-lm")
              '("-ldl" "-rdynamic" "-lm")))))

(define (driver-link-objects config directory assembly stubs executable)
  (let ((runtime (if (string=? (driver-native-mode config) "static")
                     (cons (driver-runtime config) ())
                     ()))
        (extra (driver-link-extra)))
    (let ((status
            (run-process
              (cons (driver-cc config)
                (cons "-o" (cons executable
                  (cons assembly
                    (append stubs
                      (append (driver-extra-link-args config)
                        (append
                          (rev-into (vector-ref config DRIVER-LINK) ())
                        (append
                            (driver-native-link-args config directory)
                            (append runtime extra)))))))))
              #f)))
      (if (= status 0)
          (begin
            (driver-stage-windows-dlls config directory executable)
            (driver-stage-runtime-files! config executable)
            0)
          (driver-stage-failure "link" status)))))

(define (driver-link config directory assembly executable)
  (let ((stubs (driver-stub-objects config directory)))
    (if (number? stubs)
        stubs
        (driver-link-objects config directory assembly stubs executable))))

(define (driver-final-stage config directory kind assembly output)
  (cond
    ((string=? kind "obj") (driver-object config assembly output))
    ((string=? kind "exe") (driver-link config directory assembly output))
    (else 0)))

(define (driver-pipeline config directory output)
  (let ((kind (vector-ref config DRIVER-KIND)))
    (let ((ssa (if (string=? kind "ssa")
                   output
                   (string-append directory "/source.ssa")))
          (assembly (if (string=? kind "asm")
                        output
                        (string-append directory "/source.s"))))
      (let ((emitted (driver-emit-ssa config ssa
                                      (string-append directory "/stubs.c")
                                      (string-append directory
                                                     "/native-packages.meta")
                                      output)))
        (if (if (= emitted 0) (string=? kind "ssa") #t)
            emitted
            (let ((assembled (driver-assemble config ssa assembly)))
              (if (if (= assembled 0) (string=? kind "asm") #t)
                  assembled
                  (driver-final-stage config directory kind assembly
                                      output))))))))

(define (driver-cleanup config directory)
  (if (vector-ref config DRIVER-KEEP)
      (driver-message (string-append "kept temporaries in " directory))
      (begin
        (driver-delete-if-present (string-append directory "/source.ssa"))
        (driver-delete-if-present (string-append directory "/source.s"))
        (driver-delete-if-present (string-append directory "/stubs.c"))
        (driver-delete-if-present (string-append directory "/stubs.o"))
        (driver-delete-if-present
          (string-append directory "/native-packages.meta"))
        (delete-directory directory))))

(define (driver-build config)
  (let ((output (driver-output config))
        (directory (make-temporary-directory)))
    (let ((status (driver-pipeline config directory output)))
      (driver-cleanup config directory)
      (if (not (= status 0)) (driver-delete-if-present output))
      status)))

(define (driver-c-stubs config)
  (library-set-standard-root! (driver-stdlib config))
  (native-package-set-link-mode! (driver-native-mode config))
  (expand-for-c-stubs (vector-ref config DRIVER-SOURCE))
  (if (vector-ref config DRIVER-OUTPUT)
      (let ((port (open-output-file (vector-ref config DRIVER-OUTPUT))))
        (write-c-stubs port)
        (close-port port))
      (write-c-stubs (current-output-port)))
  0)

(define (driver-c-structs config)
  (library-set-standard-root! (driver-stdlib config))
  (native-package-set-link-mode! (driver-native-mode config))
  (expand-for-c-stubs (vector-ref config DRIVER-SOURCE))
  (if (vector-ref config DRIVER-OUTPUT)
      (let ((port (open-output-file (vector-ref config DRIVER-OUTPUT))))
        (write-c-struct-layouts port)
        (close-port port))
      (write-c-struct-layouts (current-output-port)))
  0)

(define (driver-ssa-to-stdout? config)
  (if (string=? (vector-ref config DRIVER-KIND) "ssa")
      (not (vector-ref config DRIVER-OUTPUT))
      #f))

; The SSA child run of a build also writes the stubs (--c-stubs-file).
(define (driver-write-requested-stubs config)
  (if (vector-ref config DRIVER-STUBS)
      (begin (write-c-stubs-file (vector-ref config DRIVER-STUBS)) 0)
      0))

(define (driver-write-native-packages path)
  (let ((port (open-output-file path)))
    (let loop ((names (rev (cell-get NATIVE-PACKAGES))))
      (if (pair? names)
          (begin
            (display "(native-package \"" port)
            (display (car names) port)
            (display "\")\n" port)
            (loop (cdr names)))))
    (close-port port)))

(define (driver-write-requested-native-packages config)
  (if (vector-ref config DRIVER-PACKAGES)
      (begin
        (driver-write-native-packages (vector-ref config DRIVER-PACKAGES))
        0)
      0))

(define (driver-emit-ssa-in-process config)
  (library-set-standard-root! (driver-stdlib config))
  (native-package-set-link-mode! (driver-native-mode config))
  (library-set-strict-r7rs! (vector-ref config DRIVER-STRICT-R7RS))
  (driver-init-iface-paths!)
  (if (driver-module-mode? config)
      (emit-module-ssa (vector-ref config DRIVER-SOURCE) (cell-get DRIVER-NPLM-OUT))
      (emit-program (vector-ref config DRIVER-SOURCE)))
  (driver-write-requested-stubs config)
  (driver-write-requested-native-packages config))

(define (driver-emit-mir config)
  (library-set-standard-root! (driver-stdlib config))
  (native-package-set-link-mode! (driver-native-mode config))
  (library-set-strict-r7rs! (vector-ref config DRIVER-STRICT-R7RS))
  (let ((output (vector-ref config DRIVER-OUTPUT)))
    (if output
        (let ((port (open-output-file output)))
          (emit-mir (vector-ref config DRIVER-SOURCE) port)
          (close-port port))
        (emit-mir (vector-ref config DRIVER-SOURCE) (current-output-port))))
  0)

(define (driver-profile-map config)
  (if (not (equal? (get-environment-variable "NPL_ENABLE_PROFILING") "1"))
      (driver-error "--emit=profile-map requires NPL_ENABLE_PROFILING=1"))
  (if (not (cell-get PROFILE-MODE)) (profile-enable! 'nplc))
  (library-set-standard-root! (driver-stdlib config))
  (native-package-set-link-mode! (driver-native-mode config))
  (library-set-strict-r7rs! (vector-ref config DRIVER-STRICT-R7RS))
  (expand-module-unit (vector-ref config DRIVER-SOURCE))
  (profile-write-zero-map!)
  0)

(define (driver-run config)
  (if (and (cell-get PROFILE-MODE)
           (or (driver-module-mode? config)
               (member (vector-ref config DRIVER-KIND) '("bundle" "nplm" "deps"))
               (pair? (cell-get DRIVER-EXTRA-OBJECTS))))
      (driver-error "--profile requires a source build without separately compiled modules"))
  (cond
    ((not (vector-ref config DRIVER-SOURCE))
     (if (pair? (cell-get DRIVER-EXTRA-OBJECTS))
         (driver-link-only config)
         (begin (display DRIVER-USAGE (current-error-port)) 2)))
    ((string=? (vector-ref config DRIVER-KIND) "deps") (driver-dependencies config))
    ((string=? (vector-ref config DRIVER-KIND) "bundle")
     (driver-emit-bundle config))
    ((string=? (vector-ref config DRIVER-KIND) "mir")
     (driver-emit-mir config))
    ((string=? (vector-ref config DRIVER-KIND) "profile-map") (driver-profile-map config))
    ((string=? (vector-ref config DRIVER-KIND) "nplm")
     (driver-emit-nplm-cmd config))
    ((string=? (vector-ref config DRIVER-KIND) "c-stubs")
     (driver-c-stubs config))
    ((string=? (vector-ref config DRIVER-KIND) "c-structs")
     (driver-c-structs config))
    ((driver-ssa-to-stdout? config) (driver-emit-ssa-in-process config))
    (else (driver-build config))))

(define (compiler-main)
  (exit (driver-run (driver-parse! (driver-config) (program-arguments)))))
