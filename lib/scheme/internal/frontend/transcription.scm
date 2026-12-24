; Macro transcription hygiene (see expand-transcription in expand.scm):
; definition-producing output spliced unexpanded into a body or top level,
; and the alias environments used to expand expression output.

(define (begin-defined-identifiers form acc)
  (cond
    ((raw-form? form "begin")
     (begin-defined-list (cdr form) acc))
    ((if (raw-form? form "define") #t (raw-form? form "define*"))
     (let ((single (direct-defined-identifier form)))
       (if (null? single) acc (cons single acc))))
    ((raw-form? form "define-values")
     (append-forms (define-values-proper-formals (car (cdr form))) acc))
    ((raw-form? form "define-syntax")
     (if (datum-symbol? (car (cdr form))) (cons (car (cdr form)) acc) acc))
    (else acc)))

;; Like begin-defined-list, but only names defined as values (define,
;; define-values): syntax keywords must not be predeclared as variables.
(define (begin-defined-value-list forms acc)
  (if (pair? forms)
      (begin-defined-value-list
        (cdr forms)
        (let ((form (car forms)))
          (cond
            ((raw-form? form "begin") (begin-defined-value-list (cdr form) acc))
            ((raw-form? form "define-syntax") acc)
            (else (begin-defined-identifiers form acc)))))
      acc))

(define (begin-defined-list forms acc)
  (if (pair? forms)
      (begin-defined-list (cdr forms) (begin-defined-identifiers (car forms) acc))
      acc))

; Same name and mark: one template identifier, wherever it occurs.
(define (identifier-member? identifier identifiers)
  (if (null? identifiers)
      #f
      (if (if (eq? identifier (car identifiers))
              #t
              (if (string=? (datum-symbol-name identifier)
                            (datum-symbol-name (car identifiers)))
                  (= (identifier-mark identifier)
                     (identifier-mark (car identifiers)))
                  #f))
          #t
          (identifier-member? identifier (cdr identifiers)))))

; Free marked identifiers are kept as identifiers but re-marked with a
; fresh mark whose only binding is the definition-site one, recorded in
; TRANSCRIPTION-ALIASES (syntax.scm); value lookup consults it last.
; Quoted data stays unchanged.
;
; Every occurrence of one name gets the same alias, so a binder the output
; introduces (a lambda formal) and the references to it stay one
; identifier: the local binding is found before the alias table.

; Keywords get the same treatment through TRANSCRIPTION-MACRO-ALIASES.
(define (resolve-marked-free form mark definition-env definition-macros
                             defined)
  (resolve-marked-walk form mark definition-env definition-macros defined
                       (cell ())))

(define (resolve-marked-walk form mark definition-env definition-macros
                             defined aliases)
  (cond
    ((datum-symbol? form)
     (if (if (= (identifier-mark form) mark)
             (not (identifier-member? form defined))
             #f)
         (let ((name (datum-symbol-name form)))
           (let ((seen (string-assoc name (cell-get aliases))))
             (if (pair? seen)
                 (cdr seen)
                 (let ((resolved
                         (resolve-marked-identifier
                           form name definition-env definition-macros)))
                   (cell-set! aliases
                     (cons (cons name resolved) (cell-get aliases)))
                   resolved))))
         form))
    ; Datum atoms are tagged pairs; a vector may be a pattern (match-define).
    ((datum-vector? form)
     (datum-vector
       (resolve-marked-walk (datum-vector-items form) mark definition-env
                            definition-macros defined aliases)))
    ((syntax-atomic? form) form)
    ((pair? form)
     (if (if (datum-symbol? (car form))
             (string=? (datum-symbol-name (car form)) "quote")
             #f)
         form
         (cons (resolve-marked-walk (car form) mark definition-env
                                    definition-macros defined aliases)
               (resolve-marked-walk (cdr form) mark definition-env
                                    definition-macros defined aliases))))
    (else form)))

(define (resolve-marked-identifier form name definition-env definition-macros)
  (let* ((source (identifier-source-mark form))
         (binding (lookup-value-binding-key name source source definition-env))
         (keyword (lookup-macro-cell-key name source source definition-macros)))
    (cond
      ((> (string-length binding) 0)
       (transcription-alias form TRANSCRIPTION-ALIASES binding))
      ((not (null? keyword))
       (transcription-alias form TRANSCRIPTION-MACRO-ALIASES keyword))
      (else
       (let ((value-alias
               (lookup-value-alias name source source (cell-get TRANSCRIPTION-ALIASES)))
             (macro-alias
               (lookup-macro-alias name source source (cell-get TRANSCRIPTION-MACRO-ALIASES))))
         (cond
           ((> (string-length value-alias) 0)
            (transcription-alias form TRANSCRIPTION-ALIASES value-alias))
           ((not (null? macro-alias))
            (transcription-alias form TRANSCRIPTION-MACRO-ALIASES macro-alias))
           (else form)))))))

(define (transcription-alias form table meaning)
  (let ((alias (datum-symbol (datum-symbol-name form)))
        (alias-mark (fresh-syntax-mark)))
    (set-identifier-mark! alias alias-mark)
    (set-identifier-source-mark! alias (identifier-mark form))
    (cell-set! table
      (cons (cons (datum-symbol-name form) (cons alias-mark (cons meaning ())))
            (cell-get table)))
    alias))

; Expression output: the definition environment is visible under the
; transcription mark, layered over the use environment. One alias layer
; entry stands for the whole definition environment (syntax.scm
; lookup-value-binding-key), so nested transcriptions do not copy it.
(define (alias-value-environment definition-env mark use-env)
  (if (null? definition-env)
      use-env
      (cons (cons #f (cons mark (cons definition-env ()))) use-env)))

(define (alias-macro-environment definition-env mark use-env)
  (alias-value-environment definition-env mark use-env))
