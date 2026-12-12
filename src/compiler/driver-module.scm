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
      (let ((src (driver-get config DRIVER-SOURCE))
            (kind (driver-get config DRIVER-KIND)))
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
              (stem (driver-stem output)))
          (string-append dir stem ".nplm")))))

(define (driver-init-iface-paths!)
  (nplm-init-env-paths!)
  (let loop ((dirs (rev (cell-get DRIVER-IFACE-PATHS))))
    (if (null? dirs)
        0
        (begin
          (nplm-add-search-path! (car dirs))
          (loop (cdr dirs))))))

; Handle P1.3 CLI options. Returns (matched? . remaining-args).
(define (driver-parse-module-arg! config argument rest)
  (cond
    ((string=? argument "--prune")
     (cell-set! PRUNE-FUNCTIONS #t)
     (cons #t rest))
    ((string=? argument "--strip-debug")
     (cell-set! OMIT-DESCRIPTORS #t)
     (cons #t rest))
    ((string=? argument "--module")
     (cell-set! DRIVER-MODULE-FLAG #t)
     (cons #t rest))
    ((string=? argument "--nplm-out")
     (cell-set! DRIVER-NPLM-OUT (driver-value argument rest))
     (cons #t (cdr rest)))
    ((string=? argument "--iface-path")
     (cell-set! DRIVER-IFACE-PATHS
       (cons (driver-value argument rest) (cell-get DRIVER-IFACE-PATHS)))
     (cons #t (cdr rest)))
    ((driver-prefix? "-I" argument)
     (let ((attached (> (string-length argument) 2)))
       (cell-set! DRIVER-IFACE-PATHS
         (cons (if attached
                   (substring argument 2 (string-length argument))
                   (driver-value argument rest))
               (cell-get DRIVER-IFACE-PATHS)))
       (cons #t (if attached rest (cdr rest)))))
    ((string=? argument "--package-meta")
     (cell-set! DRIVER-PACKAGE-METAS
       (cons (driver-value argument rest) (cell-get DRIVER-PACKAGE-METAS)))
     (cons #t (cdr rest)))
    ((driver-object-file? argument)
     (cell-set! DRIVER-EXTRA-OBJECTS
       (cons argument (cell-get DRIVER-EXTRA-OBJECTS)))
     (cons #t rest))
    (else (cons #f rest))))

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
    (let ((args (if (cell-get PRUNE-FUNCTIONS) (cons "--prune" with-mod) with-mod)))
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
  (library-set-strict-r7rs! (driver-get config DRIVER-STRICT-R7RS))
  (driver-init-iface-paths!)
  (let ((output (driver-get config DRIVER-OUTPUT)))
    (if output
        (let ((port (open-output-file output)))
          (emit-nplm-only (driver-get config DRIVER-SOURCE) port)
          (close-port port))
        (emit-nplm-only (driver-get config DRIVER-SOURCE) (current-output-port))))
  0)

; Pure link mode when only .o / .a files are provided (no .scm / .sld source).
(define (driver-stage-runtime-files! output)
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
         (explicit (driver-get config DRIVER-OUTPUT))
         (output (if explicit explicit
                     (if (driver-windows?) "a.exe" "a.out")))
         (runtime (if (string=? (driver-native-mode config) "static")
                      (cons (driver-runtime config) ())
                      (driver-shared-runtime-args config)))
         (pkg-args (package-meta-all-link-args
                     (rev (cell-get DRIVER-PACKAGE-METAS))
                     (driver-native-mode config)))
         (extra (driver-link-extra))
         (status
           (run-process
             (cons (driver-cc config)
               (cons "-o" (cons output
                 (append objs
                   (append pkg-args
                     (append (rev-into (driver-get config DRIVER-LINK) ())
                       (append runtime extra)))))))
             #f)))
    (if (= status 0)
        (begin
          (if (and (driver-windows?) (string=? (driver-native-mode config) "shared"))
              (driver-stage-one-dll (driver-windows-runtime-dll config) (path-dir output)))
          (driver-stage-runtime-files! output)
          0)
        (driver-stage-failure "link" status))))
