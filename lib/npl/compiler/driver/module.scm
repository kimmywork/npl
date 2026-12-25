; Driver extensions for separate module compilation (P1.3):
; - -I DIR / --iface-path DIR for .nplm interface search
; - --module (auto-enabled for .sld with -c / --emit=obj|ssa|asm)
; - --emit=nplm and --nplm-out PATH
; - --package-meta PATH (package.meta v2 linker integration)
; - Extra .o / .a object files on CLI (multi-object linking & pure link mode)

(define DRIVER-IFACE-PATHS (cell ()))
(define DRIVER-MODULE-FLAG (cell #f))
(define DRIVER-NPLM-OUT (cell #f))
(define DRIVER-EXTRA-OBJECTS (cell ()))
(define DRIVER-PACKAGE-METAS (cell ()))

(define (driver-ends-with? text suffix)
  (let ((tl (string-length text))
        (sl (string-length suffix)))
    (if (< tl sl)
        #f
        (string=? (substring text (- tl sl) tl) suffix))))

(define (driver-object-file? path)
  (if (driver-ends-with? path ".o")
      #t
      (if (driver-ends-with? path ".obj")
          #t
          (driver-ends-with? path ".a"))))

(define (driver-sld-file? path)
  (if path (driver-ends-with? path ".sld") #f))

(define (driver-module-mode? config)
  (if (cell-get DRIVER-MODULE-FLAG)
      #t
      (let ((src (vector-ref config DRIVER-SOURCE))
            (kind (vector-ref config DRIVER-KIND)))
        (if (driver-sld-file? src)
            (if (string=? kind "obj")
                #t
                (if (string=? kind "asm")
                    #t
                    (string=? kind "ssa")))
            #f))))

(define (driver-default-nplm-path config output)
  (let ((explicit (cell-get DRIVER-NPLM-OUT)))
    (if explicit
        explicit
        (let ((dir (path-dir output))
              (stem (compiler-path-stem output)))
          (string-append dir stem ".nplm")))))

(define (driver-init-iface-paths!)
  (nplm-init-search-paths! (rev (cell-get DRIVER-IFACE-PATHS))))

; Append module/interface flags to child `nplc --emit=ssa` invocation.
(define (driver-module-child-args config output tail)
  (let* ((with-ifaces
           (let loop ((dirs (rev (cell-get DRIVER-IFACE-PATHS))) (acc tail))
             (if (null? dirs)
                 acc
                 (loop (cdr dirs) (cons "-I" (cons (car dirs) acc))))))
         (with-mod
           (if (driver-module-mode? config)
               (let ((nplm (driver-default-nplm-path config output)))
                 (cons "--module"
                   (cons "--nplm-out" (cons nplm with-ifaces))))
               with-ifaces)))
    (let* ((args (cons (if (cell-get PRUNE-FUNCTIONS) "--prune" "--no-prune") with-mod))
           (args (if (cell-get PROFILE-MODE) (cons "--profile" args) args))
           (args (if (cell-get MIR-IPO-INLINE) (cons "--ipo" args) args)))
      (if (cell-get OMIT-DESCRIPTORS) (cons "--strip-debug" args) args))))

(define (driver-extra-link-args config)
  (append
    (rev (cell-get DRIVER-EXTRA-OBJECTS))
    (package-meta-all-link-args
      (rev (cell-get DRIVER-PACKAGE-METAS))
      (driver-native-mode config))))

(define (driver-emit-nplm-cmd config)
  (library-set-standard-root! (driver-stdlib config))
  (native-package-set-link-mode! (driver-native-mode config))
  (library-set-strict-r7rs! (vector-ref config DRIVER-STRICT-R7RS))
  (driver-init-iface-paths!)
  (let ((output (vector-ref config DRIVER-OUTPUT)))
    (if output
        (let ((port (open-output-file output)))
          (emit-nplm-only (vector-ref config DRIVER-SOURCE) port)
          (close-port port))
        (emit-nplm-only (vector-ref config DRIVER-SOURCE) (current-output-port))))
  0)

; Pure link mode when only .o / .a files are provided (no .scm / .sld source).
(define (driver-stage-runtime-files! config output)
  (let manifests ((paths (rev (cell-get DRIVER-PACKAGE-METAS))))
    (if (pair? paths)
        (begin
          (let files ((rest (pkg-runtime-files (car paths))))
            (if (pair? rest)
                (begin
                  (driver-stage-one-dll (car rest) (path-dir output))
                  (files (cdr rest)))))
          (manifests (cdr paths))))))

(define (driver-link-only config)
  (let* ((objs (rev (cell-get DRIVER-EXTRA-OBJECTS)))
         (explicit (vector-ref config DRIVER-OUTPUT))
         (output (if explicit explicit
                     (if (driver-windows?) "a.exe" "a.out")))
         (runtime (if (string=? (driver-native-mode config) "static")
                      (cons (driver-runtime config) ())
                      (driver-shared-runtime-args config)))
         (pkg-args (package-meta-all-link-args
                     (rev (cell-get DRIVER-PACKAGE-METAS))
                     (driver-native-mode config)))
         (tmp-dir (if (driver-needs-elf-dynlist? config)
                      (make-temporary-directory)
                      #f))
         (dynlist (if tmp-dir
                      (string-append tmp-dir "/npl-dynsym.list")
                      #f)))
    (if dynlist (driver-write-dynsym-list! dynlist))
    (let* ((extra (driver-link-extra config dynlist))
           (status
             (run-process
               (cons (driver-cc config)
                 (cons "-o" (cons output
                   (append objs
                     (append pkg-args
                       (append (rev-into (vector-ref config DRIVER-LINK) ())
                         (append runtime extra)))))))
               #f)))
      (if tmp-dir
          (begin
            (driver-delete-if-present dynlist)
            (delete-directory tmp-dir)))
      (if (= status 0)
          (begin
            (if (and (driver-windows?) (string=? (driver-native-mode config) "shared"))
                (driver-stage-one-dll (driver-windows-runtime-dll config) (path-dir output)))
            (driver-stage-runtime-files! config output)
            0)
          (driver-stage-failure "link" status)))))
