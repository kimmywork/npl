; Top-level compiler driver and environment runtime for npli.
;
; All procedures and expressions compile directly to ORGASM bytecode
; (lib/scheme/internal/orgasm.scm) executed by runtime/orgasm_vm.c.
; Locals live in VM registers or lexical env frames #(parent value ...);
; globals are cells (value . name) in the environment's hash table.

(define EVAL-UNSPECIFIED (if #f #f))

; Kept for evaluator-session.scm compatibility.
(define EVAL-FAST-OPERATORS (list '()))
(define (eval-unspecified? value) (eq? value EVAL-UNSPECIFIED))

; ---------------- global cells ----------------

; A cell is (value . name). An unbound cell holds EVAL-UNBOUND, so code
; compiled before a definition (an earlier REPL form) sees the definition.
(define EVAL-UNBOUND (list 'unbound))
(define EVAL-TABLE-SIZE 509)

(define (eval-make-table) (make-vector EVAL-TABLE-SIZE '()))

(define (eval-name-hash name index hash)
  (if (= index (string-length name))
      hash
      (eval-name-hash
        name (+ index 1)
        (remainder (+ (* hash 31) (char->integer (string-ref name index)))
                   EVAL-TABLE-SIZE))))

(define (eval-bucket-cell name cells)
  (cond
    ((null? cells) #f)
    ((string=? name (cdr (car cells))) (car cells))
    (else (eval-bucket-cell name (cdr cells)))))

(define (eval-new-cell table bucket name)
  (let ((cell (cons EVAL-UNBOUND name)))
    (vector-set! table bucket (cons cell (vector-ref table bucket)))
    cell))

(define (eval-table-cell table name)
  (let ((bucket (eval-name-hash name 0 (string-length name))))
    (let ((found (eval-bucket-cell name (vector-ref table bucket))))
      (if found found (eval-new-cell table bucket name)))))

(define (eval-unbound cell)
  (error (string-append "unbound identifier: " (cdr cell))))

; ---------------- environments ----------------

(define-record-type eval-environment
  (make-eval-environment-record table mutable session)
  eval-environment?
  (table eval-environment-table)
  (mutable eval-environment-mutable? eval-environment-set-mutable!)
  (session eval-environment-frontend-session))

(define (eval-environment-cell environment name)
  (eval-table-cell (eval-environment-table environment) name))

(define (eval-install-bindings! environment bindings)
  (for-each
    (lambda (binding)
      (set-car! (eval-environment-cell environment (car binding))
                (cdr binding)))
    bindings))

; ---------------- scopes & AST helpers ----------------

; A scope is one list of names per frame, innermost first. Slot 0 of a
; run-time frame is its parent, so the first name is at index 1.
(define (eval-scope-index name names index)
  (cond
    ((null? names) #f)
    ((string=? name (car names)) index)
    (else (eval-scope-index name (cdr names) (+ index 1)))))

(define (eval-scope-lookup name scope depth)
  (if (null? scope)
      #f
      (eval-scope-found name scope depth
                        (eval-scope-index name (car scope) 1))))

(define (eval-scope-found name scope depth index)
  (if index
      (cons depth index)
      (eval-scope-lookup name (cdr scope) (+ depth 1))))

(define (eval-core-tagged? value tag)
  (if (pair? value) (eqv? (car value) tag) #f))

(define (eval-core-symbol? value) (eval-core-tagged? value 100))

; Internal lambda* helpers keep primitive identity across the evaluator's
; name-based global cells; user definitions of car or npl_keyword_parse
; cannot redirect them.
(define (eval-internal-primitive name)
  (cond
    ((string=? name "$npl-primitive-car$") car)
    ((string=? name "$npl-primitive-cdr$") cdr)
    ((string=? name "$npl-primitive-vector-ref$") vector-ref)
    ((string=? name "$npl-primitive-keyword-parse$") npl_keyword_parse)
    ((string=? name "$npl-primitive-keyword-missing$") npl_keyword_missing)
    (else #f)))

(define (eval-fixed-formals formals)
  (if (pair? formals)
      (if (eval-core-symbol? formals)
          '()
          (cons (cdr (car formals)) (eval-fixed-formals (cdr formals))))
      '()))

(define (eval-rest-formal formals)
  (cond
    ((not (pair? formals)) #f)
    ((eval-core-symbol? formals) (cdr formals))
    (else (eval-rest-formal (cdr formals)))))

(define (eval-proper-list? value)
  (cond
    ((null? value) #t)
    ((pair? value) (eval-proper-list? (cdr value)))
    (else #f)))

; ---------------- continuation mark tail analysis ----------------

; Tag 227 is a tail with-continuation-mark (reuses the enclosing semantic
; frame); tag 225 creates a fresh frame for a non-tail body. Tag 228 marks
; applications in tail position.
(define (eval-tail-mark form tail)
  (cond
    ((not (pair? form)) form)
    ((not (number? (car form)))
     (let ((application
            (cons (eval-tail-mark (car form) #f)
                  (eval-tail-mark-list (cdr form) #f))))
       (if tail (list 228 application) application)))
    ((= (car form) 225)
     (let ((tag (if tail 227 225)))
       (list tag
             (eval-tail-mark (car (cdr form)) #f)
             (eval-tail-mark (car (cdr (cdr form))) #f)
             (eval-tail-mark (car (cdr (cdr (cdr form)))) #t))))
    ((= (car form) 213)
     (cons 213 (cons (eval-tail-mark (car (cdr form)) #f)
                     (eval-tail-mark-list (cdr (cdr form)) tail))))
    ((= (car form) 216)
     (cons 216 (eval-tail-mark-body (cdr form) tail)))
    ((or (= (car form) 214) (= (car form) 221) (= (car form) 222))
     (list (car form)
           (eval-tail-mark-bindings (car (cdr form)))
           (eval-tail-mark-body (car (cdr (cdr form))) tail)))
    ((= (car form) 217)
     (list 217 (car (cdr form))
           (eval-tail-mark (car (cdr (cdr form))) #f)))
    ((= (car form) 200)
     (list 200 (car (cdr form))
           (eval-tail-mark (car (cdr (cdr form))) #f)))
    ((= (car form) 211) form)
    (else form)))

(define (eval-tail-mark-list forms tail)
  (if (null? forms)
      '()
      (cons (eval-tail-mark (car forms) tail)
            (eval-tail-mark-list (cdr forms) tail))))

(define (eval-tail-mark-body forms tail)
  (if (null? forms)
      '()
      (if (null? (cdr forms))
          (cons (eval-tail-mark (car forms) tail) '())
          (cons (eval-tail-mark (car forms) #f)
                (eval-tail-mark-body (cdr forms) tail)))))

(define (eval-tail-mark-bindings bindings)
  (if (null? bindings)
      '()
      (cons
        (cons (car (car bindings))
              (eval-tail-mark (cdr (car bindings)) #f))
        (eval-tail-mark-bindings (cdr bindings)))))

; Restore continuation mark scope after a top-level form.
(define (eval-mark-boundary code)
  (lambda (frame)
    (let ((token (npl_mark_scope_save)))
      (call-with-values
        (lambda () (code frame))
        (lambda results
          (npl_mark_scope_end token)
          (apply values results))))))

; ---------------- top-level dispatch into ORGASM ----------------

(define (eval-global-definition cell value)
  (lambda (frame)
    (let ((old (car cell))
          (new-value (value frame)))
      (set-car! cell new-value)
      (unless (eq? old EVAL-UNBOUND)
        (%orgasm-bump-prim-epoch!))
      EVAL-UNSPECIFIED)))

(define (eval-compile-definition name value scope environment)
  (cond
    ((pair? scope) (error "eval: definition in expression context"))
    ((eval-environment-mutable? environment)
     (eval-global-definition (eval-environment-cell environment name) value))
    (else (lambda (frame) (error "eval: immutable environment")))))

(define (eval-compile-define form scope environment)
  (let* ((name (cdr (car (cdr form))))
         (expression (car (cdr (cdr form))))
         (thunk-chunk (orgasm-compile-thunk expression environment name)))
    (eval-compile-definition
      name
      (lambda (frame) ((%orgasm-closure thunk-chunk #f EVAL-UNBOUND)))
      scope environment)))

(define (eval-compile-define-function form scope environment)
  (let* ((signature (car (cdr form)))
         (name (cdr (car signature)))
         (chunk (orgasm-compile-lambda (cdr signature) (car (cdr (cdr form)))
                                       scope environment name)))
    (eval-compile-definition
      name
      (lambda (frame) (%orgasm-closure chunk #f EVAL-UNBOUND))
      scope environment)))

(define (eval-run-sequence codes frame)
  (if (null? (cdr codes))
      ((car codes) frame)
      (begin
        ((car codes) frame)
        (eval-run-sequence (cdr codes) frame))))

(define (eval-compile-top-sequence forms scope environment)
  (cond
    ((null? forms) (lambda (frame) EVAL-UNSPECIFIED))
    ((null? (cdr forms)) (eval-compile (car forms) scope environment #t))
    (else
     (let ((codes (map (lambda (f) (eval-compile f scope environment #t)) forms)))
       (lambda (frame) (eval-run-sequence codes frame))))))

(define (eval-compile expression scope environment tail)
  (cond
    ((and (pair? expression) (number? (car expression)) (= (car expression) 200))
     (eval-compile-define expression scope environment))
    ((and (pair? expression) (number? (car expression)) (= (car expression) 211))
     (eval-compile-define-function expression scope environment))
    ((and (pair? expression) (number? (car expression)) (= (car expression) 216))
     (eval-compile-top-sequence (cdr expression) scope environment))
    (else
     (let ((chunk (orgasm-compile-thunk expression environment #f)))
       (lambda (frame) ((%orgasm-closure chunk #f EVAL-UNBOUND)))))))
