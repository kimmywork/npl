; Native executable linking for source and object inputs.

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
      (let* ((origin (if (npl_platform_feature "darwin") "@loader_path" "$ORIGIN"))
             (native (driver-native-directory config))
             (dirs (append
                     (list origin (string-append origin "/../lib/npl")
                           (string-append origin "/../lib/npl/native")
                           (path-dir (driver-runtime-shared config)))
                     (append (if native (list native) ())
                             (driver-package-shared-dirs)))))
        ;; The compiler driver splits -Wl values on commas. Keep each
        ;; pathname as one linker argument, including package paths with commas.
        (let loop ((rest dirs))
          (if (null? rest)
              ()
              (cons "-Xlinker" (cons "-rpath" (cons "-Xlinker"
                (cons (car rest) (loop (cdr rest)))))))))))

(define (driver-shared-runtime-args config)
  (append (driver-runtime-slots config)
    (cons (driver-runtime-shared config)
      (append (driver-native-rpath-args config)
        ;; Mach-O dynamic lookup does not keep these executable-owned slots
        ;; alive during dead stripping.
        (if (npl_platform_feature "darwin")
            '("-Wl,-u,_npl_stack_limit" "-Wl,-u,_npl_exec_ctx"
              "-Wl,-u,_npl_opaque_zero" "-Wl,-u,_npl_gc_stop_requested")
            ())))))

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
     ;; The evaluator resolves runtime primitives through dlsym. Keep
     ;; executable exports visible even when Mach-O dead stripping is on.
     (if (cell-get PRUNE-FUNCTIONS)
         '("-Wl,-dead_strip" "-Wl,-export_dynamic" "-lm")
         '("-Wl,-export_dynamic" "-lm")))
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
