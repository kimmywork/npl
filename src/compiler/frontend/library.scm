; R7RS-small library loading and import/export scoping.

(define LIBRARY-ROOT (cell ""))
(define LIBRARY-STANDARD-ROOT (cell "lib/"))
(define LIBRARY-STANDARD-INDEX (cell ()))
(define LIBRARY-REGISTRY (cell ()))
(define LIBRARY-OUTPUT (cell ()))
(define LIBRARY-STRICT-R7RS (cell #f))
(define LIBRARY-AVAILABILITY-HOOK (cell #f))

; The .nplm module interface is a compiler-only facility: nplc installs these
; hooks from frontend/nplm.scm, and a host without a module search path (the
; evaluator, the LSP analyzer) keeps the defaults, which report "no interface".
(define NPLM-TRY-LOAD-HOOK (cell (lambda (name) #f)))
(define NPLM-FIND-FILE-HOOK (cell (lambda (key) #f)))
(define NPLM-RESET-HOOK (cell (lambda () 0)))
(define (library-set-strict-r7rs! flag)
  (cell-set! LIBRARY-STRICT-R7RS (if flag #t #f)))

(define (record-library-availability! key available)
  (if (cell-get LIBRARY-AVAILABILITY-HOOK)
      ((cell-get LIBRARY-AVAILABILITY-HOOK) key available)))

; Entry: (key form base state exports info); info is set by library-load
; (library-record-load!, library-definitions.scm).
(define (library-entry key form base)
  (cons key
    (cons form
      (cons base
        (cons (cell 0)
          (cons (cell ()) (cons (cell ()) ())))))))

(define (library-entry-key entry) (car entry))
(define (library-entry-form entry) (car (cdr entry)))
(define (library-entry-base entry) (car (cdr (cdr entry))))
(define (library-entry-state entry) (car (cdr (cdr (cdr entry)))))
(define (library-entry-exports entry)
  (car (cdr (cdr (cdr (cdr entry))))))
(define (library-entry-info entry)
  (car (cdr (cdr (cdr (cdr (cdr entry)))))))

(define (library-find key entries)
  (if (null? entries)
      ()
      (if (string=? key (library-entry-key (car entries)))
          (car entries)
          (library-find key (cdr entries)))))

(define (library-name-part part)
  (if (datum-symbol? part)
      (datum-symbol-name part)
      (if (number? part)
          (if (< part 0)
              (fatal "library name number must be non-negative")
              (number->string part))
          (fatal "invalid library name"))))

(define (library-name-key-rest parts)
  (if (null? parts)
      ""
      (if (not (pair? parts))
          (fatal "library name must be a proper list")
          (string-append "/"
            (string-append (library-name-part (car parts))
                           (library-name-key-rest (cdr parts)))))))

(define (library-name-key name)
  (if (if (null? name) #t (not (pair? name)))
      (fatal "library name must be a non-empty list"))
  (string-append (library-name-part (car name))
                 (library-name-key-rest (cdr name))))

(define (library-definition? form) (raw-form? form "define-library"))
(define (library-import? form) (raw-form? form "import"))

(define (library-register form base)
  (if (not (library-definition? form))
      (fatal "library file must contain define-library"))
  (if (null? (cdr form)) (fatal "define-library needs a name"))
  (let ((key (library-name-key (car (cdr form)))))
    (if (not (null? (library-find key (cell-get LIBRARY-REGISTRY))))
        (fatal (string-append "duplicate library: " key)))
    (let ((entry (library-entry key form base)))
      (cell-set! LIBRARY-REGISTRY
        (cons entry (cell-get LIBRARY-REGISTRY)))
      entry)))

(define (library-register-inline forms base)
  (if (null? forms)
      0
      (begin
        (if (library-definition? (car forms))
            (library-register (car forms) base))
        (library-register-inline (cdr forms) base))))

(define (library-standard-key? key)
  (if (< (string-length key) 7)
      #f
      (string=? (substring key 0 7) "scheme/")))

(define (library-installed-key? key)
  (if (library-standard-key? key)
      #t
      (if (< (string-length key) 5)
          #f
          (if (string=? (substring key 0 4) "npl/")
              #t
              (string=? (substring key 0 5) "srfi/")))))

(define (library-standard-available-in? key names)
  (if (null? names)
      #f
      (if (string=? key (library-name-key (car names)))
          #t
          (library-standard-available-in? key (cdr names)))))

(define (library-standard-available? key)
  (if (null? (cell-get LIBRARY-STANDARD-INDEX))
      (cell-set! LIBRARY-STANDARD-INDEX
        (parse-source-file
          (string-append (cell-get LIBRARY-STANDARD-ROOT)
                         "scheme/libraries.scm"))))
  (library-standard-available-in?
    key (cell-get LIBRARY-STANDARD-INDEX)))

(define (library-set-standard-root! root)
  (if (= (string-length root) 0)
      (fatal "standard library root must not be empty"))
  (cell-set! LIBRARY-STANDARD-ROOT
    (if (path-separator-byte? (string-byte-ref root (- (string-length root) 1)))
        root
        (string-append root "/"))))

(define (library-external-entry name)
  (let ((key (library-name-key name)))
    (let ((found (library-find key (cell-get LIBRARY-REGISTRY))))
      (if (not (null? found))
          found
          (let ((path (library-path-for-key key)))
            (record-library-input! key path)
            (let ((forms (parse-source-file path)))
              (if (if (null? forms) #t (not (null? (cdr forms))))
                  (fatal "library file must contain one definition"))
              (let ((entry (library-register (car forms) (path-dir path))))
                (if (not (string=? key (library-entry-key entry)))
                    (fatal "library file name does not match definition"))
                entry)))))))

(define (library-read-paths paths base fold-case owner-key)
  (if (null? paths)
      ()
      (if (not (datum-string? (car paths)))
          (fatal "library include path must be a string")
          (let ((path
                  (resolve-include-path
                    base (datum-string-text (car paths)))))
            (record-library-input! owner-key path)
            (append-forms
              (parse-source-file-fold path fold-case)
              (library-read-paths (cdr paths) base fold-case owner-key))))))

(define (library-expand-declarations declarations base owner-key)
  (if (null? declarations)
      ()
      (let ((declaration (car declarations)))
        (if (raw-form? declaration "include-library-declarations")
            (append-forms
              (library-expand-declarations
                (library-read-paths (cdr declaration) base #f owner-key)
                base owner-key)
              (library-expand-declarations (cdr declarations) base owner-key))
            (if (raw-form? declaration "cond-expand")
                (append-forms
                  (library-expand-declarations
                    (library-cond-select (cdr declaration)) base owner-key)
                  (library-expand-declarations (cdr declarations) base owner-key))
                (cons declaration
                  (library-expand-declarations
                    (cdr declarations) base owner-key)))))))

; Parts are (exports imports body).
(define (library-declaration-parts declarations base owner-key)
  (if (null? declarations)
      (cons () (cons () (cons () ())))
      (let ((rest
              (library-declaration-parts
                (cdr declarations) base owner-key)))
        (let ((declaration (car declarations)))
          (cond
            ((raw-form? declaration "export")
             (cons (append-forms (cdr declaration) (car rest))
               (cdr rest)))
            ((raw-form? declaration "import")
             (cons (car rest)
               (cons (append-forms
                       (cdr declaration) (car (cdr rest)))
                 (cdr (cdr rest)))))
            ((raw-form? declaration "begin")
             (cons (car rest)
               (cons (car (cdr rest))
                 (cons (append-forms
                         (cdr declaration)
                         (car (cdr (cdr rest))))
                   ()))))
            ((raw-form? declaration "include")
             (cons (car rest)
               (cons (car (cdr rest))
                 (cons (append-forms
                         (library-read-paths
                           (cdr declaration) base #f owner-key)
                         (car (cdr (cdr rest))))
                   ()))))
            ((raw-form? declaration "include-ci")
             (cons (car rest)
               (cons (car (cdr rest))
                 (cons (append-forms
                         (library-read-paths
                           (cdr declaration) base #t owner-key)
                         (car (cdr (cdr rest))))
                   ()))))
            (else (fatal "unknown library declaration")))))))

; Export/import entry is (external-name kind payload), kind 1=value, 2=syntax.
(define (library-binding name kind payload)
  (cons name (cons kind (cons payload ()))))
(define (library-binding-name binding) (car binding))
(define (library-binding-kind binding) (car (cdr binding)))
(define (library-binding-payload binding) (car (cdr (cdr binding))))

(define (core-syntax-name? name)
  (if (string=? name "quote") #t
  (if (string=? name "quasiquote") #t
  (if (string=? name "unquote") #t
  (if (string=? name "unquote-splicing") #t
  (if (string=? name "lambda") #t
  (if (string=? name "define") #t
  (if (string=? name "set!") #t
  (if (string=? name "if") #t
  (if (string=? name "begin") #t
  (if (string=? name "let") #t
  (if (string=? name "let*") #t
  (if (string=? name "letrec") #t
  (if (string=? name "letrec*") #t
  (if (string=? name "let-syntax") #t
  (if (string=? name "letrec-syntax") #t
  (if (string=? name "let-values") #t
  (if (string=? name "define-values") #t
  (if (string=? name "with-continuation-mark") #t
  (if (string=? name "with-continuation-marks") #t
  (if (string=? name "syntax-rules") #t #f)))))))))))))))))))))

; (npl control marks) declares syntax-error placeholders for the two
; continuation-mark core forms so metadata can resolve their exports.  The
; expander lowers them by name, so their export must be the core-syntax
; binding rather than the placeholder macro.
(define (library-placeholder-core-syntax? name macro)
  (if (not (null? macro))
      (if (string=? name "with-continuation-mark") #t
          (string=? name "with-continuation-marks"))
      #f))

(define (library-export-binding spec value-env macro-env)
  (let ((internal
          (if (datum-symbol? spec)
              spec
              (if (raw-form? spec "rename")
                  (begin
                    (require-raw-arity spec 2 "export rename")
                    (car (cdr spec)))
                  (fatal "malformed export spec")))))
    (if (not (datum-symbol? internal))
        (fatal "export name must be an identifier"))
    (let ((external
            (if (datum-symbol? spec)
                internal
                (car (cdr (cdr spec))))))
      (if (not (datum-symbol? external))
          (fatal "export rename needs identifiers"))
      ;; A library's own value or macro binding wins over a core-syntax name:
      ;; (rename let token) must export the library's `let` value, not core
      ;; `let` syntax.  Only the two continuation-mark core forms keep a
      ;; narrow override for their placeholder macros; a name with no local
      ;; binding still resolves to core syntax.
      (let ((value (lookup-value-binding internal value-env)))
        (if (> (string-length value) 0)
            (begin
              (register-numeric-alias!
                (datum-symbol-name external)
                (datum-symbol-name internal)
                value)
              (library-binding (datum-symbol-name external) 1 value))
            (let ((macro (lookup-macro-cell internal macro-env)))
              (if (not (null? macro))
                  (if (library-placeholder-core-syntax?
                        (datum-symbol-name internal) macro)
                      (library-binding (datum-symbol-name external) 2
                        (cell (make-core-syntax
                                (datum-symbol-name internal))))
                      (library-binding
                        (datum-symbol-name external) 2 macro))
                  (if (core-syntax-name? (datum-symbol-name internal))
                      (library-binding (datum-symbol-name external) 2
                        (cell (make-core-syntax
                                (datum-symbol-name internal))))
                      (fatal (string-append "unknown export: "
                               (datum-symbol-name internal)))))))))))

(define (library-export-bindings specs value-env macro-env)
  (if (null? specs)
      ()
      (cons (library-export-binding (car specs) value-env macro-env)
            (library-export-bindings
              (cdr specs) value-env macro-env))))

(define (library-name-listed? name identifiers)
  (if (null? identifiers)
      #f
      (if (not (datum-symbol? (car identifiers)))
          (fatal "import modifier needs identifiers")
          (if (string=? name (datum-symbol-name (car identifiers)))
              #t
              (library-name-listed? name (cdr identifiers))))))

(define (library-find-binding name bindings)
  (if (null? bindings)
      ()
      (if (string=? name (library-binding-name (car bindings)))
          (car bindings)
          (library-find-binding name (cdr bindings)))))

(define (library-validate-import-names identifiers bindings who)
  (if (null? identifiers)
      0
      (let ((identifier (car identifiers)))
        (if (not (datum-symbol? identifier))
            (fatal "import modifier needs identifiers"))
        (if (null? (library-find-binding
                     (datum-symbol-name identifier) bindings))
            (fatal (string-append who " import name not exported")))
        (library-validate-import-names
          (cdr identifiers) bindings who))))

(define (library-only-bindings bindings identifiers)
  (if (null? bindings)
      ()
      (if (library-name-listed?
            (library-binding-name (car bindings)) identifiers)
          (cons (car bindings)
                (library-only-bindings (cdr bindings) identifiers))
          (library-only-bindings (cdr bindings) identifiers))))

(define (library-except-bindings bindings identifiers)
  (if (null? bindings)
      ()
      (if (library-name-listed?
            (library-binding-name (car bindings)) identifiers)
          (library-except-bindings (cdr bindings) identifiers)
          (cons (car bindings)
                (library-except-bindings
                  (cdr bindings) identifiers)))))

(define (library-prefix-bindings bindings prefix)
  (if (null? bindings)
      ()
      (cons
        (library-binding
          (string-append prefix (library-binding-name (car bindings)))
          (library-binding-kind (car bindings))
          (library-binding-payload (car bindings)))
        (library-prefix-bindings (cdr bindings) prefix))))

(define (library-rename-name name renames)
  (if (null? renames)
      name
      (let ((rename (car renames)))
        (if (if (not (pair? rename))
                #t
                (not (= (raw-list-count rename 0) 2)))
            (fatal "malformed import rename"))
        (if (if (not (datum-symbol? (car rename)))
                #t
                (not (datum-symbol? (car (cdr rename)))))
            (fatal "import rename needs identifiers"))
        (if (string=? name (datum-symbol-name (car rename)))
            (datum-symbol-name (car (cdr rename)))
            (library-rename-name name (cdr renames))))))

(define (library-rename-bindings bindings renames)
  (if (null? bindings)
      ()
      (cons
        (library-binding
          (library-rename-name
            (library-binding-name (car bindings)) renames)
          (library-binding-kind (car bindings))
          (library-binding-payload (car bindings)))
        (library-rename-bindings (cdr bindings) renames))))

(define (library-validate-renames renames bindings)
  (if (null? renames)
      0
      (let ((rename (car renames)))
        (if (if (not (pair? rename))
                #t
                (not (= (raw-list-count rename 0) 2)))
            (fatal "malformed import rename"))
        (if (not (datum-symbol? (car rename)))
            (fatal "import rename needs identifiers"))
        (if (null? (library-find-binding
                     (datum-symbol-name (car rename)) bindings))
            (fatal "rename import name not exported"))
        (library-validate-renames (cdr renames) bindings))))

(define (library-resolve-import-set import-set)
  (if (not (pair? import-set))
      (fatal "import set must be a list"))
  (let ((head (car import-set)))
    (if (datum-symbol? head)
        (let ((name (datum-symbol-name head)))
          (cond
            ((string=? name "only")
             (if (null? (cdr import-set)) (fatal "only needs an import set"))
             (let ((bindings
                     (library-resolve-import-set
                       (car (cdr import-set)))))
               (library-validate-import-names
                 (cdr (cdr import-set)) bindings "only")
               (library-only-bindings
                 bindings (cdr (cdr import-set)))))
            ((string=? name "except")
             (if (null? (cdr import-set)) (fatal "except needs an import set"))
             (let ((bindings
                     (library-resolve-import-set
                       (car (cdr import-set)))))
               (library-validate-import-names
                 (cdr (cdr import-set)) bindings "except")
               (library-except-bindings
                 bindings (cdr (cdr import-set)))))
            ((string=? name "prefix")
             (if (not (= (raw-list-count (cdr import-set) 0) 2))
                 (fatal "prefix needs an import set and identifier"))
             (let ((prefix (car (cdr (cdr import-set)))))
               (if (not (datum-symbol? prefix))
                   (fatal "prefix needs an identifier"))
               (library-prefix-bindings
                 (library-resolve-import-set
                   (car (cdr import-set)))
                 (datum-symbol-name prefix))))
            ((string=? name "rename")
             (if (null? (cdr import-set)) (fatal "rename needs an import set"))
             (let ((bindings
                     (library-resolve-import-set
                       (car (cdr import-set)))))
               (library-validate-renames
                 (cdr (cdr import-set)) bindings)
               (library-rename-bindings
                 bindings (cdr (cdr import-set)))))
            (else
             (if (library-primitive-name? import-set)
                 (library-primitive-bindings)
                 (library-load import-set)))))
        (if (library-primitive-name? import-set)
            (library-primitive-bindings)
            (library-load import-set)))))

; ---- conflict diagnostics ----
; A value payload is the defining library's prefix (_npl_lib_N_, recorded in
; library-entry-info by library-record-load!) followed by the sanitized
; name, or a bare primitive name.  The origin is recovered only when a
; conflict is reported, so binding shapes and the normal import path are
; unchanged.  Prefixes end in "_", so _npl_lib_1_ never matches _npl_lib_10_.
(define (library-payload-has-prefix? payload prefix)
  (if (< (string-length payload) (string-length prefix))
      #f
      (string=? prefix (substring payload 0 (string-length prefix)))))

; Registry keys join name parts with "/"; show them as written in source.
(define (library-key-display key)
  (let loop ((index 0) (start 0) (out "("))
    (if (= index (string-length key))
        (string-append out (string-append (substring key start index) ")"))
        (if (= (string-byte-ref key index) 47)
            (loop (+ index 1) (+ index 1)
                  (string-append out
                    (string-append (substring key start index) " ")))
            (loop (+ index 1) start out)))))

(define (library-payload-origin payload entries)
  (if (null? entries)
      (if (mangle-library-symbol? payload)
          "a library"
          "(npl internal primitive)")
      (let ((info (cell-get (library-entry-info (car entries)))))
        (if (if (pair? info)
                (library-payload-has-prefix? payload (car info))
                #f)
            (library-key-display (library-entry-key (car entries)))
            (library-payload-origin payload (cdr entries))))))

(define (library-loading-key entries)
  (if (null? entries)
      ()
      (if (= (cell-get (library-entry-state (car entries))) 1)
          (library-entry-key (car entries))
          (library-loading-key (cdr entries)))))

(define (library-conflict-message name existing incoming)
  (let ((loading (library-loading-key (cell-get LIBRARY-REGISTRY))))
    (string-append "conflicting imported binding: " name
      (string-append " (from "
        (string-append
          (library-payload-origin existing (cell-get LIBRARY-REGISTRY))
          (string-append " and "
            (string-append
              (library-payload-origin incoming (cell-get LIBRARY-REGISTRY))
              (string-append ")"
                (if (null? loading)
                    ""
                    (string-append " while loading "
                                   (library-key-display loading)))))))))))

; Import bundle is (value-env macro-env).
(define (library-import-binding binding bundle)
  (let ((identifier (datum-symbol (library-binding-name binding))))
    (if (= (library-binding-kind binding) 1)
        (let ((existing
                (lookup-value-binding identifier (car bundle)))
              (incoming (library-binding-payload binding)))
          (cond
            ((= (string-length existing) 0)
             (cons (add-value-binding identifier incoming (car bundle))
                   (cdr bundle)))
            ((string=? existing incoming) bundle)
            ((cell-get LIBRARY-STRICT-R7RS)
             (fatal (library-conflict-message
                      (library-binding-name binding) existing incoming)))
            (else
             (cons (add-value-binding identifier incoming (car bundle))
                   (cdr bundle)))))
        (let ((existing
                (lookup-macro-cell identifier (car (cdr bundle))))
              (incoming (library-binding-payload binding)))
          (cond
            ((null? existing)
             (cons (car bundle)
               (cons (add-macro-cell-binding identifier incoming
                       (car (cdr bundle)))
                     ())))
            ((if (eq? existing incoming)
                 #t
                 (if (if (core-syntax-value? (cell-get existing))
                         (core-syntax-value? (cell-get incoming))
                         #f)
                     (string=? (core-syntax-value-name (cell-get existing))
                               (core-syntax-value-name (cell-get incoming)))
                     #f))
             bundle)
            ((cell-get LIBRARY-STRICT-R7RS)
             (fatal (string-append "conflicting imported syntax: "
                                   (library-binding-name binding))))
            (else
             (cons (car bundle)
               (cons (add-macro-cell-binding identifier incoming
                       (car (cdr bundle)))
                     ()))))))))

(define (library-import-bindings bindings bundle)
  (if (null? bindings)
      bundle
      (library-import-bindings
        (cdr bindings)
        (library-import-binding (car bindings) bundle))))

(define (library-import-sets import-sets bundle)
  (if (null? import-sets)
      bundle
      (library-import-sets
        (cdr import-sets)
        (library-import-bindings
          (library-resolve-import-set (car import-sets)) bundle))))

(define LIBRARY-PREFIX-KEYS (cell ()))

(define (library-prefix key)
  (mangle-library-prefix key))

; Emitted names carry a per-library prefix; procedure printing wants the
; source library key and the unprefixed name.
(define (library-procedure-display-name name)
  (let loop ((entries (cell-get LIBRARY-PREFIX-KEYS)))
    (if (null? entries)
        name
        (let ((prefix (car (car entries))))
          (if (if (>= (string-length name) (string-length prefix))
                  (string=? (substring name 0 (string-length prefix)) prefix)
                  #f)
              (string-append (cdr (car entries)) ":"
                             (substring name (string-length prefix)
                                        (string-length name)))
              (loop (cdr entries)))))))

(define (library-predeclare-identifiers identifiers prefix environment)
  (if (null? identifiers)
      environment
      (let ((identifier (car identifiers)))
        (if (not (datum-symbol? identifier))
            (fatal "library definition needs an identifier"))
        (let ((existing (lookup-value-binding identifier environment)))
          (if (> (string-length existing) 0)
              (cond
                ((library-payload-has-prefix? existing prefix)
                 (fatal (string-append "duplicate library definition: "
                                       (datum-symbol-name identifier))))
                ((cell-get LIBRARY-STRICT-R7RS)
                 (fatal "library definition conflicts with import"))
                (else 0))
              0))
        (library-predeclare-identifiers
          (cdr identifiers) prefix
          (add-value-binding identifier
            (string-append prefix
              (sanitize (datum-symbol-name identifier) 0 ""))
            environment)))))

(define (library-predeclare-forms forms prefix environment)
  (if (null? forms)
      environment
      (library-predeclare-forms
        (cdr forms) prefix
        (library-predeclare-identifiers
          (direct-defined-identifiers (car forms))
          prefix environment))))

(define (library-body-definition? form)
  (if (raw-form? form "define")
      #t
      (if (raw-form? form "define-values")
          #t
          (raw-form? form "define-syntax"))))

(define (library-private-initializer form prefix seq)
  (let ((name (datum-symbol (mangle-library-private-init prefix seq))))
    (cons (datum-symbol "define")
      (cons name (cons form ())))))

; Top-level begin splices into the body (R7RS 5.6.1). Every other form is
; kept as written: macro uses may expand to definitions, and expression
; results are wrapped as private initializers after expansion
; (library-wrap-expressions).
(define (library-normalize-body forms)
  (if (null? forms)
      ()
      (let ((form (car forms)))
        (if (raw-form? form "begin")
            (library-normalize-body (append-forms (cdr form) (cdr forms)))
            (cons form (library-normalize-body (cdr forms)))))))

; Expanded library body: definitions stay; anything else is evaluated for
; effect at load time through a private top-level definition.
(define (library-wrap-expressions forms prefix seq)
  (if (null? forms)
      ()
      (if (library-body-definition? (car forms))
          (cons (car forms)
                (library-wrap-expressions (cdr forms) prefix seq))
          (cons (library-private-initializer (car forms) prefix seq)
                (library-wrap-expressions (cdr forms) prefix (+ seq 1))))))

(define (library-load name)
  (let ((key (library-name-key name)))
    (let ((from-nplm ((cell-get NPLM-TRY-LOAD-HOOK) name)))
      (if from-nplm
          (begin
            (record-library-input! key
              ((cell-get NPLM-FIND-FILE-HOOK) key))
            (if (cell-get LIBRARY-LOAD-HOOK)
                ((cell-get LIBRARY-LOAD-HOOK) key ()))
            from-nplm)
          (let ((entry (library-external-entry name)))
    (let ((state (cell-get (library-entry-state entry))))
      (if (= state 1)
          (fatal (string-append "library cycle: "
                   (library-entry-key entry))))
      (if (= state 2)
          (cell-get (library-entry-exports entry))
          (begin
            (cell-set! (library-entry-state entry) 1)
            (let ((declarations
                    (library-expand-declarations
                      (cdr (cdr (library-entry-form entry)))
                      (library-entry-base entry)
                      (library-entry-key entry))))
              (let ((parts
                      (library-declaration-parts
                        declarations (library-entry-base entry)
                        (library-entry-key entry))))
                (let ((imports
                        (library-import-sets
                          (car (cdr parts))
                          (cons () (cons () ())))))
                  (let ((library-body
                          (library-normalize-body
                            (car (cdr (cdr parts))))))
                    (let ((prefix (library-prefix (library-entry-key entry)))
                          (saved-prefix (cell-get TOP-DEFINITION-PREFIX)))
                    (cell-set! LIBRARY-PREFIX-KEYS
                      (cons (cons prefix (library-entry-key entry))
                            (cell-get LIBRARY-PREFIX-KEYS)))
                    (let ((value-env
                            (library-predeclare-forms
                              library-body prefix (car imports))))
                      (cell-set! TOP-DEFINITION-PREFIX prefix)
                      (let ((expanded
                              (expand-top-group
                                library-body value-env
                                (top-syntax-cells library-body
                                                  (car (cdr imports)))
                                ())))
                        (cell-set! TOP-DEFINITION-PREFIX saved-prefix)
                        (let ((exports
                                (library-export-bindings
                                  (car parts)
                                  (cell-get TOP-VALUE-ENVIRONMENT)
                                  (cdr expanded))))
                          (library-record-load!
                            entry prefix parts (car expanded)
                            (library-wrap-expressions (car expanded) prefix 1))
                          (cell-set! (library-entry-exports entry) exports)
                          (cell-set! (library-entry-state entry) 2)
                          exports))))))))))))))))

(define (library-expand-program-conditionals forms)
  (if (null? forms)
      ()
      (let ((form (car forms)))
        (if (raw-form? form "cond-expand")
            (append-forms
              (library-expand-program-conditionals
                (library-cond-select (cdr form)))
              (library-expand-program-conditionals (cdr forms)))
            (cons form
              (library-expand-program-conditionals (cdr forms)))))))

; Result is (imports body).
(define (library-split-program forms imports body-seen)
  (if (null? forms)
      (cons (rev imports) (cons () ()))
      (let ((form (car forms)))
        (if (library-definition? form)
            (library-split-program (cdr forms) imports body-seen)
            (if (library-import? form)
                (if body-seen
                    (fatal "import must precede program body")
                    (library-split-program
                      (cdr forms)
                      (rev-into (cdr form) imports) #f))
                (let ((rest
                        (library-split-program
                          (cdr forms) imports #t)))
                  (cons (car rest)
                    (cons (cons form (car (cdr rest))) ()))))))))

(define (library-source? forms)
  (if (null? forms)
      #f
      (if (if (library-definition? (car forms))
              #t
              (if (library-import? (car forms))
                  #t
                  (raw-form? (car forms) "cond-expand")))
          #t
          (library-source? (cdr forms)))))

(define (expand-library-program forms root)
  (cell-set! TRANSCRIPTION-ALIASES ())
  (cell-set! TRANSCRIPTION-MACRO-ALIASES ())
  (cell-set! EXPAND-REQUIRE-BOUND 1)
  (cell-set! SYNTAX-MARKS (new-mark-table))
  (cell-set! SYNTAX-NEXT-MARK 0)
  (cell-set! EXPAND-NEXT-VALUE 0)
  (cell-set! LIBRARY-ROOT root)
  (cell-set! LIBRARY-REGISTRY ())
  (cell-set! LIBRARY-STANDARD-INDEX ())
  (cell-set! LIBRARY-OUTPUT ())
  (native-package-reset!)
  ((cell-get NPLM-RESET-HOOK))
  (library-register-inline forms root)
  (cell-set! LIBRARY-PRIMITIVE-MACROS
    (expand-derived-syntax
      (library-primitive-value-environment
        (library-primitive-value-names) ())))
  (let ((split
          (library-split-program
            (library-expand-program-conditionals forms) () #f)))
    (let ((imports
            (library-import-sets
              (car split)
              (cons () (cons () ())))))
      (let ((body (car (cdr split))))
        (if (cell-get LIBRARY-STRICT-R7RS)
            (library-check-top-imports body (car imports))
            0)
        (let ((value-env
                (predeclare-globals body (car imports))))
          (let ((program
                  (expand-top-group
                    body value-env
                    (top-syntax-cells body (car (cdr imports))) ())))
            (append-forms
              (cell-get LIBRARY-OUTPUT) (car program))))))))

(define (expand-source-program forms root)
  (if (library-source? forms)
      (expand-library-program forms root)
      (expand-program forms)))
