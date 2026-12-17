; Module interface (.nplm) state, search paths, and reader (P1.3).
;
; Every host that expands a program can use a precompiled module interface:
; nplc, the evaluator, npli and the LSP all share this implementation and the
; same search paths.  The interface writer, which needs the compiler's direct
; call analysis, stays in nplm-write.scm and is nplc-only.
;
; Canonical S-expression format:
;   (npl-module-interface
;     (format 3)
;     (id "<key>")
;     (prefix "<mangle-prefix>")
;     (iface-hash "<hex>")
;     (deps ("<dep-key>" ...))
;     (native-packages ("<pkg>" ...))
;     (exports
;       (val "<ext>" "<canon>" "<kind>" <arity> <rest?> <direct-safe?>)
;       (core "<ext>" "<core-name>")
;       (syntax-rules "<ext>" "<ellipsis>" (<lit> ...)
;         ((<pattern> <template>) ...)
;         (("<name>" . "<canon>") ...)
;         (("<name>" . (core "<core-name>")) ...)))
;     (hidden-exports
;       (val "<canon>" "<kind>" <arity> <rest?> <direct-safe?>) ...))

(define NPLM-SEARCH-PATHS (cell ()))
(define NPLM-LOADED-DEPS (cell ()))
(define NPLM-EXTERNAL-EXPORTS (cell ()))
(define NPLM-HIDDEN-EXPORTS (cell ()))
(define NPLM-MACRO-REFS (cell ()))

(define (nplm-reset!)
  (cell-set! NPLM-LOADED-DEPS ())
  (cell-set! NPLM-EXTERNAL-EXPORTS ())
  (cell-set! NPLM-HIDDEN-EXPORTS ())
  (cell-set! NPLM-MACRO-REFS ()))

; Phase-1 values are captured separately from ordinary compiler bindings.  A
; procedural transformer can refer to a value introduced by for-syntax even
; when that value has no runtime binding in the library's value environment.
(define (nplm-add-search-path! dir)
  (if (> (string-length dir) 0)
      (cell-set! NPLM-SEARCH-PATHS
        (cons dir (cell-get NPLM-SEARCH-PATHS)))
      0))

(define (nplm-split-paths text sep)
  (let loop ((start 0) (index 0) (parts ()))
    (cond
      ((= index (string-length text))
       (rev (cons (substring text start index) parts)))
      ((= (string-byte-ref text index) sep)
       (loop (+ index 1) (+ index 1)
             (cons (substring text start index) parts)))
      (else (loop start (+ index 1) parts)))))

