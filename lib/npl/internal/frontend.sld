(define-library (npl internal frontend)
  (export make-frontend-session
          frontend-source-bindings
          package-meta-shared-files
          frontend-expand-datum
          frontend-register-runtime-library!
          frontend-reset-interaction-bindings!
          frontend-require-bound!
          frontend-head-value-bound?
          frontend-error?
          frontend-error-message
          frontend-set-standard-root!
          frontend-datum->runtime
          (rename core-expand-letstar frontend-expand-core-letstar)
          (rename core-body-expression frontend-core-body-expression)
          frontend-bytevector-items->runtime
          frontend-set-native-hook!
          frontend-set-strict-r7rs!
          frontend-set-c-primitive-hook!
          frontend-numeric-alias-suffixes
          (rename primitive-row frontend-primitive-row)
          display-name-of)
  (import (npl internal primitive)
          (npl internal compiler-support))
  (include "../../../src/compiler/common/base.scm")
  (include "../../../src/compiler/reader/lexer.scm")
  (include "../../../src/compiler/reader/datum.scm")
  (include "../../../src/compiler/frontend/derived.scm")
  (include "../../../src/compiler/frontend/derived-match.scm")
  (include "../../../src/compiler/frontend/syntax-bindings.scm")
  (include "../../../src/compiler/frontend/syntax-validation.scm")
  (include "../../../src/compiler/frontend/syntax.scm")
  (include "../../../src/compiler/frontend/syntax-eval.scm")
  (include "../../../src/compiler/frontend/syntax-eval-syntax.scm")
  (include "../../../src/compiler/frontend/syntax-primitives.scm")
  (include "../../../src/compiler/frontend/expand.scm")
  (include "../../../src/compiler/frontend/application.scm")
  (include "../../../src/compiler/frontend/expand-marks.scm")
  (include "../../../src/compiler/frontend/keyword-args.scm")
  (include "../../../src/compiler/frontend/expand-values.scm")
  (include "../../../src/compiler/frontend/expand-record.scm")
  (include "../../../src/compiler/frontend/expand-match.scm")
  (include "../../../src/compiler/frontend/transcription.scm")
  (include "../../../src/compiler/frontend/toplevel.scm")
  (include "../../../src/compiler/frontend/forms.scm")
  (include "../../../src/compiler/frontend/source.scm")
  (include "../../../src/compiler/frontend/primitive-table.scm")
  (include "../../../src/compiler/frontend/library-primitives.scm")
  (include "../../../src/compiler/frontend/c-structs.scm")
  (include "../../../src/compiler/frontend/c-primitives.scm")
  (include "../../../src/compiler/frontend/c-functions.scm")
  (include "../../../src/compiler/frontend/native-packages.scm")
  (include "../../../src/compiler/frontend/package-meta.scm")
  (include "../../../src/compiler/frontend/numeric-aliases.scm")
  (include "../../../src/compiler/frontend/mangle.scm")
  (include "../../../src/compiler/frontend/library.scm")
  (include "../../../src/compiler/frontend/library-paths.scm")
  (include "../../../src/compiler/frontend/platform.scm")
  (include "../../../src/compiler/frontend/library-definitions.scm")
  (begin
    (define (nplm-find-file key) #f)
    (define (nplm-try-load-library name) #f)
    (define (nplm-reset!) 0)
    (define FRONTEND-ERROR-TAG 930)
    (define FRONTEND-SESSION-TAG 931)

    (define (frontend-error message)
      (vector FRONTEND-ERROR-TAG message))

    (define (frontend-error? value)
      (if (vector? value)
          (if (> (vector-length value) 0)
              (= (vector-ref value 0) FRONTEND-ERROR-TAG)
              #f)
          #f))

    (define (frontend-error-message value) (vector-ref value 1))

    ; See src/compiler/frontend/library-definitions.scm.
    (define (frontend-set-native-hook! hook)
      (cell-set! LIBRARY-NATIVE-HOOK hook))

    (define (frontend-set-strict-r7rs! flag)
      (library-set-strict-r7rs! flag))

    (define (frontend-set-c-primitive-hook! hook)
      (cell-set! C-PRIMITIVE-HOOK hook))

    ; (suffix . operator) for the library procedures behind the public
    ; numeric operators (frontend/numeric-aliases.scm). suffix is the
    ; procedure's emitted name without its library prefix, as keys appear in
    ; %library-definitions entries.
    (define (frontend-numeric-alias-suffixes-in sources)
      (if (null? sources)
          ()
          (cons (cons (sanitize (car (car sources)) 0 "")
                      (car (cdr (car sources))))
                (frontend-numeric-alias-suffixes-in (cdr sources)))))

    (define (frontend-numeric-alias-suffixes)
      (frontend-numeric-alias-suffixes-in PUBLIC-NUMERIC-ALIAS-SOURCES))

    (define (with-frontend-errors thunk)
      (call/cc
        (lambda (return)
          (let ((previous (cell-get FRONTEND-ERROR-HANDLER)))
            (dynamic-wind
              (lambda ()
                (cell-set! FRONTEND-ERROR-HANDLER
                  (lambda (message)
                    (return (frontend-error message)))))
              thunk
              (lambda ()
                (cell-set! FRONTEND-ERROR-HANDLER previous)))))))

    (define (frontend-capture-state! session)
      (vector-set! session 3 (cell-get DATUM-LABELS))
      (vector-set! session 4 (cell-get ACTIVE-DATUM-LABELS))
      (vector-set! session 5 (cell-get QUASIQUOTE-LEVEL))
      (vector-set! session 6 (cell-get SYNTAX-MARKS))
      (vector-set! session 7 (cell-get SYNTAX-NEXT-MARK))
      (vector-set! session 8 (cell-get CURRENT-PATTERN-VARIABLES))
      (vector-set! session 9 (cell-get CURRENT-REPEAT-DRIVER-DEPTH))
      (vector-set! session 10 (cell-get EXPAND-NEXT-VALUE))
      (vector-set! session 11 (cell-get EXPAND-REQUIRE-BOUND))
      (vector-set! session 12 (cell-get LIBRARY-ROOT))
      (vector-set! session 13 (cell-get LIBRARY-STANDARD-INDEX))
      (vector-set! session 14 (cell-get LIBRARY-REGISTRY))
      (vector-set! session 15 (cell-get LIBRARY-OUTPUT))
      (vector-set! session 16 (cell-get LIBRARY-PRIMITIVE-MACROS))
      (vector-set! session 17 (cell-get LIBRARY-STRICT-R7RS))
      (vector-set! session 18 (cell-get TRANSCRIPTION-ALIASES))
      (vector-set! session 19 (cell-get TRANSCRIPTION-MACRO-ALIASES))
      (vector-set! session 20 (cell-get PHASE-VALUE-ENV))
      (vector-set! session 21 (cell-get PHASE-MACRO-ENV))
      (vector-set! session 22 (cell-get SYNTAX-EVAL-LOCAL-MACROS))
      (vector-set! session 23 (cell-get SYNTAX-SOURCE-MARKS))
      (vector-set! session 24 (cell-get TOP-DEFINITION-PREFIX))
      (vector-set! session 25 (cell-get TOP-VALUE-ENVIRONMENT))
      (vector-set! session 26 (cell-get SYNTAX-EVAL-DEFINITION-ENV))
      (vector-set! session 27 (cell-get SYNTAX-EVAL-DEFINITION-MACRO-ENV))
      (vector-set! session 28 (cell-get SYNTAX-EVAL-USE-ENV))
      (vector-set! session 29 (cell-get SYNTAX-EVAL-MARK))
      (vector-set! session 30 (cell-get SYNTAX-EVAL-CONTEXT))
      session)

    (define (frontend-activate-state! session)
      (cell-set! DATUM-LABELS (vector-ref session 3))
      (cell-set! ACTIVE-DATUM-LABELS (vector-ref session 4))
      (cell-set! QUASIQUOTE-LEVEL (vector-ref session 5))
      (cell-set! SYNTAX-MARKS (vector-ref session 6))
      (cell-set! SYNTAX-NEXT-MARK (vector-ref session 7))
      (cell-set! CURRENT-PATTERN-VARIABLES (vector-ref session 8))
      (cell-set! CURRENT-REPEAT-DRIVER-DEPTH (vector-ref session 9))
      (cell-set! EXPAND-NEXT-VALUE (vector-ref session 10))
      (cell-set! EXPAND-REQUIRE-BOUND (vector-ref session 11))
      (cell-set! LIBRARY-ROOT (vector-ref session 12))
      (cell-set! LIBRARY-STANDARD-INDEX (vector-ref session 13))
      (cell-set! LIBRARY-REGISTRY (vector-ref session 14))
      (cell-set! LIBRARY-OUTPUT (vector-ref session 15))
      (cell-set! LIBRARY-PRIMITIVE-MACROS (vector-ref session 16))
      (cell-set! LIBRARY-STRICT-R7RS (vector-ref session 17))
      (cell-set! TRANSCRIPTION-ALIASES (vector-ref session 18))
      (cell-set! TRANSCRIPTION-MACRO-ALIASES (vector-ref session 19))
      (cell-set! PHASE-VALUE-ENV (vector-ref session 20))
      (cell-set! PHASE-MACRO-ENV (vector-ref session 21))
      (cell-set! SYNTAX-EVAL-LOCAL-MACROS (vector-ref session 22))
      (cell-set! SYNTAX-SOURCE-MARKS (vector-ref session 23))
      (cell-set! TOP-DEFINITION-PREFIX (vector-ref session 24))
      (cell-set! TOP-VALUE-ENVIRONMENT (vector-ref session 25))
      (cell-set! SYNTAX-EVAL-DEFINITION-ENV (vector-ref session 26))
      (cell-set! SYNTAX-EVAL-DEFINITION-MACRO-ENV (vector-ref session 27))
      (cell-set! SYNTAX-EVAL-USE-ENV (vector-ref session 28))
      (cell-set! SYNTAX-EVAL-MARK (vector-ref session 29))
      (cell-set! SYNTAX-EVAL-CONTEXT (vector-ref session 30))
      session)

    (define (frontend-blank-session)
      (vector FRONTEND-SESSION-TAG () ()
              () () 0 () 0 () 1000000000 0 0
              "" () () () () #f () ()
              () () () () "" ()
              () () () 0 ()))

    (define (frontend-current-state)
      (frontend-capture-state! (frontend-blank-session)))

    ; Stage a session so a failed expansion cannot commit half of its state.
    ; frontend-expand-form writes slots 0-2 directly and frontend-capture-
    ; state! writes the remaining global cells; both must reach the live
    ; session together, only after lower-program succeeds.
    ; Phase frames must stay shared with syntax closures captured in an
    ; earlier form: a deep copy would hide later, successful `set!` updates
    ; from those closures.  Instead, snapshot every mutable cons cell of the
    ; phase environment and restore the recorded car/cdr only when an
    ; expansion fails (syntax-eval-set! uses set-cdr!, syntax-env-set! uses
    ; set-car!).  An identity memo keeps shared/aliased cells to one entry
    ; and stops cycles.
    (define (frontend-snapshot-cons value seen out)
      (if (not (pair? value))
          out
          (if (frontend-memo-find seen value)
              out
              (begin
                (frontend-memo-put! seen value #t)
                (cons (cons value
                        (cons (car value) (cons (cdr value) ())))
                      (frontend-snapshot-cons (car value) seen
                        (frontend-snapshot-cons (cdr value) seen out)))))))

    (define (frontend-snapshot-phase-env)
      (frontend-snapshot-cons (cell-get PHASE-VALUE-ENV)
                              (frontend-memo-make) ()))

    (define (frontend-restore-snapshot snapshot)
      (if (null? snapshot)
          #t
          (begin
            ; Write only fields that actually changed.  Quoted phase values
            ; are frozen literal pairs; set-car! on an unchanged one would
            ; raise "cannot mutate a literal" and abort the rollback.
            (let ((entry (car snapshot)))
              (if (eq? (car (car entry)) (car (cdr entry)))
                  #t
                  (set-car! (car entry) (car (cdr entry))))
              (if (eq? (cdr (car entry)) (car (cdr (cdr entry))))
                  #t
                  (set-cdr! (car entry) (car (cdr (cdr entry))))))
            (frontend-restore-snapshot (cdr snapshot)))))

    (define (frontend-copy-session session)
      (let ((count (vector-length session)))
        (list->vector
          (let loop ((index 0))
            (if (= index count)
                ()
                (cons (vector-ref session index)
                      (loop (+ index 1))))))))

    (define (frontend-commit-session! from to)
      (let loop ((index 0))
        (if (= index (vector-length to))
            to
            (begin
              (vector-set! to index (vector-ref from index))
              (loop (+ index 1))))))

    (define (frontend-set-standard-root! root)
      (library-set-standard-root! root))

    (define (frontend-reset-library-state)
      (cell-set! LIBRARY-ROOT "")
      (cell-set! LIBRARY-REGISTRY ())
      (cell-set! LIBRARY-STANDARD-INDEX ())
      (cell-set! LIBRARY-OUTPUT ())
      (cell-set! LIBRARY-STRICT-R7RS #f))

    (define (make-frontend-session)
      (let ((previous (frontend-current-state))
            (session (frontend-blank-session)))
        (cell-set! EXPAND-REQUIRE-BOUND 0)
        (cell-set! TRANSCRIPTION-ALIASES ())
        (cell-set! TRANSCRIPTION-MACRO-ALIASES ())
        (cell-set! SYNTAX-MARKS (new-mark-table))
        (cell-set! SYNTAX-SOURCE-MARKS (new-mark-table))
        (cell-set! SYNTAX-NEXT-MARK 0)
        (cell-set! EXPAND-NEXT-VALUE 0)
        (cell-set! PHASE-VALUE-ENV ())
        (cell-set! PHASE-MACRO-ENV ())
        (cell-set! SYNTAX-EVAL-LOCAL-MACROS ())
        (cell-set! TOP-DEFINITION-PREFIX "")
        (cell-set! TOP-VALUE-ENVIRONMENT ())
        (cell-set! SYNTAX-EVAL-DEFINITION-ENV ())
        (cell-set! SYNTAX-EVAL-DEFINITION-MACRO-ENV ())
        (cell-set! SYNTAX-EVAL-USE-ENV ())
        (cell-set! SYNTAX-EVAL-MARK 0)
        (cell-set! SYNTAX-EVAL-CONTEXT ())
        (frontend-reset-library-state)
        (let ((derived (expand-derived-syntax ())))
          (cell-set! LIBRARY-PRIMITIVE-MACROS derived)
          (vector-set! session 2 derived))
        (frontend-capture-state! session)
        (frontend-activate-state! previous)
        session))

    (define (frontend-runtime-bindings exports)
      (if (null? exports)
          ()
          (cons
            (library-binding (car (car exports)) 1 (cdr (car exports)))
            (frontend-runtime-bindings (cdr exports)))))

    (define (frontend-register-runtime-library! session key exports)
      (let ((previous (frontend-current-state)))
        (frontend-activate-state! session)
        (let ((entry (library-entry key () "")))
          (cell-set! (library-entry-state entry) 2)
          (cell-set! (library-entry-exports entry)
                     (frontend-runtime-bindings exports))
          (cell-set! LIBRARY-REGISTRY
                     (cons entry (cell-get LIBRARY-REGISTRY))))
        (frontend-capture-state! session)
        (frontend-activate-state! previous)
        session))

    (define (frontend-require-bound! session)
      (vector-set! session 11 2)
      session)

    ; Resolve a source name the same way head-is-core? does: a value binding
    ; under a definition keyword shadows the keyword.  The evaluator uses
    ; this to reject only genuine definitions in a frozen environment.
    (define (frontend-head-value-bound? session name)
      (head-value-bound? (datum-symbol name)
                         (frontend-session-value-environment session)))

    (define (frontend-reset-interaction-bindings! session)
      (vector-set! session 1 '())
      (vector-set! session 2 '())
      session)

    (define (frontend-session-value-environment session)
      (vector-ref session 1))

    (define (frontend-session-macro-environment session)
      (vector-ref session 2))

    (define (frontend-session-set-value-environment! session environment)
      (vector-set! session 1 environment))

    (define (frontend-session-set-macro-environment! session environment)
      (vector-set! session 2 environment))

    (define (frontend-import-form session form)
      (cell-set! LIBRARY-OUTPUT ())
      (let ((bundle
              (library-import-sets
                (cdr form)
                (cons (frontend-session-value-environment session)
                      (cons
                        (frontend-session-macro-environment session) ())))))
        (frontend-session-set-value-environment! session (car bundle))
        (frontend-session-set-macro-environment!
          session (car (cdr bundle)))
        (lower-program (cell-get LIBRARY-OUTPUT))))

    (define (frontend-expand-form session form)
      (if (raw-form? form "import")
          (frontend-import-form session form)
          (let ((value-environment
                  (predeclare-global-identifiers
                    (direct-defined-identifiers form)
                    (frontend-session-value-environment session))))
            (let ((expanded
                    (expand-top-group
                      (cons form ()) value-environment
                      (frontend-session-macro-environment session) ())))
              ; The final value environment includes names defined by
              ; spliced begin forms and macro output.
              (frontend-session-set-value-environment!
                session (cell-get TOP-VALUE-ENVIRONMENT))
              (frontend-session-set-macro-environment!
                session (cdr expanded))
              (lower-program (car expanded))))))

    (define (frontend-runtime-symbol name)
      (string->symbol name))

    (define (frontend-write-bytevector-items items port)
      (if (null? items)
          (get-output-bytevector port)
          (begin
            (write-u8 (car items) port)
            (frontend-write-bytevector-items (cdr items) port))))

    (define (frontend-runtime-bytevector items)
      (frontend-write-bytevector-items items (open-output-bytevector)))

    (define (frontend-bytevector-items->runtime items)
      (frontend-runtime-bytevector items))

    ; Identity-indexed memo table shared by both datum conversion directions.
    ; An association list made conversion of large datums quadratic; eq?-keyed
    ; hash tables keep every node lookup amortized constant time.  Registering
    ; the destination before converting children preserves sharing and cycles.
    (define (frontend-memo-make) (npl_make_hash_table 0 #f #f 0))
    (define (frontend-memo-find memo key)
      (npl_hash_table_ref memo key #f))
    (define (frontend-memo-put! memo key destination)
      (npl_hash_table_set memo key destination))

    (define (frontend-false-list n acc)
      (if (= n 0) acc (frontend-false-list (- n 1) (cons #f acc))))

    (define (frontend-datum->runtime-seen datum memo)
      (let ((existing (frontend-memo-find memo datum)))
        (if existing
            existing
            (cond
              ((number? datum) datum)
              ((null? datum) ())
              ((datum-symbol? datum)
               (frontend-runtime-symbol (datum-symbol-name datum)))
              ((datum-keyword? datum)
               (string->keyword (datum-keyword-name datum)))
              ; A copy: the evaluator marks constants immutable
              ; (evaluator-compile.scm eval-literal), and the datum's text belongs
              ; to the frontend.
              ((datum-string? datum)
               (let ((text (datum-string-text datum)))
                 (substring text 0 (string-length text))))
              ((datum-char? datum) (integer->char (datum-char-code datum)))
              ((datum-vector? datum)
               (let* ((items (datum-vector-items datum))
                      (count (raw-list-count items 0))
                      (vec (list->vector (frontend-false-list count ()))))
                 (frontend-memo-put! memo datum vec)
                 (let loop ((rest items) (i 0))
                   (if (null? rest)
                       vec
                       (begin
                         (vector-set! vec i
                                      (frontend-datum->runtime-seen (car rest) memo))
                         (loop (cdr rest) (+ i 1)))))))
              ((datum-bytevector? datum)
               (frontend-runtime-bytevector (datum-bytevector-items datum)))
              ((datum-true? datum) #t)
              ((datum-false? datum) #f)
              ((pair? datum)
               (let ((cell-pair (cons #f #f)))
                 (frontend-memo-put! memo datum cell-pair)
                 (set-car! cell-pair (frontend-datum->runtime-seen (car datum) memo))
                 (set-cdr! cell-pair (frontend-datum->runtime-seen (cdr datum) memo))
                 cell-pair))
              (else (fatal "cannot convert frontend datum"))))))

    (define (frontend-datum->runtime datum)
      (frontend-datum->runtime-seen datum (frontend-memo-make)))

    (define (frontend-bytevector->list bv index len)
      (if (= index len)
          ()
          (cons (bytevector-u8-ref bv index)
                (frontend-bytevector->list bv (+ index 1) len))))

    (define (frontend-vector->datum-list vec index len memo)
      (if (= index len)
          ()
          (cons (frontend-runtime->datum-seen (vector-ref vec index) memo)
                (frontend-vector->datum-list vec (+ index 1) len memo))))

    ; Direct in-memory conversion from runtime Scheme datum to frontend datum,
    ; preserving shared/cyclic structure without write+reparse overhead.
    (define (frontend-runtime->datum-seen value memo)
      (let ((existing (frontend-memo-find memo value)))
        (if existing
            existing
            (cond
              ((null? value) ())
              ((eq? value #t) (datum-true))
              ((eq? value #f) (datum-false))
              ((number? value) value)
              ((symbol? value) (datum-symbol (symbol->string value)))
              ((keyword? value) (datum-keyword (keyword->string value)))
              ((string? value) (datum-string value))
              ((char? value) (datum-char (char->integer value)))
              ((bytevector? value)
               (datum-bytevector
                 (frontend-bytevector->list value 0 (bytevector-length value))))
              ((vector? value)
               (let ((box (datum-vector ())))
                 (frontend-memo-put! memo value box)
                 (set-cdr! box
                   (frontend-vector->datum-list
                     value 0 (vector-length value) memo))
                 box))
              ((pair? value)
               (let ((cell-pair (cons #f #f)))
                 (frontend-memo-put! memo value cell-pair)
                 (set-car! cell-pair
                   (frontend-runtime->datum-seen (car value) memo))
                 (set-cdr! cell-pair
                   (frontend-runtime->datum-seen (cdr value) memo))
                 cell-pair))
              (else (fatal "cannot evaluate non-datum value"))))))

    (define (frontend-runtime->datum value)
      (frontend-runtime->datum-seen value (frontend-memo-make)))

    ; Resolve the identifiers of one editor buffer using the regular expander.
    ; Restrict observations to the input tokens, excluding library dependencies.
    (define (frontend-source-bindings text directory)
      (let ((spans (new-mark-table)) (rows (npl_make_hash_table 1 #f #f 0))
            (result (cell ())) (previous (frontend-current-state))
            (session (make-frontend-session))
            (c-hook (cell-get C-PRIMITIVE-HOOK))
            (native-hook (cell-get LIBRARY-NATIVE-HOOK))
            (packages (cell-get NATIVE-PACKAGES))
            (old-spans (cell-get LEX-SOURCE-SPANS))
            (old-hook (cell-get SOURCE-BINDING-HOOK)))
        (dynamic-wind
          (lambda ()
            (frontend-activate-state! session)
            (cell-set! C-PRIMITIVE-HOOK #f)
            (cell-set! LIBRARY-NATIVE-HOOK #f)
            (cell-set! LEX-SOURCE-SPANS spans))
          (lambda ()
            (with-frontend-errors
              (lambda ()
                (let ((forms (parse-source-text text)))
                  (cell-set! LEX-SOURCE-SPANS #f)
                  (cell-set! SOURCE-BINDING-HOOK
                    (lambda (id emitted)
                      (let ((span (npl_hash_table_ref spans id #f)))
                        (if span
                            (let ((row (npl_hash_table_ref rows (car span) #f)))
                              (if row (set-cdr! row emitted)
                                  (let ((entry (cons span emitted)))
                                    (npl_hash_table_set rows (car span) entry)
                                    (cell-set! result (cons entry (cell-get result))))))))))
                  (expand-source-program forms directory)
                  (cell-get result)))))
          (lambda ()
            (cell-set! LEX-SOURCE-SPANS old-spans)
            (cell-set! SOURCE-BINDING-HOOK old-hook)
            (cell-set! NATIVE-PACKAGES packages)
            (cell-set! C-PRIMITIVE-HOOK c-hook)
            (cell-set! LIBRARY-NATIVE-HOOK native-hook)
            (frontend-activate-state! previous)))))

    (define (frontend-expand-datum session datum)
      (let ((previous (frontend-current-state))
            (staging (frontend-copy-session session))
            (snapshot (cell ()))
            (committed #f))
        (dynamic-wind
          (lambda ()
            (frontend-activate-state! staging)
            (cell-set! snapshot (frontend-snapshot-phase-env)))
          (lambda ()
            (let ((result
                    (with-frontend-errors
                      (lambda ()
                        (frontend-expand-form
                          staging (frontend-runtime->datum datum))))))
              (if (not (frontend-error? result))
                  (begin
                    (frontend-capture-state! staging)
                    (frontend-commit-session! staging session)
                    (set! committed #t)))
              result))
          ; A primitive error can escape the value thunk through the runtime
          ; handler stack without producing a frontend-error object.  The
          ; after thunk restores the phase snapshot on ANY abnormal exit.
          (lambda ()
            (if (not committed)
                (frontend-restore-snapshot (cell-get snapshot))
                #t)
            (frontend-activate-state! previous)))))))
