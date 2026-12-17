; Module interface (.nplm) writer: the hygienic macro serialization nplc emits
; when it compiles a library to an object file.  It needs the compiler's direct
; call analysis (control.scm, direct-calls.scm), so it stays nplc-only; the
; reader and the search paths live in nplm-load.scm, which every host shares.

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

(define (nplm-phase-closure names)
  (let ((env (cell-get PHASE-VALUE-ENV)))
    (if (null? env)
        ()
        (let loop ((rest names) (out ()))
          (if (null? rest)
              (rev out)
              (let ((entry (syntax-env-lookup (car rest) env)))
                (loop (cdr rest)
                      (if (null? entry)
                          out
                          (cons (cons (car rest) (cdr entry)) out)))))))))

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
                            ((procedural-transformer? mval)
                             (let* ((spec (procedural-transformer-specification mval))
                                    (hnames (nplm-collect-template-syms spec () ()))
                                    (hclos
                                      (nplm-build-closures
                                        hnames
                                        (procedural-transformer-definition-env mval)
                                        (procedural-transformer-definition-macro-env mval)
                                        mod-prefix () () (cons name visited)))
                                    (phases (nplm-phase-closure hnames)))
                               (cons
                                 (cons name
                                   (cons 3
                                     (cons spec
                                       (cons (car hclos)
                                         (cons (cdr hclos)
                                           (cons phases ()))))))
                                 macros)))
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
          ((control-tagged? f 211)
           (if (string=? canon (cdr (car (car (cdr f)))))
               (let ((params (cdr (car (cdr f)))))
                 (cons "fn"
                   (cons (direct-length (control-fixed-formals params) 0)
                     (cons (not (control-proper-formals? params))
                       (cons (direct-safe-name? canon) ())))))
               (nplm-form-sig canon (cdr forms))))
          ((control-tagged? f 200)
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
    (cond
      (sig sig)
      ((primitive-row-in canon (cell-get DECLARED-PRIMITIVE-ROWS))
       (let ((row (primitive-row canon)))
         (cons "c-primitive" (cons (primitive-row-required row)
               (cons (primitive-row-multiple-values? row) (cons #f ()))))))
      ((or (primitive-row canon) (not (mangle-library-symbol? canon)))
       (cons "primitive" (cons 0 (cons #f (cons #f ())))))
      (else (fatal (string-append "nplm: unknown exported binding " canon))))))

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

(define (nplm-write-phase-closure values port)
  (display "(" port)
  (let loop ((items values) (first #t))
    (if (null? items)
        (display ")" port)
        (begin
          (if first 0 (display " " port))
          (display "(" port)
          (nplm-write-escaped-string (car (car items)) port)
          (display " . " port)
          (nplm-write-datum (cdr (car items)) port)
          (display ")" port)
          (loop (cdr items) #f)))))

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
                (if (= (car spec) 3)
                    (let ((ps (cdr spec)))
                      (display " . (procedural " port)
                      (nplm-write-datum (car ps) port)
                      (display " " port)
                      (nplm-write-val-closure (car (cdr ps)) port)
                      (display " " port)
                      (nplm-write-macro-closure (car (cdr (cdr ps))) port)
                      (display " " port)
                      (nplm-write-phase-closure (car (cdr (cdr (cdr ps)))) port)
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
                  (display " " port)
                  (display "))" port))))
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
            ((eq? payload (lookup-macro-cell (datum-symbol ext)
                            (cell-get LIBRARY-PRIMITIVE-MACROS)))
             (display "    (derived " port)
             (nplm-write-escaped-string ext port)
             (display ")" port)
             (newline port))
            ((core-syntax-value? mval)
             (display "    (core " port)
             (nplm-write-escaped-string ext port)
             (display " " port)
             (nplm-write-escaped-string (core-syntax-value-name mval) port)
             (display ")" port)
             (newline port))
            ((procedural-transformer? mval)
             (let* ((spec (procedural-transformer-specification mval))
                    (closures (nplm-build-closures
                                (nplm-collect-template-syms spec () ())
                                (procedural-transformer-definition-env mval)
                                (procedural-transformer-definition-macro-env mval)
                                mod-prefix () () (cons ext ()))))
               (let ((phases
                       (nplm-phase-closure
                         (nplm-collect-template-syms spec () ()))))
               (display "    (procedural " port)
               (nplm-write-escaped-string ext port)
               (display " " port)
               (nplm-write-datum spec port)
               (display " " port)
               (nplm-write-val-closure (car closures) port)
               (display " " port)
               (nplm-write-macro-closure (cdr closures) port)
               (display " " port)
               (nplm-write-phase-closure phases port)
               (display ")" port)
               (newline port))) )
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
            (else (fatal (string-append "nplm: unsupported syntax export " ext))))))))

(define (nplm-write-exports bindings forms mod-prefix port)
  (if (null? bindings)
      0
      (begin
        (nplm-write-export (car bindings) forms mod-prefix port)
        (nplm-write-exports (cdr bindings) forms mod-prefix port))))

(define (nplm-write-hidden-exports refs forms port)
  (if (null? refs)
      0
      (let ((sig (nplm-export-sig (car refs) forms)))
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

(define (nplm-write-summary key prefix deps native-pkgs exports forms port)
    (display "  (id " port) (nplm-write-escaped-string key port)
    (display ")" port) (newline port)
    (display "  (prefix " port) (nplm-write-escaped-string prefix port)
    (display ")" port) (newline port)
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
    (display "  ))" port) (newline port))

; Hash exactly the serialized ABI, including hidden helpers discovered while
; writing syntax-rules. Private implementation bodies never enter the port.
(define (nplm-write-interface key prefix deps native-pkgs exports forms port)
  (let ((buffer (open-output-string)))
    (nplm-write-summary key prefix deps native-pkgs exports forms buffer)
    (let ((summary (get-output-string buffer)))
      (close-port buffer)
      (display "(npl-module-interface" port) (newline port)
      (display "  (format 3)" port) (newline port)
      (display "  (iface-hash \"" port)
      (display (library-hash-text summary 0 17) port)
      (display "\")" port) (newline port)
      (display summary port))))

; ---------------- interface reader ----------------