(define (nplm-init-env-paths!)
  (let ((env (get-environment-variable "NPL_IFACE_PATH")))
    (if (if env (> (string-length env) 0) #f)
        (let ((sep (if (npl_platform_feature "windows") 59 58)))
          (let loop ((parts (nplm-split-paths env sep)))
            (if (null? parts)
                0
                (begin
                  (nplm-add-search-path! (car parts))
                  (loop (cdr parts))))))
        0)))

; Every host that expands a program gets the same interface search paths:
; NPL_IFACE_PATH, the standard library root, and the host's own directories
; (nplc's -I/--iface-path, the LSP workspace root).
(define (nplm-init-search-paths! dirs)
  (nplm-init-env-paths!)
  (nplm-add-search-path! (cell-get LIBRARY-STANDARD-ROOT))
  (let loop ((rest dirs))
    (if (null? rest)
        0
        (begin (nplm-add-search-path! (car rest)) (loop (cdr rest))))))

(define (nplm-find-in-dirs key dirs)
  (if (null? dirs)
      #f
      (let ((cand (string-append (car dirs) "/" key ".nplm")))
        (if (file-exists? cand)
            cand
            (let ((flat (string-append (car dirs) "/"
                          (mangle-library-key-id key) ".nplm")))
              (if (file-exists? flat)
                  flat
                  (nplm-find-in-dirs key (cdr dirs))))))))

(define (nplm-find-file key)
  (let ((dirs (cell-get NPLM-SEARCH-PATHS)))
    (if (null? dirs) #f (nplm-find-in-dirs key dirs))))

(define (nplm-record-dep! key)
  (if (not (string-member? key (cell-get NPLM-LOADED-DEPS)))
      (cell-set! NPLM-LOADED-DEPS
        (cons key (cell-get NPLM-LOADED-DEPS)))
      0))

(define (nplm-record-external! canon kind arity rest direct-safe)
  (if (not (nplm-lookup-external canon (cell-get NPLM-EXTERNAL-EXPORTS)))
      (cell-set! NPLM-EXTERNAL-EXPORTS
        (cons (cons canon (cons kind (cons arity (cons rest (cons direct-safe ())))))
              (cell-get NPLM-EXTERNAL-EXPORTS)))
      0))

(define (nplm-lookup-external canon entries)
  (if (null? entries)
      #f
      (if (string=? canon (car (car entries)))
          (car entries)
          (nplm-lookup-external canon (cdr entries)))))

(define (nplm-record-hidden! canon)
  (if (not (string-member? canon (cell-get NPLM-HIDDEN-EXPORTS)))
      (cell-set! NPLM-HIDDEN-EXPORTS
        (cons canon (cell-get NPLM-HIDDEN-EXPORTS)))
      0))

(define (nplm-record-macro-ref! canon)
  (if (not (string-member? canon (cell-get NPLM-MACRO-REFS)))
      (cell-set! NPLM-MACRO-REFS
        (cons canon (cell-get NPLM-MACRO-REFS)))
      0))

; ---------------- datum & string writer ----------------
(define (nplm-find-section name sections)
  (if (null? sections)
      #f
      (if (raw-form? (car sections) name)
          (cdr (car sections))
          (nplm-find-section name (cdr sections)))))

(define (nplm-parse-val-closure items env)
  (if (null? items)
      env
      (let ((p (car items)))
        (nplm-parse-val-closure (cdr items)
          (add-value-binding
            (datum-symbol (datum-string-text (car p)))
            (datum-string-text (cdr p))
            env)))))

(define (nplm-parse-phase-closure items env)
  (if (null? items)
      env
      (let ((p (car items)))
        (nplm-parse-phase-closure (cdr items)
          (add-value-binding
            (datum-symbol (datum-string-text (car p)))
            (cdr p)
            env)))))

(define (nplm-transformer-cell name fields ancestors)
  (let* ((ellipsis (datum-string-text (car fields)))
         (lits (car (cdr fields)))
         (rules (car (cdr (cdr fields))))
         (closures (cdr (cdr (cdr fields))))
         (self (cell #f))
         (scope (add-macro-cell-binding (datum-symbol name) self ancestors))
         (values (nplm-parse-val-closure (car closures) ()))
         (macros (nplm-parse-macro-closure (car (cdr closures)) scope scope)))
    (cell-set! self (make-syntax-transformer ellipsis lits
                      (validate-rules rules lits ellipsis) values macros))
    self))

(define (nplm-parse-macro-closure items env ancestors)
  (if (null? items)
      env
      (let ((p (car items)))
        (let ((name (datum-string-text (car p)))
              (spec (cdr p)))
          (cond
            ((raw-form? spec "core")
             (nplm-parse-macro-closure (cdr items)
               (add-macro-cell-binding
                 (datum-symbol name)
                 (cell (make-core-syntax (datum-string-text (car (cdr spec)))))
                 env) ancestors))
            ((raw-form? spec "syntax-rules")
             (nplm-parse-macro-closure (cdr items)
               (add-macro-cell-binding (datum-symbol name)
                 (nplm-transformer-cell name (cdr spec) ancestors) env) ancestors))
            ((raw-form? spec "procedural")
             (let* ((fields (cdr spec))
                    (phase-fields (cdr (cdr (cdr fields))))
                    (phases (if (pair? phase-fields) (car phase-fields) ()))
                    (self (cell #f))
                    (scope (add-macro-cell-binding
                             (datum-symbol name) self env))
                    (values (nplm-parse-phase-closure phases
                              (nplm-parse-val-closure (car (cdr fields)) ())))
                    (macros (nplm-parse-macro-closure
                              (car (cdr (cdr fields))) scope scope))
                    (transformer
                      (parse-syntax-rules (car fields) values macros)))
               (cell-set! self transformer)
               (nplm-parse-macro-closure (cdr items)
                 (add-macro-cell-binding (datum-symbol name)
                   self env) ancestors)))
            (else (fatal "nplm: unknown macro closure")))))))

(define (nplm-primitive-types count)
  (if (= count 0) () (cons "any" (nplm-primitive-types (- count 1)))))

(define (nplm-parse-export item)
  (cond
    ((raw-form? item "procedural")
     (let* ((name (datum-string-text (car (cdr item))))
            (self (cell #f))
            (scope (add-macro-cell-binding (datum-symbol name) self ()))
            (fields (cdr (cdr item)))
            (phase-fields (cdr (cdr (cdr fields))))
            (phases (if (pair? phase-fields) (car phase-fields) ()))
            (values (nplm-parse-phase-closure phases
                      (nplm-parse-val-closure (car (cdr fields)) ())))
            (macros (nplm-parse-macro-closure (car (cdr (cdr fields))) scope scope)))
       (cell-set! self (parse-syntax-rules (car fields) values macros))
       (library-binding name 2 self)))
    ((raw-form? item "derived")
     (car (library-primitive-macro-bindings
            (cons (datum-symbol (datum-string-text (car (cdr item)))) ()))))
    ((raw-form? item "val")
     (let* ((ps (cdr item))
            (ext (datum-string-text (car ps)))
            (canon (datum-string-text (car (cdr ps))))
            (kind (datum-string-text (car (cdr (cdr ps)))))
            (arity (car (cdr (cdr (cdr ps)))))
            (rest (datum-true? (car (cdr (cdr (cdr (cdr ps)))))))
            (dsafe (datum-true? (car (cdr (cdr (cdr (cdr (cdr ps)))))))))
       (cond
         ((string=? kind "primitive") 0)
         ((string=? kind "c-primitive")
          (if (or (not (mangle-has-prefix? canon "_npl_cprim_")) (< arity 0))
              (fatal "nplm: invalid C primitive"))
          (register-c-primitive!
            (c-primitive-checked-symbol (substring canon 11 (string-length canon)))
            (nplm-primitive-types arity) (if rest "values" "any")))
         (else (nplm-record-external! canon kind arity rest dsafe)))
       (register-numeric-alias! ext ext canon)
       (library-binding ext 1 canon)))
    ((raw-form? item "core")
     (let ((ext (datum-string-text (car (cdr item))))
           (cname (datum-string-text (car (cdr (cdr item))))))
       (library-binding ext 2 (cell (make-core-syntax cname)))))
    ((raw-form? item "syntax-rules")
     (let ((ext (datum-string-text (car (cdr item)))))
       (library-binding ext 2 (nplm-transformer-cell ext (cdr (cdr item)) ()))))
    (else (fatal "nplm: unknown export entry"))))

(define (nplm-parse-exports items)
  (if (null? items)
      ()
      (cons (nplm-parse-export (car items))
            (nplm-parse-exports (cdr items)))))

(define (nplm-parse-hidden-exports items)
  (if (null? items)
      0
      (let ((item (car items)))
        (if (raw-form? item "val")
            (let* ((ps (cdr item))
                   (canon (datum-string-text (car ps)))
                   (kind (datum-string-text (car (cdr ps))))
                   (arity (car (cdr (cdr ps))))
                   (rest (datum-true? (car (cdr (cdr (cdr ps))))))
                   (dsafe (datum-true? (car (cdr (cdr (cdr (cdr ps))))))))
              (if (string=? kind "primitive")
                  0
                  (if (string=? kind "c-primitive")
                  (begin
                    (if (or (not (mangle-has-prefix? canon "_npl_cprim_"))
                            (< arity 0))
                        (fatal "nplm: invalid hidden C primitive"))
                    (register-c-primitive!
                      (c-primitive-checked-symbol
                        (substring canon 11 (string-length canon)))
                      (nplm-primitive-types arity)
                      (if rest "values" "any")))
                  (nplm-record-external! canon kind arity rest dsafe))))
            0)
        (nplm-parse-hidden-exports (cdr items)))))

(define (nplm-register-native-pkgs items)
  (if (null? items)
      0
      (let ((name (datum-string-text (car items))))
        (if (not (string-member? name (cell-get NATIVE-PACKAGES)))
            (cell-set! NATIVE-PACKAGES
              (cons name (cell-get NATIVE-PACKAGES)))
            0)
        (nplm-register-native-pkgs (cdr items)))))

(define (nplm-load-interface key path)
  (let ((forms (parse-source-file path)))
    (if (if (null? forms) #t (not (raw-form? (car forms) "npl-module-interface")))
        (fatal (string-append "malformed .nplm interface: " path)))
    (let* ((sections (cdr (car forms)))
           (version (nplm-find-section "format" sections))
           (identity (nplm-find-section "id" sections))
           (prefix-sec (nplm-find-section "prefix" sections))
           (native-sec (nplm-find-section "native-packages" sections))
           (exports-sec (nplm-find-section "exports" sections))
           (hidden-sec (nplm-find-section "hidden-exports" sections))
           (prefix (if prefix-sec (datum-string-text (car prefix-sec))
                       (mangle-library-prefix key))))
      (if (not (and version (or (= (car version) 1) (= (car version) 2)
                                  (= (car version) 3))
                    identity (string=? (datum-string-text (car identity)) key)))
          (fatal (string-append "nplm: incompatible interface: " path)))
      (if (if native-sec (pair? (car native-sec)) #f)
          (nplm-register-native-pkgs (car native-sec))
          0)
      (nplm-record-dep! key)
      (cell-set! LIBRARY-PREFIX-KEYS
        (cons (cons prefix key) (cell-get LIBRARY-PREFIX-KEYS)))
      (if hidden-sec (nplm-parse-hidden-exports hidden-sec) 0)
      (let ((exports (if exports-sec (nplm-parse-exports exports-sec) ())))
        (let ((entry (library-entry key () "")))
          (cell-set! (library-entry-state entry) 2)
          (cell-set! (library-entry-exports entry) exports)
          (cell-set! (library-entry-info entry) (cons prefix (cons () (cons () ()))))
          (cell-set! LIBRARY-REGISTRY
            (cons entry (cell-get LIBRARY-REGISTRY)))
          exports)))))

(define (nplm-try-load-library name)
  (let ((key (library-name-key name)))
    (if (not (null? (library-find key (cell-get LIBRARY-REGISTRY))))
        #f
        (let ((path (nplm-find-file key)))
          (if path (nplm-load-interface key path) #f)))))
