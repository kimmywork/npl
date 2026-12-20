; Syntax-rule matching, template transcription, and transformer construction.

; A syntax-rules transformer: the optional ellipsis identifier (else
; "..."), the literal identifiers, the annotated rules, and the value and
; macro environments of its definition site. Defined before its first use:
; in a library body ((scheme internal frontend)) a name defined by macro output is not
; bound before the macro use.
(define-record-type syntax-transformer
  (make-syntax-transformer ellipsis literals rules definition-env
                           definition-macro-env)
  syntax-transformer?
  (ellipsis transformer-ellipsis)
  (literals transformer-literals)
  (rules transformer-rules)
  (definition-env transformer-definition-env)
  (definition-macro-env transformer-definition-macro-env))

(define-record-type procedural-transformer
  (make-procedural-transformer specification definition-env
                                definition-macro-env)
  procedural-transformer?
  (specification procedural-transformer-specification)
  (definition-env procedural-transformer-definition-env)
  (definition-macro-env procedural-transformer-definition-macro-env))

(define (lambda-transformer? specification)
  (if (raw-form? specification "lambda")
      (let ((formals (car (cdr specification))))
        (if (datum-symbol? formals) #t (pair? formals)))
      #f))

(define (declarative-clause? clause)
  (if (pair? clause)
      (if (if (pair? (car clause)) (datum-symbol? (car (car clause))) #f)
          (if (if (pair? (cdr clause)) (null? (cdr (cdr clause))) #f)
              (raw-form? (car (cdr clause)) "syntax")
              #f)
          #f)
      #f))

(define (declarative-clauses? clauses)
  (if (null? clauses)
      #t
      (if (declarative-clause? (car clauses))
          (declarative-clauses? (cdr clauses))
          #f)))

; A syntax-case whose every clause is (pattern (syntax template)) and whose
; subject is the lambda's sole parameter is lowered to syntax-rules. Anything
; else in a lambda transformer is procedural and evaluated by syntax-eval.scm.
(define (declarative-syntax-case? specification)
  (if (raw-form? specification "lambda")
      (let ((formals (car (cdr specification)))
            (body (cdr (cdr specification))))
        (if (if (pair? formals)
                (if (null? (cdr formals)) (datum-symbol? (car formals)) #f)
                #f)
            (if (if (pair? body) (null? (cdr body)) #f)
                (let ((form (car body)))
                  (if (raw-form? form "syntax-case")
                      (if (if (pair? (cdr form))
                              (if (pair? (cdr (cdr form)))
                                  (if (datum-symbol? (car (cdr form)))
                                      (string=? (datum-symbol-name (car (cdr form)))
                                                (datum-symbol-name (car formals)))
                                      #f)
                                  #f)
                              #f)
                          (declarative-clauses? (cdr (cdr (cdr form))))
                          #f)
                      #f))
                #f)
            #f))
      #f))

(define (parse-syntax-case specification definition-env definition-macro-env)
  (let* ((lambda-body (car (cdr (cdr specification))))
         (parts (cdr lambda-body)))
    (if (null? parts) (fatal "syntax-case needs an expression"))
    (let ((literals (car (cdr parts)))
          (clauses (cdr (cdr parts))))
      (validate-literals literals)
      (if (null? clauses) (fatal "syntax-case needs a clause"))
      (let ((rules
              (let loop ((items clauses) (result ()))
                (if (null? items)
                    (rev result)
                    (let ((clause (car items)))
                      (if (not (pair? clause))
                          (fatal "malformed syntax-case clause"))
                      (let ((pattern (car clause))
                            (body (car (cdr clause))))
                        (if (not (raw-form? body "syntax"))
                            (fatal "syntax-case template must use syntax"))
                        (loop (cdr items)
                              (cons (cons pattern
                                          (cons (car (cdr body)) ()))
                                    result))))))))
        (make-syntax-transformer "..." literals
                                 (validate-rules rules literals "...")
                                 definition-env definition-macro-env)))))

(define (parse-syntax-rules-form specification definition-env
                                  definition-macro-env)
  (let ((parts (cdr specification)))
    (if (null? parts) (fatal "syntax-rules needs literals and rules"))
    (let ((ellipsis
            (if (datum-symbol? (car parts))
                (datum-symbol-name (car parts))
                "...")))
      (let ((after-ellipsis
              (if (datum-symbol? (car parts)) (cdr parts) parts)))
        (if (null? after-ellipsis)
            (fatal "syntax-rules needs literals and rules"))
        (let ((literals (car after-ellipsis)))
          (let ((rules (cdr after-ellipsis)))
            (validate-literals literals)
            (if (null? rules) (fatal "syntax-rules needs a rule"))
            (let ((annotated-rules
                    (validate-rules rules literals ellipsis)))
              (make-syntax-transformer ellipsis literals annotated-rules
                                       definition-env
                                       definition-macro-env))))))))

(define (parse-syntax-rules specification definition-env definition-macro-env)
  (profile-forget-transformer-spans! specification)
  (if (raw-form? specification "syntax-rules")
      (parse-syntax-rules-form specification definition-env
                               definition-macro-env)
      (if (lambda-transformer? specification)
          (if (declarative-syntax-case? specification)
              (parse-syntax-case specification definition-env
                                 definition-macro-env)
              (make-procedural-transformer specification definition-env
                                           definition-macro-env))
          (fatal "transformer must be syntax-rules or lambda"))))

; A pattern variable's binding: its name, the ellipsis path it was matched
; at, and the matched input.
(define-record-type syntax-capture
  (make-syntax-capture name path value) syntax-capture?
  (name capture-name)
  (path capture-path)
  (value capture-value))

(define (add-capture name path value captures)
  (cons (make-syntax-capture name path value) captures))

(define (path-prefix? prefix path)
  (if (null? prefix)
      #t
      (if (null? path)
          #f
          (if (= (car prefix) (car path))
              (path-prefix? (cdr prefix) (cdr path))
              #f))))

(define (path-drop-prefix prefix path)
  (if (null? prefix)
      path
      (path-drop-prefix (cdr prefix) (cdr path))))

(define (path-append-index path index)
  (if (null? path)
      (cons index ())
      (cons (car path) (path-append-index (cdr path) index))))

(define (syntax-path-length path)
  (if (null? path) 0 (+ 1 (syntax-path-length (cdr path)))))

(define (path-take path count)
  (if (= count 0)
      ()
      (cons (car path) (path-take (cdr path) (- count 1)))))

(define (capture-exact name path captures)
  (if (null? captures)
      ()
      (let ((capture (car captures)))
        (if (if (string=? name (capture-name capture))
                (number-list=? path (capture-path capture))
                #f)
            capture
            (capture-exact name path (cdr captures))))))

(define (capture-next-count name path captures count)
  (if (null? captures)
      count
      (let ((capture (car captures)))
        (if (if (string=? name (capture-name capture))
                (path-prefix? path (capture-path capture))
                #f)
            (let ((rest (path-drop-prefix path (capture-path capture))))
              (if (null? rest)
                  (capture-next-count name path (cdr captures) count)
                  (let ((next (+ (car rest) 1)))
                    (capture-next-count name path (cdr captures)
                      (if (> next count) next count)))))
            (capture-next-count name path (cdr captures) count)))))

(define (match-pattern pattern input transformer use-env captures path)
  (let ((literals (transformer-literals transformer)))
    (let ((ellipsis (transformer-ellipsis transformer)))
      (cond
        ((datum-symbol? pattern)
         (let ((name (datum-symbol-name pattern)))
           (cond
             ; A literal _ matches only _ (R7RS 4.3.2); otherwise _ is the
             ; wildcard.
             ((if (string=? name "_") (not (literal-identifier? pattern literals)) #f)
              captures)
             ((active-ellipsis? pattern ellipsis literals)
              (fatal "misplaced ellipsis in pattern"))
             ((literal-identifier? pattern literals)
              (if (literal-identifier-match?
                    pattern input
                    (transformer-definition-env transformer) use-env)
                  captures
                  MATCH-FAIL))
             (else (add-capture (pattern-key pattern) path input captures)))))
        ((datum-keyword? pattern)
         (if (syntax-equal? pattern input) captures MATCH-FAIL))
        ((datum-vector? pattern)
         (if (datum-vector? input)
             (match-pattern-list (datum-vector-items pattern)
                                 (datum-vector-items input)
                                 transformer use-env captures path)
             MATCH-FAIL))
        ((datum-bytevector? pattern)
         (if (syntax-equal? pattern input) captures MATCH-FAIL))
        ((datum-string? pattern)
         (if (syntax-equal? pattern input) captures MATCH-FAIL))
        ((datum-char? pattern)
         (if (syntax-equal? pattern input) captures MATCH-FAIL))
        ((datum-true? pattern)
         (if (datum-true? input) captures MATCH-FAIL))
        ((datum-false? pattern)
         (if (datum-false? input) captures MATCH-FAIL))
        ((pair? pattern)
         ; Frontend atoms (symbols, strings, ...) are tagged pairs: a list
         ; pattern matches only list structure, including () for (p ...).
         (if (if (null? input)
                 #t
                 (if (pair? input) (not (syntax-atomic? input)) #f))
             (match-pattern-list pattern input transformer use-env
                                 captures path)
             MATCH-FAIL))
        (else (if (syntax-equal? pattern input) captures MATCH-FAIL))))))

(define (match-pattern-list patterns input transformer use-env captures path)
  (if (null? patterns)
      (if (null? input) captures MATCH-FAIL)
      (if (syntax-atomic? patterns)
          (match-pattern patterns input transformer use-env captures path)
          (if (pair? patterns)
              (if (if (pair? (cdr patterns))
                      (active-ellipsis?
                        (car (cdr patterns))
                        (transformer-ellipsis transformer)
                        (transformer-literals transformer))
                      #f)
                  (match-repeated-pattern
                    (car patterns) (cdr (cdr patterns)) input
                    transformer use-env captures path 0)
                  (if (if (pair? input) (syntax-atomic? input) #t)
                      MATCH-FAIL
                      (let ((head-captures
                              (match-pattern (car patterns) (car input)
                                transformer use-env captures path)))
                        (if (eq? head-captures MATCH-FAIL)
                            MATCH-FAIL
                            (match-pattern-list
                              (cdr patterns) (cdr input)
                              transformer use-env head-captures path)))))
              (match-pattern patterns input transformer use-env captures path)))))

(define (match-repeated-pattern repeated suffix input transformer use-env
                                captures path index)
  (let ((consume-result
          (if (if (pair? input) (not (syntax-atomic? input)) #f)
              (let ((next-captures
                      (match-pattern repeated (car input)
                        transformer use-env captures
                        (path-append-index path index))))
                (if (eq? next-captures MATCH-FAIL)
                    MATCH-FAIL
                    (match-repeated-pattern
                      repeated suffix (cdr input)
                      transformer use-env next-captures path (+ index 1))))
              MATCH-FAIL)))
    (if (eq? consume-result MATCH-FAIL)
        (match-pattern-list suffix input transformer use-env captures path)
        consume-result)))

(define (merge-repeat-count current candidate)
  (if (= candidate NO-REPEAT-COUNT)
      current
      (if (= current NO-REPEAT-COUNT)
          candidate
          (if (= current candidate)
              current
              (fatal "inconsistent ellipsis repetition lengths")))))

(define (template-repeat-count template transformer captures path)
  (let ((driver-depth
          (template-repeat-driver-depth
            template transformer (syntax-path-length path) NO-REPEAT-COUNT)))
    (cell-set! CURRENT-REPEAT-DRIVER-DEPTH driver-depth)
    (template-repeat-count-in template transformer captures
                              path NO-REPEAT-COUNT)))

(define (template-repeat-driver-depth template transformer path-depth current)
  (cond
    ((datum-symbol? template)
     (let ((descriptor
             (string-assoc
               (pattern-key template)
               (cell-get CURRENT-PATTERN-VARIABLES))))
       (if (null? descriptor)
           current
           (if (> (cdr descriptor) path-depth)
               (if (< (cdr descriptor) current)
                   (cdr descriptor)
                   current)
               current))))
    ((datum-vector? template)
     (template-repeat-driver-depth
       (datum-vector-items template) transformer path-depth current))
    ((datum-string? template) current)
    ((datum-char? template) current)
    ((datum-bytevector? template) current)
    ((datum-true? template) current)
    ((datum-false? template) current)
    ((pair? template)
     (if (escaped-ellipsis-template? template transformer)
         current
         (template-repeat-driver-depth
           (cdr template) transformer path-depth
           (template-repeat-driver-depth
             (car template) transformer path-depth current))))
    (else current)))

(define (template-repeat-count-in template transformer captures path current)
  (cond
    ((datum-symbol? template)
     (let ((descriptor
             (string-assoc
               (pattern-key template)
               (cell-get CURRENT-PATTERN-VARIABLES))))
       (if (null? descriptor)
           current
           (if (= (cdr descriptor)
                  (cell-get CURRENT-REPEAT-DRIVER-DEPTH))
               (merge-repeat-count
                 current
                 (capture-next-count (car descriptor) path captures 0))
               current))))
    ((datum-vector? template)
     (template-repeat-count-in (datum-vector-items template)
                               transformer captures path current))
    ((datum-string? template) current)
    ((datum-char? template) current)
    ((datum-bytevector? template) current)
    ((datum-true? template) current)
    ((datum-false? template) current)
    ((pair? template)
     (if (escaped-ellipsis-template? template transformer)
         current
         (let ((after-head
                 (template-repeat-count-in
                   (car template) transformer captures path current)))
           (template-repeat-count-in
             (cdr template) transformer captures path after-head))))
    (else current)))

(define (escaped-ellipsis-template? template transformer)
  (if (not (pair? template))
      #f
      (if (not (active-ellipsis?
                 (car template)
                 (transformer-ellipsis transformer)
                 (transformer-literals transformer)))
          #f
          (if (not (pair? (cdr template)))
              #f
              (null? (cdr (cdr template)))))))

(define (clone-template template transformer captures mark path enabled)
  (cond
    ((datum-symbol? template)
     (let ((descriptor
             (string-assoc
               (pattern-key template)
               (cell-get CURRENT-PATTERN-VARIABLES))))
       (if (null? descriptor)
           (begin
             (if (if enabled
                     (active-ellipsis?
                       template
                       (transformer-ellipsis transformer)
                       (transformer-literals transformer))
                     #f)
                 (fatal "misplaced ellipsis in template"))
             (let ((copy (datum-symbol (datum-symbol-name template))))
               (set-identifier-mark! copy mark)
               (set-identifier-source-mark! copy (identifier-mark template))
               copy))
           (if (> (cdr descriptor) (syntax-path-length path))
               (fatal "pattern variable used at wrong ellipsis depth")
               (let ((capture
                       (capture-exact
                         (car descriptor)
                         (path-take path (cdr descriptor))
                         captures)))
                 (if (null? capture)
                     (fatal "missing pattern capture")
                     (capture-value capture)))))))
    ((datum-keyword? template) template)
    ((datum-vector? template)
     (datum-vector
       (clone-template-list (datum-vector-items template)
                            transformer captures mark path enabled)))
    ((datum-bytevector? template) template)
    ((datum-string? template) template)
    ((datum-char? template) template)
    ((datum-true? template) template)
    ((datum-false? template) template)
    ((pair? template)
     (if (if enabled (escaped-ellipsis-template? template transformer) #f)
         (clone-template (car (cdr template)) transformer captures
                         mark path #f)
         (clone-template-list template transformer captures
                              mark path enabled)))
    (else template)))

(define (clone-repeated-template-levels template levels transformer captures
                                        mark path enabled)
  (if (= levels 0)
      (cons (clone-template template transformer captures mark path enabled) ())
      (let ((count (template-repeat-count template transformer captures path)))
        (let ((count (if (= count NO-REPEAT-COUNT)
                         (if (> (syntax-path-length path) 0)
                             1
                             (fatal "ellipsis template has no repeated pattern variable"))
                         count)))
          (let loop ((index 0) (result '()))
            (if (= index count)
                result
                (loop (+ index 1)
                      (append-forms
                        result
                        (clone-repeated-template-levels
                          template (- levels 1) transformer captures mark
                          (path-append-index path index) enabled)))))))))

(define (clone-repeated-template template count index transformer captures
                                 mark path enabled)
  (if (= index count)
      ()
      (cons
        (clone-template template transformer captures mark
                        (path-append-index path index) enabled)
        (clone-repeated-template template count (+ index 1)
                                 transformer captures mark path enabled))))

(define (clone-template-list templates transformer captures mark path enabled)
  (if (null? templates)
      ()
      (if (syntax-atomic? templates)
          (clone-template templates transformer captures mark path enabled)
          (if (pair? templates)
              (if (if enabled
                      (if (pair? (cdr templates))
                          (active-ellipsis?
                            (car (cdr templates))
                            (transformer-ellipsis transformer)
                            (transformer-literals transformer))
                          #f)
                      #f)
                  (let ((levels
                          (ellipsis-count-from
                            (cdr templates)
                            (transformer-ellipsis transformer)
                            (transformer-literals transformer) 0)))
                    (append-forms
                      (clone-repeated-template-levels
                        (car templates) levels transformer captures
                        mark path enabled)
                      (clone-template-list
                        (drop-forms (cdr templates) levels)
                        transformer captures mark path enabled)))
                  (cons
                    (clone-template (car templates) transformer captures
                                    mark path enabled)
                    (clone-template-list (cdr templates) transformer captures
                                         mark path enabled)))
              (clone-template templates transformer captures mark path enabled)))))

(define (transcribe-rules rules use transformer use-env)
  (if (null? rules)
      (fatal (string-append "macro use does not match any syntax rule: "
                            (datum-symbol-name (car use))))
      (let ((rule (car rules)))
        (let ((pattern (car rule)))
          (cell-set! CURRENT-PATTERN-VARIABLES
                     (car (cdr (cdr rule))))
          (let ((captures
                  (match-pattern-list (cdr pattern) (cdr use)
                    transformer use-env () ())))
            (cell-set! CURRENT-TRANSCRIPTION-CAPTURES captures)
            (cell-set! CURRENT-TRANSCRIPTION-VARIABLES
                       (car (cdr (cdr rule))))
            (if (eq? captures MATCH-FAIL)
                (transcribe-rules (cdr rules) use transformer use-env)
                (let ((mark (fresh-syntax-mark)))
                  (cons
                    (clone-template (car (cdr rule)) transformer captures
                                    mark () #t)
                    mark))))))))

(define (transcribe-macro transformer use use-env)
  (transcribe-rules (transformer-rules transformer)
                    use transformer use-env))
