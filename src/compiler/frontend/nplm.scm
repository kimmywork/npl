; Module interface files (.nplm) & hygienic macro serialization (P1.3).
;
; Canonical S-expression format:
;   (npl-module-interface
;     (format 1)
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

(define (nplm-write-escaped-string text port)
  (display "\"" port)
  (let ((len (string-length text)))
    (let loop ((i 0))
      (if (= i len)
          (display "\"" port)
          (let ((b (string-byte-ref text i)))
            (cond
              ((= b 34) (display "\\\"" port))
              ; 92 = backslash
              ((= b (+ 91 1)) (display "\\\\" port))
              ((= b 10) (display "\\n" port))
              ((= b 13) (display "\\r" port))
              ((= b 9) (display "\\t" port))
              (else (display (substring text i (+ i 1)) port)))
            (loop (+ i 1)))))))

(define (nplm-write-list items port)
  (display "(" port)
  (let loop ((xs items) (first #t))
    (cond
      ((null? xs) (display ")" port))
      ((if (pair? xs) (not (syntax-atomic? xs)) #f)
       (if first 0 (display " " port))
       (nplm-write-datum (car xs) port)
       (loop (cdr xs) #f))
      (else
       (display " . " port)
       (nplm-write-datum xs port)
       (display ")" port)))))

(define (nplm-write-datum d port)
  (cond
    ((null? d) (display "()" port))
    ((number? d) (display d port))
    ((datum-symbol? d) (display (datum-symbol-name d) port))
    ((datum-keyword? d)
     (display "#:" port)
     (display (datum-keyword-name d) port))
    ((datum-string? d) (nplm-write-escaped-string (datum-string-text d) port))
    ((datum-char? d)
     (display "#\\x" port)
     (display (sanitize-hex-digits (datum-char-code d) "") port))
    ((datum-true? d) (display "#t" port))
    ((datum-false? d) (display "#f" port))
    ((datum-vector? d)
     (display "#" port)
     (nplm-write-list (datum-vector-items d) port))
    ((datum-bytevector? d)
     (display "#u8" port)
     (nplm-write-list (datum-bytevector-items d) port))
    ((pair? d) (nplm-write-list d port))
    (else (display "()" port))))

; ---------------- free-identifier closure for syntax-rules ----------------

(define (nplm-pvar-has? name pvars)
  (if (null? pvars)
      #f
      (if (string=? name (car (car pvars)))
          #t
          (nplm-pvar-has? name (cdr pvars)))))

(define (nplm-collect-template-syms node pvars acc)
  (cond
    ((null? node) acc)
    ((datum-symbol? node)
     (let ((name (datum-symbol-name node)))
       (if (if (nplm-pvar-has? name pvars) #t (string-member? name acc))
           acc
           (cons name acc))))
    ((datum-vector? node)
     (nplm-collect-template-syms (datum-vector-items node) pvars acc))
    ((syntax-atomic? node) acc)
    ((pair? node)
     (nplm-collect-template-syms (cdr node) pvars
       (nplm-collect-template-syms (car node) pvars acc)))
    (else acc)))

(define (nplm-collect-rule-syms rules acc)
  (if (null? rules)
      acc
      (let ((rule (car rules)))
        (let ((template (car (cdr rule)))
              (pvars (car (cdr (cdr rule)))))
          (nplm-collect-rule-syms (cdr rules)
            (nplm-collect-template-syms template pvars acc))))))

(define (nplm-collect-literal-syms lits acc)
  (if (null? lits)
      acc
      (let ((name (datum-symbol-name (car lits))))
        (nplm-collect-literal-syms (cdr lits)
          (if (string-member? name acc) acc (cons name acc))))))

(define (nplm-build-closures names def-env def-macro-env mod-prefix
                             vals macros visited)
  (if (null? names)
      (cons (rev vals) (rev macros))
      (let ((name (car names)))
        (let ((sym (datum-symbol name)))
          (let ((vbind (lookup-value-binding sym def-env))
                (mcell (lookup-macro-cell sym def-macro-env)))
            (let ((next-vals
                    (if (> (string-length vbind) 0)
                        (begin
                          (if (if (> (string-length mod-prefix) 0)
                                  (library-payload-has-prefix? vbind mod-prefix)
                                  #f)
                              (nplm-record-hidden! vbind)
                              0)
                          (nplm-record-macro-ref! vbind)
                          (cons (cons name vbind) vals))
                        vals))
                  (next-macros
                    (if (if (not (null? mcell))
                            (not (string-member? name visited))
                            #f)
                        (let ((mval (cell-get mcell)))
                          (cond
                            ((core-syntax-value? mval)
                             (cons (cons name (cons 1 (core-syntax-value-name mval)))
                                   macros))
                            ((syntax-transformer? mval)
                             (let ((hnames
                                     (nplm-collect-literal-syms
                                       (transformer-literals mval)
                                       (nplm-collect-rule-syms
                                         (transformer-rules mval) ()))))
                               (let ((hclos
                                       (nplm-build-closures
                                         hnames
                                         (transformer-definition-env mval)
                                         (transformer-definition-macro-env mval)
                                         mod-prefix () () (cons name visited))))
                                 (cons
                                   (cons name
                                     (cons 2
                                       (cons (transformer-ellipsis mval)
                                         (cons (transformer-literals mval)
                                           (cons (transformer-rules mval)
                                             (cons (car hclos)
                                               (cons (cdr hclos) ())))))))
                                   macros))))
                            (else macros)))
                        macros)))
              (nplm-build-closures (cdr names) def-env def-macro-env
                                   mod-prefix next-vals next-macros visited)))))))

; ---------------- interface metadata & writer ----------------

(define (nplm-form-sig canon forms)
  (if (null? forms)
      #f
      (let ((f (car forms)))
        (cond
          ((if (pair-shape? f) (= (car f) 211) #f)
           (if (string=? canon (cdr (car (car (cdr f)))))
               (let ((params (cdr (car (cdr f)))))
                 (cons "fn"
                   (cons (direct-length (control-fixed-formals params) 0)
                     (cons (not (control-proper-formals? params))
                       (cons (direct-safe-name? canon) ())))))
               (nplm-form-sig canon (cdr forms))))
          ((if (pair-shape? f) (= (car f) 200) #f)
           (if (string=? canon (cdr (car (cdr f))))
               (cons "var" (cons 0 (cons #f (cons #f ()))))
               (nplm-form-sig canon (cdr forms))))
          (else (nplm-form-sig canon (cdr forms)))))))

(define (nplm-known-sig canon forms)
  (let ((local (nplm-form-sig canon forms)))
    (if local
        local
        (let ((ext (nplm-lookup-external canon (cell-get NPLM-EXTERNAL-EXPORTS))))
          (if ext (cdr ext) #f)))))

(define (nplm-export-sig canon forms)
  (let ((sig (nplm-known-sig canon forms)))
    (if sig sig (cons "var" (cons 0 (cons #f (cons #f ())))))))

(define (nplm-write-string-list items port)
  (display "(" port)
  (let loop ((xs items) (first #t))
    (if (null? xs)
        (display ")" port)
        (begin
          (if first 0 (display " " port))
          (nplm-write-escaped-string (car xs) port)
          (loop (cdr xs) #f)))))

(define (nplm-write-rules-list rules port)
  (display "(" port)
  (let loop ((rs rules) (first #t))
    (if (null? rs)
        (display ")" port)
        (let ((r (car rs)))
          (if first 0 (display " " port))
          (display "(" port)
          (nplm-write-datum (car r) port)
          (display " " port)
          (nplm-write-datum (car (cdr r)) port)
          (display ")" port)
          (loop (cdr rs) #f)))))

(define (nplm-write-val-closure vals port)
  (display "(" port)
  (let loop ((vs vals) (first #t))
    (if (null? vs)
        (display ")" port)
        (begin
          (if first 0 (display " " port))
          (display "(" port)
          (nplm-write-escaped-string (car (car vs)) port)
          (display " . " port)
          (nplm-write-escaped-string (cdr (car vs)) port)
          (display ")" port)
          (loop (cdr vs) #f)))))

(define (nplm-write-macro-closure macros port)
  (display "(" port)
  (let loop ((ms macros) (first #t))
    (if (null? ms)
        (display ")" port)
        (let ((entry (car ms)))
          (let ((name (car entry))
                (spec (cdr entry)))
            (if first 0 (display " " port))
            (display "(" port)
            (nplm-write-escaped-string name port)
            (if (= (car spec) 1)
                (begin
                  (display " . (core " port)
                  (nplm-write-escaped-string (cdr spec) port)
                  (display "))" port))
                (let ((ps (cdr spec)))
                  (display " . (syntax-rules " port)
                  (nplm-write-escaped-string (car ps) port)
                  (display " " port)
                  (nplm-write-datum (car (cdr ps)) port)
                  (display " " port)
                  (nplm-write-rules-list (car (cdr (cdr ps))) port)
                  (display " " port)
                  (nplm-write-val-closure (car (cdr (cdr (cdr ps)))) port)
                  (display " " port)
                  (nplm-write-macro-closure (car (cdr (cdr (cdr (cdr ps))))) port)
                  (display "))" port)))
            (loop (cdr ms) #f))))))

(define (nplm-write-sig-fields sig port)
  (nplm-write-escaped-string (car sig) port)
  (display " " port)
  (display (car (cdr sig)) port)
  (display " " port)
  (display (if (car (cdr (cdr sig))) "#t" "#f") port)
  (display " " port)
  (display (if (car (cdr (cdr (cdr sig)))) "#t" "#f") port))

(define (nplm-write-export binding forms mod-prefix port)
  (let ((ext (library-binding-name binding))
        (kind (library-binding-kind binding))
        (payload (library-binding-payload binding)))
    (if (= kind 1)
        (let ((sig (nplm-export-sig payload forms)))
          (display "    (val " port)
          (nplm-write-escaped-string ext port)
          (display " " port)
          (nplm-write-escaped-string payload port)
          (display " " port)
          (nplm-write-sig-fields sig port)
          (display ")" port)
          (newline port))
        (let ((mval (cell-get payload)))
          (cond
            ((core-syntax-value? mval)
             (display "    (core " port)
             (nplm-write-escaped-string ext port)
             (display " " port)
             (nplm-write-escaped-string (core-syntax-value-name mval) port)
             (display ")" port)
             (newline port))
            ((syntax-transformer? mval)
             (let ((names
                     (nplm-collect-literal-syms
                       (transformer-literals mval)
                       (nplm-collect-rule-syms (transformer-rules mval) ()))))
               (let ((closures
                       (nplm-build-closures
                         names
                         (transformer-definition-env mval)
                         (transformer-definition-macro-env mval)
                         mod-prefix () () (cons ext ()))))
                 (display "    (syntax-rules " port)
                 (nplm-write-escaped-string ext port)
                 (display " " port)
                 (nplm-write-escaped-string (transformer-ellipsis mval) port)
                 (display " " port)
                 (nplm-write-datum (transformer-literals mval) port)
                 (display " " port)
                 (nplm-write-rules-list (transformer-rules mval) port)
                 (display " " port)
                 (nplm-write-val-closure (car closures) port)
                 (display " " port)
                 (nplm-write-macro-closure (cdr closures) port)
                 (display ")" port)
                 (newline port))))
            (else 0))))))

(define (nplm-write-exports bindings forms mod-prefix port)
  (if (null? bindings)
      0
      (begin
        (nplm-write-export (car bindings) forms mod-prefix port)
        (nplm-write-exports (cdr bindings) forms mod-prefix port))))

(define (nplm-write-hidden-exports refs forms port)
  (if (null? refs)
      0
      (let ((sig (nplm-known-sig (car refs) forms)))
        (if sig
            (begin
              (display "    (val " port)
              (nplm-write-escaped-string (car refs) port)
              (display " " port)
              (nplm-write-sig-fields sig port)
              (display ")" port)
              (newline port))
            0)
        (nplm-write-hidden-exports (cdr refs) forms port))))

(define (nplm-hash-rules rules hash)
  (if (null? rules)
      hash
      (let ((r (car rules)))
        (nplm-hash-rules (cdr rules)
          (library-hash-datum (car (cdr r))
            (library-hash-datum (car r) hash))))))

(define (nplm-hash-val-closure vals hash)
  (if (null? vals)
      hash
      (nplm-hash-val-closure (cdr vals)
        (library-hash-text (cdr (car vals)) 0
          (library-hash-text (car (car vals)) 0 hash)))))

(define (nplm-hash-macro-closure macros hash)
  (if (null? macros)
      hash
      (let ((entry (car macros)))
        (let ((h1 (library-hash-text (car entry) 0 hash))
              (spec (cdr entry)))
          (let ((h2 (if (= (car spec) 1)
                        (library-hash-text (cdr spec) 0
                          (library-hash-step h1 1))
                        (let ((ps (cdr spec)))
                          (nplm-hash-macro-closure
                            (car (cdr (cdr (cdr (cdr ps)))))
                            (nplm-hash-val-closure
                              (car (cdr (cdr (cdr ps))))
                              (nplm-hash-rules (car (cdr (cdr ps)))
                                (library-hash-datum (car (cdr ps))
                                  (library-hash-text (car ps) 0
                                    (library-hash-step h1 2))))))))))
            (nplm-hash-macro-closure (cdr macros) h2))))))

(define (nplm-hash-macro-binding ext mval hash)
  (cond
    ((core-syntax-value? mval)
     (library-hash-text (core-syntax-value-name mval) 0
       (library-hash-step hash 1)))
    ((syntax-transformer? mval)
     (let ((names
             (nplm-collect-literal-syms
               (transformer-literals mval)
               (nplm-collect-rule-syms (transformer-rules mval) ()))))
       (let ((closures
               (nplm-build-closures
                 names
                 (transformer-definition-env mval)
                 (transformer-definition-macro-env mval)
                 "" () () (cons ext ()))))
         (nplm-hash-macro-closure (cdr closures)
           (nplm-hash-val-closure (car closures)
             (nplm-hash-rules (transformer-rules mval)
               (library-hash-datum (transformer-literals mval)
                 (library-hash-text (transformer-ellipsis mval) 0
                   (library-hash-step hash 2)))))))))
    (else (library-hash-step hash 0))))

(define (nplm-hash-exports bindings forms hash)
  (if (null? bindings)
      hash
      (let ((b (car bindings)))
        (let ((h1 (library-hash-text (library-binding-name b) 0
                    (library-hash-step hash (library-binding-kind b)))))
          (nplm-hash-exports (cdr bindings) forms
            (if (= (library-binding-kind b) 1)
                (let ((sig (nplm-export-sig (library-binding-payload b) forms)))
                  (library-hash-step
                    (library-hash-step
                      (library-hash-step
                        (library-hash-text (car sig) 0
                          (library-hash-text (library-binding-payload b) 0 h1))
                        (car (cdr sig)))
                      (if (car (cdr (cdr sig))) 1 0))
                    (if (car (cdr (cdr (cdr sig)))) 1 0)))
                (nplm-hash-macro-binding
                  (library-binding-name b)
                  (cell-get (library-binding-payload b))
                  h1)))))))

(define (nplm-write-interface key prefix deps native-pkgs exports forms port)
  (let ((ihash (nplm-hash-exports exports forms (library-hash-text key 0 17))))
    (display "(npl-module-interface" port) (newline port)
    (display "  (format 1)" port) (newline port)
    (display "  (id " port) (nplm-write-escaped-string key port)
    (display ")" port) (newline port)
    (display "  (prefix " port) (nplm-write-escaped-string prefix port)
    (display ")" port) (newline port)
    (display "  (iface-hash \"" port) (display ihash port)
    (display "\")" port) (newline port)
    (display "  (deps " port) (nplm-write-string-list deps port)
    (display ")" port) (newline port)
    (display "  (native-packages " port)
    (nplm-write-string-list native-pkgs port)
    (display ")" port) (newline port)
    (display "  (exports" port) (newline port)
    (nplm-write-exports exports forms prefix port)
    (display "  )" port) (newline port)
    (display "  (hidden-exports" port) (newline port)
    (nplm-write-hidden-exports (rev (cell-get NPLM-MACRO-REFS)) forms port)
    (display "  ))" port) (newline port)))

; ---------------- interface reader ----------------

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

(define (nplm-parse-macro-closure items env)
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
                 env)))
            ((raw-form? spec "syntax-rules")
             (let* ((ps (cdr spec))
                    (ellipsis (datum-string-text (car ps)))
                    (lits (car (cdr ps)))
                    (rules (car (cdr (cdr ps))))
                    (vclos (car (cdr (cdr (cdr ps)))))
                    (mclos (car (cdr (cdr (cdr (cdr ps))))))
                    (denv (nplm-parse-val-closure vclos ()))
                    (dmenv (nplm-parse-macro-closure mclos ()))
                    (annotated (validate-rules rules lits ellipsis)))
               (nplm-parse-macro-closure (cdr items)
                 (add-macro-cell-binding
                   (datum-symbol name)
                   (cell (make-syntax-transformer ellipsis lits annotated denv dmenv))
                   env))))
            (else (nplm-parse-macro-closure (cdr items) env)))))))

(define (nplm-parse-export item)
  (cond
    ((raw-form? item "val")
     (let* ((ps (cdr item))
            (ext (datum-string-text (car ps)))
            (canon (datum-string-text (car (cdr ps))))
            (kind (datum-string-text (car (cdr (cdr ps)))))
            (arity (car (cdr (cdr (cdr ps)))))
            (rest (datum-true? (car (cdr (cdr (cdr (cdr ps)))))))
            (dsafe (datum-true? (car (cdr (cdr (cdr (cdr (cdr ps)))))))))
       (nplm-record-external! canon kind arity rest dsafe)
       (register-numeric-alias! ext ext canon)
       (library-binding ext 1 canon)))
    ((raw-form? item "core")
     (let ((ext (datum-string-text (car (cdr item))))
           (cname (datum-string-text (car (cdr (cdr item))))))
       (library-binding ext 2 (cell (make-core-syntax cname)))))
    ((raw-form? item "syntax-rules")
     (let* ((ps (cdr item))
            (ext (datum-string-text (car ps)))
            (ellipsis (datum-string-text (car (cdr ps))))
            (lits (car (cdr (cdr ps))))
            (rules (car (cdr (cdr (cdr ps)))))
            (vclos (car (cdr (cdr (cdr (cdr ps))))))
            (mclos (car (cdr (cdr (cdr (cdr (cdr ps)))))))
            (denv (nplm-parse-val-closure vclos ()))
            (dmenv (nplm-parse-macro-closure mclos ()))
            (annotated (validate-rules rules lits ellipsis)))
       (library-binding ext 2
         (cell (make-syntax-transformer ellipsis lits annotated denv dmenv)))))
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
              (nplm-record-external! canon kind arity rest dsafe))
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
           (prefix-sec (nplm-find-section "prefix" sections))
           (native-sec (nplm-find-section "native-packages" sections))
           (exports-sec (nplm-find-section "exports" sections))
           (hidden-sec (nplm-find-section "hidden-exports" sections))
           (prefix (if prefix-sec (datum-string-text (car prefix-sec))
                       (mangle-library-prefix key))))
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
