; Closure compiler for npli (.agents/archive/design/design-evaluator.md). Each core form of the
; shared frontend (tags in src/compiler/frontend/forms.scm) becomes, once, a
; native procedure of the run-time frame. Locals are lexical addresses into
; frames #(parent value ...); globals are cells of the environment's table.
; Procedures, control operators, primitives, and errors are the native ones,
; so evaluated code and compiled code call each other freely.
;
; Control conversion copies an if's continuation into both branches, so the
; code here avoids compound tests and non-tail one-armed ifs: either would
; duplicate the rest of the procedure (see src/compiler/frontend/
; c-primitives.scm).

(define EVAL-UNSPECIFIED (if #f #f))

; ((procedure . opcode) ...) for (scheme base)'s numeric procedures; filled
; by evaluator-session.scm, read by eval-make-global-application-2.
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

; ---------------- scopes ----------------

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

(define (eval-frame-up frame depth)
  (if (= depth 0) frame (eval-frame-up (vector-ref frame 0) (- depth 1))))

(define (eval-core-tagged? value tag)
  (if (pair? value) (eqv? (car value) tag) #f))

(define (eval-core-symbol? value) (eval-core-tagged? value 100))

; ---------------- variables and definitions ----------------

(define (eval-local-reference depth index)
  (cond
    ((= depth 0) (lambda (frame) (vector-ref frame index)))
    ((= depth 1) (lambda (frame) (vector-ref (vector-ref frame 0) index)))
    ((= depth 2)
     (lambda (frame) (vector-ref (vector-ref (vector-ref frame 0) 0) index)))
    (else (lambda (frame) (vector-ref (eval-frame-up frame depth) index)))))

(define (eval-global-reference cell)
  (lambda (frame)
    (let ((value (car cell)))
      (if (eq? value EVAL-UNBOUND) (eval-unbound cell) value))))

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

(define (eval-compile-reference name scope environment)
  (let ((primitive (eval-internal-primitive name)))
    (if primitive
        (eval-constant primitive)
        (let ((address (eval-scope-lookup name scope 0)))
          (if address
              (eval-local-reference (car address) (cdr address))
              (eval-global-reference
                (eval-environment-cell environment name)))))))

(define (eval-global-assignment cell value)
  (lambda (frame)
    (let ((new-value (value frame)))
      (if (eq? (car cell) EVAL-UNBOUND)
          (eval-unbound cell)
          (set-car! cell new-value)))))

(define (eval-name-local-initializer name init compiled)
  (if (if (pair? init)
          (if (number? (car init))
              (if (= (car init) 212) #t (= (car init) 219))
              #f)
          #f)
      (let ((display (string->symbol (display-name-of name))))
        (lambda (frame)
          (let ((value (compiled frame)))
            (if (procedure? value)
                (npl_closure_set_name value display)
                #f)
            value)))
      compiled))

(define (eval-compile-set form scope environment)
  (let ((name (cdr (car (cdr form))))
        (expression (car (cdr (cdr form)))))
    (let ((value
            (eval-name-local-initializer
              name expression
              (eval-compile expression scope environment #f))))
      (let ((address (eval-scope-lookup name scope 0)))
        (cond
          (address
           (let ((depth (car address)) (index (cdr address)))
             (lambda (frame)
               (vector-set! (eval-frame-up frame depth) index (value frame)))))
          ((eval-environment-mutable? environment)
           (eval-global-assignment (eval-environment-cell environment name)
                                   value))
          (else (lambda (frame) (error "eval: immutable binding"))))))))

(define (eval-name-definition name compiled)
  (lambda (frame)
    (let ((value (compiled frame)))
      (if (procedure? value)
          (npl_closure_set_name value (string->symbol name))
          #f)
      value)))

(define (eval-global-definition cell value name)
  (lambda (frame)
    (set-car! cell (value frame))))

; Definitions reach the compiler only at top level: the frontend turns
; internal ones into letrec* (core-body-expression).
(define (eval-compile-definition name value scope environment)
  (cond
    ((pair? scope) (error "eval: definition in expression context"))
    ((eval-environment-mutable? environment)
     (eval-global-definition (eval-environment-cell environment name) value
                             name))
    (else (lambda (frame) (error "eval: immutable environment")))))

(define (eval-compile-define form scope environment)
  (let ((name (cdr (car (cdr form))))
        (expression (car (cdr (cdr form)))))
    (eval-compile-definition
      name
      (eval-name-local-initializer
        name expression
        (eval-compile expression scope environment #f))
      scope environment)))

(define (eval-compile-define-function form scope environment)
  (let ((signature (car (cdr form))))
    (let ((name (cdr (car signature))))
      (eval-compile-definition
        name
        (eval-name-definition
          name
          (eval-compile-lambda-parts (cdr signature) (car (cdr (cdr form)))
                                     scope environment name))
        scope environment))))

; ---------------- procedures ----------------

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

; The error object compiled code raises for a wrong argument count.
(define (eval-arity-error count . expected-info)
  (if (and (pair? expected-info) (pair? (cdr expected-info)))
      (let ((fixed (car expected-info)) (rest (cadr expected-info)))
        (error (string-append "procedure: wrong number of arguments (expected "
                              (if rest "at least " "")
                              (number->string fixed)
                              ", got " (number->string count) ")")
               count))
      (error "procedure: wrong number of arguments" count)))

; Frame #(parent fixed ... rest) for a procedure with more fixed parameters
; than eval-make-procedure spells out.
(define (eval-rest-list arguments count)
  (if (= count 0)
      (list arguments)
      (cons (car arguments) (eval-rest-list (cdr arguments) (- count 1)))))

(define (eval-arguments-accepted? count fixed rest)
  (if rest (>= count fixed) (= count fixed)))

(define (eval-spread-frame frame arguments fixed rest)
  (let ((count (length arguments)))
    (if (eval-arguments-accepted? count fixed rest)
        (list->vector
          (cons frame (if rest (eval-rest-list arguments fixed) arguments)))
        (eval-arity-error count fixed rest))))

; Small arities become native procedures of the same shape, so the native
; arity check and its error apply unchanged.
;; Restore after a top-level form. Non-tail calls have their own boundary;
;; a procedure body must tail-call its code without adding another cleanup.
(define (eval-mark-boundary code)
  (lambda (frame)
    (let ((token (npl_mark_scope_save)))
      (call-with-values
        (lambda () (code frame))
        (lambda results
          (npl_mark_scope_end token)
          (apply values results))))))

(define (eval-make-procedure fixed rest code)
  (if rest
      (cond
        ((= fixed 0)
         (lambda (frame) (lambda arguments (code (vector frame arguments)))))
        ((= fixed 1)
         (lambda (frame)
           (lambda (a . arguments) (code (vector frame a arguments)))))
        ((= fixed 2)
         (lambda (frame)
           (lambda (a b . arguments) (code (vector frame a b arguments)))))
        (else (eval-make-spread-procedure fixed rest code)))
      (cond
        ((= fixed 0) (lambda (frame) (lambda () (code (vector frame)))))
        ((= fixed 1) (lambda (frame) (lambda (a) (code (vector frame a)))))
        ((= fixed 2)
         (lambda (frame) (lambda (a b) (code (vector frame a b)))))
        ((= fixed 3)
         (lambda (frame) (lambda (a b c) (code (vector frame a b c)))))
        ((= fixed 4)
         (lambda (frame)
           (lambda (a b c d) (code (vector frame a b c d)))))
        (else (eval-make-spread-procedure fixed rest code)))))

(define (eval-make-spread-procedure fixed rest code)
  (lambda (frame)
    (lambda arguments
      (code (eval-spread-frame frame arguments fixed rest)))))

(define (eval-compile-lambda-parts formals body scope environment . name-opt)
  (let* ((name (if (pair? name-opt) (car name-opt) #f))
         (chunk (orgasm-try-compile-lambda formals body scope environment name)))
    (if chunk
        (lambda (frame) (%orgasm-closure chunk frame EVAL-UNBOUND))
        (let ((fixed (eval-fixed-formals formals))
              (rest (eval-rest-formal formals)))
          (let ((make (eval-make-procedure
                        (length fixed) rest
                        (eval-compile-body body
                          (cons (if rest (append fixed (list rest)) fixed) scope)
                          environment #t))))
            (lambda (frame) (%eval-callback (make frame))))))))

(define (eval-compile-lambda form scope environment)
  (eval-compile-lambda-parts (car (cdr form)) (car (cdr (cdr form)))
                             scope environment))

(define (eval-compile-body body scope environment tail)
  (eval-compile
    (eval-tail-mark (core-body-expression body) tail)
    scope environment tail))

; ---------------- applications ----------------

(define (eval-run-list codes frame)
  (if (null? codes)
      '()
      (let ((value ((car codes) frame)))
        (cons value (eval-run-list (cdr codes) frame)))))

(define (eval-proper-list? value)
  (cond
    ((null? value) #t)
    ((pair? value) (eval-proper-list? (cdr value)))
    (else #f)))

(define (eval-call-boundary code)
  (lambda (frame)
    (let ((token (npl_mark_scope_push)))
      (call-with-values
        (lambda () (code frame))
        (lambda results
          (npl_mark_scope_end token)
          (apply values results))))))

(define (eval-unredefined-primitive? name scope environment)
  (and (not (string=? name "apply"))
       (primitive-row name)
       (not (eval-scope-lookup name scope 0))
       (or (eval-internal-primitive name)
           (let ((cell (eval-environment-cell environment name)))
             (or (not cell)
                 (eq? (car cell) EVAL-UNBOUND)
                 (let ((native (assoc name (eval-native-definitions "npl/internal/primitive"))))
                   (and native (eq? (car cell) (cdr native)))))))))

(define (eval-compile-application expression scope environment tail)
  (if (eval-proper-list? expression)
      (let ((code (eval-application-of
                    (car expression)
                    (eval-compile-list (cdr expression) scope environment)
                    scope environment)))
        (if (or tail
                (and (eval-core-symbol? (car expression))
                     (eval-unredefined-primitive?
                       (cdr (car expression)) scope environment)))
            code (eval-call-boundary code)))
      (error "malformed application")))

; The cell of an operator that names a global variable, else #f.
(define (eval-global-operator-cell operator scope environment)
  (if (eval-core-symbol? operator)
      (if (eval-internal-primitive (cdr operator))
          #f
          (if (eval-scope-lookup (cdr operator) scope 0)
              #f
              (eval-environment-cell environment (cdr operator))))
      #f))

(define (eval-application-of operator operands scope environment)
  (let ((cell (eval-global-operator-cell operator scope environment)))
    (if cell
        (eval-make-global-application cell operands)
        (eval-make-application (eval-compile operator scope environment #f)
                               operands))))

; A global operator is read from its cell directly. R7RS leaves the order of
; operator and operand evaluation unspecified; the cell is read last.
(define (eval-cell-procedure cell)
  (let ((procedure (car cell)))
    (if (eq? procedure EVAL-UNBOUND) (eval-unbound cell)
        (npl_mark_scope_procedure procedure))))

(define (eval-make-global-application cell operands)
  (let ((count (length operands)))
    (cond
      ((= count 0) (lambda (frame) ((eval-cell-procedure cell))))
      ((= count 1)
       (let ((a (car operands)))
         (lambda (frame)
           (let ((x (a frame)))
             ((eval-cell-procedure cell) x)))))
      ((= count 2)
       (eval-make-global-application-2 cell (car operands)
                                       (car (cdr operands))))
      ((= count 3)
       (let ((a (car operands)) (b (car (cdr operands)))
             (c (car (cdr (cdr operands)))))
         (lambda (frame)
           (let ((x (a frame)))
             (let ((y (b frame)))
               (let ((z (c frame)))
                 ((eval-cell-procedure cell) x y z)))))))
      (else
       (lambda (frame)
         (let ((arguments (eval-run-list operands frame)))
           (apply (eval-cell-procedure cell) arguments)))))))

(define (eval-cell-call-2 cell x y) ((eval-cell-procedure cell) x y))

; When the operator's cell holds one of (scheme base)'s numeric procedures
; at compile time, the call applies the same operator in this source, whose
; compiled fixnum fast path falls back to that very procedure. The cell is
; checked on each call, so a later redefinition takes the general path.
(define (eval-make-global-application-2 cell a b)
  (let ((opcode (eval-fast-opcode (car cell) (car EVAL-FAST-OPERATORS))))
    (if opcode
        (eval-make-fast-2 opcode cell (car cell) a b)
        (lambda (frame)
          (let ((x (a frame)))
            (let ((y (b frame)))
              ((eval-cell-procedure cell) x y)))))))

(define (eval-fast-opcode procedure operators)
  (cond
    ((null? operators) #f)
    ((eq? procedure (car (car operators))) (cdr (car operators)))
    (else (eval-fast-opcode procedure (cdr operators)))))

(define (eval-make-fast-2 opcode cell expected a b)
  (cond
    ((= opcode 0)
     (lambda (frame)
       (let ((x (a frame)))
         (let ((y (b frame)))
           (if (eq? (car cell) expected) (+ x y) (eval-cell-call-2 cell x y))))))
    ((= opcode 1)
     (lambda (frame)
       (let ((x (a frame)))
         (let ((y (b frame)))
           (if (eq? (car cell) expected) (- x y) (eval-cell-call-2 cell x y))))))
    ((= opcode 2)
     (lambda (frame)
       (let ((x (a frame)))
         (let ((y (b frame)))
           (if (eq? (car cell) expected) (* x y) (eval-cell-call-2 cell x y))))))
    ((= opcode 3)
     (lambda (frame)
       (let ((x (a frame)))
         (let ((y (b frame)))
           (if (eq? (car cell) expected) (= x y) (eval-cell-call-2 cell x y))))))
    ((= opcode 4)
     (lambda (frame)
       (let ((x (a frame)))
         (let ((y (b frame)))
           (if (eq? (car cell) expected) (< x y) (eval-cell-call-2 cell x y))))))
    ((= opcode 5)
     (lambda (frame)
       (let ((x (a frame)))
         (let ((y (b frame)))
           (if (eq? (car cell) expected) (> x y) (eval-cell-call-2 cell x y))))))
    ((= opcode 6)
     (lambda (frame)
       (let ((x (a frame)))
         (let ((y (b frame)))
           (if (eq? (car cell) expected) (<= x y) (eval-cell-call-2 cell x y))))))
    (else
     (lambda (frame)
       (let ((x (a frame)))
         (let ((y (b frame)))
           (if (eq? (car cell) expected) (>= x y) (eval-cell-call-2 cell x y))))))))

; The operator is evaluated first, then the operands from left to right.
(define (eval-make-application operator operands)
  (let ((count (length operands)))
    (cond
      ((= count 0) (lambda (frame) ((npl_mark_scope_procedure (operator frame)))))
      ((= count 1)
       (let ((a (car operands)))
         (lambda (frame)
           (let ((procedure (npl_mark_scope_procedure (operator frame))))
             (procedure (a frame))))))
      ((= count 2)
       (let ((a (car operands)) (b (car (cdr operands))))
         (lambda (frame)
           (let ((procedure (npl_mark_scope_procedure (operator frame))))
             (let ((x (a frame)))
               (procedure x (b frame)))))))
      ((= count 3)
       (let ((a (car operands)) (b (car (cdr operands)))
             (c (car (cdr (cdr operands)))))
         (lambda (frame)
           (let ((procedure (npl_mark_scope_procedure (operator frame))))
             (let ((x (a frame)))
               (let ((y (b frame)))
                 (procedure x y (c frame))))))))
      (else
       (lambda (frame)
         (let ((procedure (npl_mark_scope_procedure (operator frame))))
           (apply procedure (eval-run-list operands frame))))))))

(define (eval-compile-list expressions scope environment)
  (if (null? expressions)
      '()
      (cons (eval-compile (car expressions) scope environment #f)
            (eval-compile-list (cdr expressions) scope environment))))

; ---------------- conditionals, sequences, and bindings ----------------

(define (eval-compile-if form scope environment tail)
  (let ((test (eval-compile (car (cdr form)) scope environment #f))
        (consequent (eval-compile (car (cdr (cdr form))) scope environment tail))
        (alternate
          (if (null? (cdr (cdr (cdr form))))
              (lambda (frame) EVAL-UNSPECIFIED)
              (eval-compile (car (cdr (cdr (cdr form))))
                            scope environment tail))))
    (lambda (frame)
      (if (test frame) (consequent frame) (alternate frame)))))

(define (eval-run-sequence codes frame)
  (if (null? (cdr codes))
      ((car codes) frame)
      (begin
        ((car codes) frame)
        (eval-run-sequence (cdr codes) frame))))

(define (eval-make-sequence codes)
  (cond
    ((null? codes) (lambda (frame) EVAL-UNSPECIFIED))
    ((null? (cdr codes)) (car codes))
    ((null? (cdr (cdr codes)))
     (let ((first (car codes)) (second (car (cdr codes))))
       (lambda (frame) (first frame) (second frame))))
    (else (lambda (frame) (eval-run-sequence codes frame)))))

(define (eval-binding-names bindings)
  (if (null? bindings)
      '()
      (cons (cdr (car (car bindings)))
            (eval-binding-names (cdr bindings)))))

(define (eval-binding-inits bindings)
  (if (null? bindings)
      '()
      (cons (cdr (car bindings)) (eval-binding-inits (cdr bindings)))))

(define (eval-make-let inits code)
  (let ((count (length inits)))
    (cond
      ((= count 0) (lambda (frame) (code (vector frame))))
      ((= count 1)
       (let ((a (car inits)))
         (lambda (frame) (code (vector frame (a frame))))))
      ((= count 2)
       (let ((a (car inits)) (b (car (cdr inits))))
         (lambda (frame)
           (let ((x (a frame)))
             (code (vector frame x (b frame)))))))
      (else
       (lambda (frame)
         (code (list->vector (cons frame (eval-run-list inits frame)))))))))

(define (eval-name-local-inits bindings inits)
  (if (null? bindings)
      '()
      (let ((binding (car bindings)))
        (cons (eval-name-local-initializer
                (cdr (car binding)) (cdr binding) (car inits))
              (eval-name-local-inits (cdr bindings) (cdr inits))))))

(define (eval-compile-let form scope environment tail)
  (let ((bindings (car (cdr form))))
    (eval-make-let
      (eval-name-local-inits
        bindings
        (eval-compile-list (eval-binding-inits bindings) scope environment))
      (eval-compile-body (car (cdr (cdr form)))
                         (cons (eval-binding-names bindings) scope)
                         environment tail))))

(define (eval-store-sequential! inits frame index)
  (if (pair? inits)
      (begin
        (vector-set! frame index ((car inits) frame))
        (eval-store-sequential! (cdr inits) frame (+ index 1)))
      frame))

(define (eval-store-values! values frame index)
  (if (pair? values)
      (begin
        (vector-set! frame index (car values))
        (eval-store-values! (cdr values) frame (+ index 1)))
      frame))

(define (eval-letrec-frame frame count)
  (let ((inner (make-vector (+ count 1) EVAL-UNSPECIFIED)))
    (vector-set! inner 0 frame)
    inner))

; letrec evaluates every init before assigning any; letrec* assigns each in
; turn. With one binding (named let) they agree.
(define (eval-make-letrec inits code sequential)
  (let ((count (length inits)))
    (cond
      ((= count 1)
       (let ((a (car inits)))
         (lambda (frame)
           (let ((inner (vector frame EVAL-UNSPECIFIED)))
             (vector-set! inner 1 (a inner))
             (code inner)))))
      (sequential
       (lambda (frame)
         (code (eval-store-sequential! inits (eval-letrec-frame frame count)
                                       1))))
      (else
       (lambda (frame)
         (let ((inner (eval-letrec-frame frame count)))
           (code (eval-store-values! (eval-run-list inits inner)
                                     inner 1))))))))

(define (eval-compile-letrec form scope environment sequential tail)
  (let ((bindings (car (cdr form))))
    (let ((inner (cons (eval-binding-names bindings) scope)))
      (eval-make-letrec
        (eval-name-local-inits
          bindings
          (eval-compile-list (eval-binding-inits bindings) inner environment))
        (eval-compile-body (car (cdr (cdr form))) inner environment tail)
        sequential))))

; ---------------- continuation marks (T4-C) ----------------

; The CPS compiler knows tail position structurally (expression continuation
; identity); the evaluator compiles direct-style closures, so mark the core
; form before compilation.  Tag 227 is a tail with-continuation-mark: it
; reuses the enclosing semantic frame, while 225 creates a fresh frame for a
; non-tail body.  This keeps frame counts and list*/iterator grouping aligned
; with compiled code.
(define (eval-tail-mark form tail)
  (cond
    ((not (pair? form)) form)
    ((not (number? (car form)))
     (let ((application
            (cons (eval-tail-mark (car form) #f)
                  (eval-tail-mark-list (cdr form) #f))))
       (if tail (list 228 application) application)))
    ((= (car form) 225)
     ;; The body is always tail relative to the mark's own frame: a non-tail
     ;; wcm installs a fresh frame first, and nested marks on that body must
     ;; attach to it instead of creating another frame.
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
    ((if (= (car form) 214) #t
         (if (= (car form) 221) #t (= (car form) 222)))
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

; Evaluated bodies are direct-style closures, so the current semantic frame
; is installed temporarily around the body rather than lexically rebound as
; in compiled CPS.  The frame copy keeps its id; tail calls inside the body
; adopt the marked copy (runtime trampoline.c), and the saved frame is
; restored on normal return.  A non-local exit transfers the target context,
; which replaces the current segment itself.
(define (eval-compile-continuation-mark form scope environment tail)
  (let ((key (eval-compile (car (cdr form)) scope environment #f))
        (value (eval-compile (car (cdr (cdr form))) scope environment #f))
        (body (eval-compile
                (eval-tail-mark (car (cdr (cdr (cdr form)))) #t)
                scope environment #t)))
    (if tail
        (lambda (frame)
          (npl_mark_scope_begin (key frame) (value frame))
          (body frame))
        (lambda (frame)
          (let ((saved (npl_mark_scope_begin_frame
                         (key frame) (value frame))))
            (call-with-values
              (lambda () (body frame))
              (lambda results
                (npl_mark_scope_end saved)
                (apply values results))))))))

; ---------------- dispatch ----------------

(define (eval-constant value) (lambda (frame) value))

; A literal or quoted datum is immutable (R7RS 3.4), as compiled code's
; static data is: mutating it raises "cannot mutate a literal". A string
; literal is copied first: its text belongs to the frontend.
(define (eval-literal value) (eval-constant (npl_freeze_literal value)))

(define (eval-compile-tagged tag form scope environment tail)
  (cond
    ((= tag 101) (eval-literal (string-copy (cdr form))))
    ((= tag 102) (eval-constant (integer->char (cdr form))))
    ((= tag 103)
     (eval-literal
       (list->vector (frontend-datum->runtime (car (cdr form))))))
    ((= tag 104)
     (eval-literal (frontend-bytevector-items->runtime (car (cdr form)))))
    ((= tag 108) (eval-constant #t))
    ((= tag 109) (eval-constant #f))
    ((= tag 110) (eval-constant EVAL-UNSPECIFIED))
    ((= tag 205) (eval-constant (string->keyword (cdr form))))
    ((= tag 204) (eval-literal (frontend-datum->runtime (car (cdr form)))))
    ((= tag 200) (eval-compile-define form scope environment))
    ((= tag 211) (eval-compile-define-function form scope environment))
    ((= tag 212) (eval-compile-lambda form scope environment))
    ((= tag 213) (eval-compile-if form scope environment tail))
    ((= tag 214) (eval-compile-let form scope environment tail))
    ((= tag 216)
     (eval-make-sequence (eval-compile-list (cdr form) scope environment)))
    ((= tag 217) (eval-compile-set form scope environment))
    ((= tag 220)
     (eval-compile
       (core-expand-letstar (car (cdr form)) (car (cdr (cdr form))))
       scope environment tail))
    ((= tag 221) (eval-compile-letrec form scope environment #f tail))
    ((= tag 222) (eval-compile-letrec form scope environment #t tail))
    ((= tag 225)
     (eval-compile-continuation-mark form scope environment #f))
    ((= tag 227)
     (eval-compile-continuation-mark form scope environment #t))
    ((= tag 228)
     (eval-compile-application (car (cdr form)) scope environment #t))
    (else (error "unsupported core expression"))))

(define (eval-compile expression scope environment tail)
  (cond
    ((eval-core-symbol? expression)
     (eval-compile-reference (cdr expression) scope environment))
    ((not (pair? expression)) (eval-constant expression))
    ((number? (car expression))
     (eval-compile-tagged (car expression) expression scope environment tail))
    (else (eval-compile-application expression scope environment tail))))
