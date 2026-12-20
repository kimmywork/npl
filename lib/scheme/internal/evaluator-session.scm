; Evaluator entry points: environments, eval, load, and error text. Each
; environment owns a global table and a frontend session; forms are expanded
; by the shared frontend, compiled once (evaluator-compile.scm), and run.
; Errors are raised as R7RS error objects, as in compiled code.

; Native values of the libraries compiled into npli: the (npl internal primitive)
; names, generated from the shared primitive table, and every definition of
; the standard libraries below, each with a checksum of its source. Entry:
; (key checksum (name . value) ...). (scheme eval), (scheme load),
; (scheme repl), and (scheme r5rs) stay evaluated from source: their
; procedures act on the running evaluator's environments.
(define EVAL-NATIVE-LIBRARIES
  (%library-definitions
    (npl internal primitive) (npl internal script-path)
    (scheme internal reader)
    (scheme base) (scheme case-lambda) (scheme char)
    (scheme complex) (scheme cxr) (scheme file) (scheme inexact)
    (scheme lazy) (scheme process-context) (scheme read) (scheme time)
    (scheme write)))

(define (eval-native-definitions key)
  (cdr (cdr (assoc key EVAL-NATIVE-LIBRARIES string=?))))

(define (eval-native-names-match? definitions natives)
  (cond
    ((null? definitions) (null? natives))
    ((null? natives) #f)
    ((string=? (car (car definitions)) (car (car natives)))
     (eval-native-names-match? (cdr definitions) (cdr natives)))
    (else #f)))

(define (eval-native-library-match? library checksum definitions)
  (if (eval-native-names-match? definitions (cdr (cdr library)))
      (= (checksum) (car (cdr library)))
      #f))

; Frontend hook (src/compiler/frontend/library-definitions.scm): a library
; loaded from source is bound natively when npli was compiled from the same
; source, so its definitions and checksum agree.
(define (eval-native-match? key checksum definitions)
  (let ((library (assoc key EVAL-NATIVE-LIBRARIES string=?)))
    (if library
        (eval-native-library-match? library checksum definitions)
        #f)))

(frontend-set-native-hook! eval-native-match?)

; Declared C primitives (src/compiler/frontend/c-primitives.scm): the
; frontend names each declared C function by a row name, which is bound in
; the environment being expanded to a procedure calling the function. The
; symbol resolves through npli itself and the libraries loaded with
; npli -l (runtime/ffi.c). npl_ffi_procedure is itself a primitive table
; row, so evaluating this library from source (eval in a compiled program)
; needs no symbol lookup.
(define-c-primitive (eval-ffi-procedure (symbol string) (count fixnum)) any
  "npl_ffi_procedure")

(define EVAL-FFI-MAX-ARGUMENTS 8)

; The environment whose forms the frontend is expanding. Expansion does not
; run evaluated code (macros are syntax-rules), so it does not nest.
(define EVAL-EXPANSION-ENVIRONMENT (list #f))

(define (eval-bind-c-procedure! name procedure)
  (set-car! (eval-environment-cell (car EVAL-EXPANSION-ENVIRONMENT) name)
            procedure)
  #f)

(define (eval-c-stub-symbol? symbol)
  (if (< (string-length symbol) 8)
      #f
      (string=? (substring symbol 0 8) "npl_cfn_")))

; define-c-function calls a generated stub (src/compiler/frontend/
; c-functions.scm), which the user builds with nplc --emit=c-stubs.
(define (eval-missing-c-symbol symbol)
  (if (eval-c-stub-symbol? symbol)
      (string-append "C stub not found: " symbol
                     " (build stubs with nplc --emit=c-stubs and load them"
                     " with npli -l PATH)")
      (string-append "C function not found: " symbol
                     " (load its library with npli -l PATH)")))

(define (eval-c-procedure-problem symbol procedure name)
  (if procedure
      (eval-bind-c-procedure! name procedure)
      (eval-missing-c-symbol symbol)))

; Returns #f once name is bound, else the reason it cannot be.
(define (eval-bind-c-primitive! name symbol count)
  (if (> count EVAL-FFI-MAX-ARGUMENTS)
      (string-append "npli calls C functions of at most 8 arguments: "
                     symbol)
      (eval-c-procedure-problem symbol (eval-ffi-procedure symbol count)
                                name)))

(frontend-set-c-primitive-hook! eval-bind-c-primitive!)

(define (eval-expand-using expand expression environment)
  (let ((previous (car EVAL-EXPANSION-ENVIRONMENT)))
    (dynamic-wind
      (lambda () (set-car! EVAL-EXPANSION-ENVIRONMENT environment))
      (lambda ()
        (expand
          (eval-environment-frontend-session environment)
          expression))
      (lambda () (set-car! EVAL-EXPANSION-ENVIRONMENT previous)))))

(define (eval-expand expression environment)
  (eval-expand-using frontend-expand-datum expression environment))

; (procedure . opcode) for (scheme base)'s numeric procedures, as bound by
; eval-bind-native!; opcodes follow eval-make-fast-2.
(define EVAL-FAST-OPERATOR-NAMES '("+" "-" "*" "=" "<" ">" "<=" ">="))

(define (eval-operator-opcode name names index)
  (if (string=? name (car names))
      index
      (eval-operator-opcode name (cdr names) (+ index 1))))

(define (eval-fast-operators aliases definitions)
  (if (null? aliases)
      '()
      (let ((value (string-assoc-value (car (car aliases)) definitions)))
        (if value
            (cons (cons value (eval-operator-opcode
                                (cdr (car aliases)) EVAL-FAST-OPERATOR-NAMES 0))
                  (eval-fast-operators (cdr aliases) definitions))
            (eval-fast-operators (cdr aliases) definitions)))))

(set-car! EVAL-FAST-OPERATORS
          (eval-fast-operators (frontend-numeric-alias-suffixes)
                               (eval-native-definitions "scheme/base")))

; Pairs (name . emitted-name) are in the order of the native entry.
(define (eval-bind-native! environment pairs natives)
  (if (pair? pairs)
      (begin
        (set-car! (eval-environment-cell environment (cdr (car pairs)))
                  (cdr (car natives)))
        (eval-bind-native! environment (cdr pairs) (cdr natives)))
      EVAL-UNSPECIFIED))

; The first-class values of the unbounded inline operators accept a bounded
; number of operands (PRIMITIVE-VALUE-SPREAD); longer calls fold through
; the same operator, so each step has native semantics.
(define EVAL-SPREAD-LIMIT 6)

(define (eval-fold operator value operands)
  (if (null? operands)
      value
      (eval-fold operator (operator value (car operands)) (cdr operands))))

(define (eval-arithmetic native required)
  (lambda operands
    (if (> (length operands) (+ required EVAL-SPREAD-LIMIT))
        (eval-fold native (car operands) (cdr operands))
        (apply native operands))))

(define (eval-comparison native)
  (lambda operands
    (if (> (length operands) (+ 2 EVAL-SPREAD-LIMIT))
        (ordered-chain? native operands)
        (apply native operands))))

(define (eval-primitive-binding binding)
  (let ((name (car binding)) (value (cdr binding)))
    (cond
      ((string=? name "+") (cons name (eval-arithmetic value 0)))
      ((string=? name "*") (cons name (eval-arithmetic value 0)))
      ((string=? name "-") (cons name (eval-arithmetic value 1)))
      ((primitive-comparison-name? name) (cons name (eval-comparison value)))
      (else binding))))

(define (primitive-comparison-name? name)
  (cond
    ((string=? name "<") #t)
    ((string=? name ">") #t)
    ((string=? name "=") #t)
    ((string=? name "<=") #t)
    (else (string=? name ">="))))

(define EVAL-PRIMITIVE-BINDINGS
  (cons (cons "list" (lambda values values))
        (map eval-primitive-binding (eval-native-definitions "npl/internal/primitive"))))

(define (set-eval-standard-root! root)
  (frontend-set-standard-root! root))

; (scheme internal eval-runtime) inside npli: (scheme eval) and (scheme load) reach the
; evaluator through these names, bound per environment.
(define EVAL-RUNTIME-LIBRARY-EXPORTS
  (list
    (cons "make-environment" "%eval-make-environment")
    (cons "make-interaction-environment" "%eval-make-interaction-environment")
    (cons "evaluate" "%eval-evaluate")
    (cons "load-file" "%eval-load-file")))

(define EVAL-PROFILE-BINDINGS
  (list (cons "npl_profile_start" %count-start)
        (cons "npl_profile_register" %count-register)
        (cons "npl_profile_hit" %count-hit)
        (cons "npl_profile_test" %count-test)
        (cons "npl_profile_arm" %count-arm)
        (cons "npl_profile_choice" %count-choice)))

(define (eval-runtime-bindings environment)
  (append EVAL-PROFILE-BINDINGS (list
    (cons "%eval-make-environment" make-eval-environment-from-imports)
    (cons "%eval-make-interaction-environment" make-eval-environment)
    (cons "%eval-evaluate" eval-in-environment)
    (cons "%frontend-source-bindings" frontend-source-bindings)
    (cons "%frontend-error?" frontend-error?)
    (cons "%nplm-init-search-paths!" nplm-init-search-paths!)
    (cons "%eval-load-file"
          (lambda (filename) (eval-load-file filename environment)))
    (cons "%eval-bind-native"
          (lambda (key pairs)
            (eval-bind-native! environment pairs
                               (eval-native-definitions key)))))))

(define (eval-new-environment)
  (let ((session (make-frontend-session)))
    (frontend-register-runtime-library!
      session "scheme/internal/eval-runtime" EVAL-RUNTIME-LIBRARY-EXPORTS)
    (frontend-register-runtime-library!
      session "scheme/internal/frontend-runtime"
      (list (cons "frontend-source-bindings" "%frontend-source-bindings")
            (cons "frontend-error?" "%frontend-error?")
            (cons "nplm-init-search-paths!" "%nplm-init-search-paths!")))
    (let ((environment
            (make-eval-environment-record (eval-make-table) #t session)))
      (eval-install-bindings! environment EVAL-PRIMITIVE-BINDINGS)
      (eval-install-bindings! environment (eval-runtime-bindings environment))
      environment)))

; The interaction environment: primitives and core syntax without imports.
(define (make-eval-environment) (eval-new-environment))

; (environment import-set ...): only the imported names, then frozen.
(define (make-eval-environment-from-imports import-sets)
  (if (eval-proper-list? import-sets)
      (eval-import-environment import-sets)
      (error "environment: expected import sets")))

(define (eval-import-environment import-sets)
  (let ((environment (eval-new-environment)))
    (frontend-reset-interaction-bindings!
      (eval-environment-frontend-session environment))
    (eval-in-environment (cons 'import import-sets) environment)
    (frontend-require-bound! (eval-environment-frontend-session environment))
    (eval-environment-set-mutable! environment #f)
    environment))

(define (eval-definition-head? head)
  (memq head '(define define-syntax define-values define-record-type
               import begin-for-syntax for-syntax
               define-c-primitive define-c-struct define-c-function
               define-native-package)))

; A value binding shadows a definition keyword: the shared frontend resolves
; the head binding before treating a form as a phase/definition form (as
; head-is-core? does for compiled code).  Also inspect (begin ...) forms
; recursively so (begin (define-syntax ...)) cannot bypass immutability.
(define (eval-frozen-definition? expression environment)
  (if (not (pair? expression))
      #f
      (let ((head (car expression))
            (session (eval-environment-frontend-session environment)))
        (cond
          ((and (symbol? head) (eval-definition-head? head))
           (not (frontend-head-value-bound? session (symbol->string head))))
          ((and (eq? head 'begin)
                (not (frontend-head-value-bound? session "begin")))
           (let loop ((rest (cdr expression)))
             (cond
               ((not (pair? rest)) #f)
               ((eval-frozen-definition? (car rest) environment) #t)
               (else (loop (cdr rest))))))
          (else #f)))))

(define (eval-contains-top-define? forms)
  (let loop ((rest forms))
    (cond
      ((null? rest) #f)
      ((and (pair? (car rest)) (eq? (car (car rest)) 204)) #t)
      (else (loop (cdr rest))))))

; Every value of the last form is returned (it runs in tail position).
(define (eval-run-forms forms environment)
  (cond
    ((null? forms) EVAL-UNSPECIFIED)
    ((null? (cdr forms)) ((eval-mark-boundary
         (eval-compile (car forms) '() environment #t)) #f))
    (else
     ((eval-mark-boundary
         (eval-compile (car forms) '() environment #t)) #f)
     (eval-run-forms (cdr forms) environment))))

(define (eval-expanded forms environment)
  (if (frontend-error? forms)
      (error (frontend-error-message forms))
      (eval-run-forms forms environment)))

(define (eval-checked-expression expression environment)
  (if (eval-environment-mutable? environment)
      (eval-expanded (eval-expand expression environment) environment)
      (eval-frozen-expression expression environment)))

(define (eval-frozen-expression expression environment)
  (if (eval-frozen-definition? expression environment)
      (error "eval: immutable environment")
      (let ((forms (eval-expand expression environment)))
        (if (and (not (frontend-error? forms))
                 (eval-contains-top-define? forms))
            (error "eval: immutable environment")
            (eval-expanded forms environment)))))

(define (eval-in-environment expression environment)
  (if (eval-environment? environment)
      (eval-checked-expression expression environment)
      (error "eval: expected an environment")))

(define (eval-load-forms port environment)
  (let ((form (read port)))
    (if (eof-object? form)
        EVAL-UNSPECIFIED
        (begin
          (eval-in-environment form environment)
          (eval-load-forms port environment)))))

(define (eval-load-file filename environment)
  (if (cell-get PROFILE-MODE)
      (let ((text (read-file filename)))
        (eval-load-profiled-file filename text text environment))
      (eval-load-stream-file filename environment)))

(define (eval-load-profiled-file filename original text environment)
  (eval-with-script-file filename
    (lambda ()
      (let ((forms (with-frontend-errors
                     (lambda () (parse-source-file-input filename original text #f)))))
        (if (frontend-error? forms)
            ; The runtime reader owns extensible directives and raises its
            ; regular read errors. A failed parse has not evaluated any forms.
            (eval-with-load-port (open-input-string text) environment)
            (let ((expanded (with-frontend-errors
                              (lambda () (expand-includes forms (path-dir filename)
                                                          (list filename))))))
              (cond
                ((frontend-error? expanded)
                 (error (frontend-error-message expanded) filename))
                ((null? expanded) (%count-start #t) EVAL-UNSPECIFIED)
                (else
                 (for-each
                   (lambda (form)
                     (eval-expanded (eval-expand-using frontend-expand-raw form environment)
                                    environment))
                   expanded)
                 EVAL-UNSPECIFIED))))))))

(define (eval-load-stream-file filename environment)
  (eval-with-script-file filename
    (lambda ()
      (eval-with-load-port (open-input-file filename) environment))))

(define (eval-with-load-port port environment)
  (dynamic-wind
    (lambda () #f)
    (lambda () (eval-load-forms port environment))
    (lambda () (close-input-port port))))

(define (eval-with-script-file filename thunk)
  (let ((previous (current-script-file)))
    (dynamic-wind
      (lambda ()
        (if (not previous)
            (set-script-file! (resolve-script-path filename))
            #f))
      thunk
      (lambda ()
        (if (not previous)
            (set-script-file! previous)
            #f)))))

; Text of an uncaught raise, as compiled programs report it
; (npl_report_error_object): the message, then ": " and each irritant.
(define (eval-irritants-text irritants port)
  (if (pair? irritants)
      (begin
        (display ": " port)
        (write (car irritants) port)
        (eval-irritants-text (cdr irritants) port))
      (get-output-string port)))

(define (eval-condition-text condition)
  (if (error-object? condition)
      (let ((port (open-output-string)))
        (display (error-object-message condition) port)
        (eval-irritants-text (error-object-irritants condition) port))
      "uncaught exception"))

; True for internal emitted names (library-mangled npl__... or hygienic
; ...__syntax__... / ...__... temporaries) that are not user-visible in the REPL.
(define (eval-internal-binding-name? name)
  (let ((n (string-length name)))
    (or (= n 0)
        (char=? (string-ref name 0) #\%)
        (let loop ((i 0))
          (cond
            ((>= (+ i 1) n) #f)
            ((and (char=? (string-ref name i) #\_)
                  (char=? (string-ref name (+ i 1)) #\_))
             #t)
            (else (loop (+ i 1))))))))

; All visible binding names (globals, imported values, and macros) in
; ENVIRONMENT, as strings, for interactive REPL completion.
(define (eval-environment-names environment)
  (let ((names '())
        (table (eval-environment-table environment))
        (session (eval-environment-frontend-session environment)))
    (let* ((add! (lambda (name)
                   (when (and (string? name)
                              (> (string-length name) 0)
                              (not (char=? (string-ref name 0) #\%))
                              (not (member name names string=?)))
                     (set! names (cons name names)))))
           (add-visible-entry!
            (lambda (entry)
              (when (and (pair? entry)
                         (string? (car entry))
                         (pair? (cdr entry))
                         (eqv? (car (cdr entry)) 0))
                (add! (car entry))))))
      (let loop ((i 0))
        (when (< i (vector-length table))
          (for-each (lambda (cell)
                      (when (and (not (eq? (car cell) EVAL-UNBOUND))
                                 (string? (cdr cell))
                                 (not (eval-internal-binding-name? (cdr cell))))
                        (add! (cdr cell))))
                    (vector-ref table i))
          (loop (+ i 1))))
      (for-each add-visible-entry!
                (frontend-session-value-environment session))
      (for-each add-visible-entry!
                (frontend-session-macro-environment session))
      names)))
