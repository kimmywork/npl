; Core AST -> NPL-MIR (ANF + Join Points) lowering (P1.2).
;
; Every non-atomic operand is bound left-to-right via mir-let.
; Non-tail `if` introduces a local mir-let-join so the continuation is never
; duplicated into both branches. Tail `if` lowers both branches directly in
; tail position with zero extra join point.

(define MIR-NEXT-TMP (cell 0))
(define MIR-NEXT-JOIN (cell 0))

(define (mir-fresh-var prefix)
  (cell-set! MIR-NEXT-TMP (+ 1 (cell-get MIR-NEXT-TMP)))
  (string-append prefix (number->string (cell-get MIR-NEXT-TMP))))

(define (mir-fresh-join)
  (cell-set! MIR-NEXT-JOIN (+ 1 (cell-get MIR-NEXT-JOIN)))
  (string-append "_mir_j_" (number->string (cell-get MIR-NEXT-JOIN))))

(define (mir-reset-counters!)
  (cell-set! MIR-NEXT-TMP 0)
  (cell-set! MIR-NEXT-JOIN 0))

; Conservative check for whether a call head is a registered synchronous
; primitive (reusing frontend/control.scm's primitive-row check).
(define (mir-prim-head? head)
  (if (sym-atom? head)
      (let ((name (cdr head)))
        (if (string=? name "apply")
            #f
            (if (primitive-row name)
                #t
                (> (string-length (numeric-alias-primitive-name name)) 0))))
      #f))

; Bind a simple expression to a fresh temp and pass its var atom to cont,
; or emit it in tail position when cont is #f.
(define (mir-bind-simple simple cont)
  (if cont
      (let ((tmp (mir-fresh-var "_mir_t_")))
        (mir-let tmp simple (cont (cons 100 tmp))))
      (cond
        ((mir-atom? simple) (mir-return simple))
        ((mir-tagged? simple MIR-CALL-VAL-TAG)
         (mir-call (mir-call-val-fn simple) (mir-call-val-args simple)))
        (else
         (let ((tmp (mir-fresh-var "_mir_t_")))
           (mir-let tmp simple (mir-return (cons 100 tmp))))))))

; Lower a list of expressions left-to-right to a list of atoms.
(define (mir-lower-list exprs acc finish)
  (if (null? exprs)
      (finish (rev acc))
      (mir-lower-expr (car exprs)
        (lambda (atom)
          (mir-lower-list (cdr exprs) (cons atom acc) finish)))))

; Lower a sequence of body expressions.
(define (mir-lower-seq-body exprs cont)
  (cond
    ((null? exprs)
     (if cont (cont (cons 110 ())) (mir-return (cons 110 ()))))
    ((null? (cdr exprs))
     (mir-lower-expr (car exprs) cont))
    (else
     (mir-lower-expr (car exprs)
       (lambda (ignored)
         (mir-lower-seq-body (cdr exprs) cont))))))

(define (mir-lower-body exprs cont)
  (let ((ibinds (core-leading-bindings exprs)))
    (if (not (null? ibinds))
        (mir-lower-letrec 222 ibinds (core-after-definitions exprs) cont)
        (mir-lower-seq-body exprs cont))))

; Lower `let` (214): evaluate all RHS left-to-right in outer scope, then bind.
(define (mir-lower-let bindings body cont)
  (mir-lower-let-eval bindings ()
    (lambda (pairs)
      (mir-wrap-let-pairs pairs (mir-lower-body body cont)))))

(define (mir-lower-let-eval bindings acc finish)
  (if (null? bindings)
      (finish (rev acc))
      (let ((b (car bindings)))
        (mir-lower-expr (cdr b)
          (lambda (atom)
            (mir-lower-let-eval (cdr bindings)
              (cons (cons (cdr (car b)) atom) acc)
              finish))))))

(define (mir-wrap-let-pairs pairs body)
  (if (null? pairs)
      body
      (mir-let (car (car pairs)) (cdr (car pairs))
               (mir-wrap-let-pairs (cdr pairs) body))))

; Lower `let*` (220): sequential bindings.
(define (mir-lower-letstar bindings body cont)
  (if (null? bindings)
      (mir-lower-body body cont)
      (let ((b (car bindings)))
        (mir-lower-expr (cdr b)
          (lambda (atom)
            (mir-let (cdr (car b)) atom
              (mir-lower-letstar (cdr bindings) body cont)))))))

; Lower `letrec` / `letrec*` (221 / 222): keep recursive binding structure
; intact so named-let self-loops and mutual recursion stay transparent.
(define (mir-lower-letrec-bindings bindings)
  (if (null? bindings)
      ()
      (let ((b (car bindings)))
        (cons (cons (cdr (car b)) (mir-lower-expr (cdr b) #f))
              (mir-lower-letrec-bindings (cdr bindings))))))

(define (mir-lower-letrec kind bindings body cont)
  (if cont
      (let ((jid (mir-fresh-join))
            (param (mir-fresh-var "_mir_r_")))
        (mir-let-join jid param (cont (cons 100 param))
          (mir-letrec kind (mir-lower-letrec-bindings bindings)
            (mir-lower-body body (lambda (a) (mir-jump jid a))))))
      (mir-letrec kind (mir-lower-letrec-bindings bindings)
        (mir-lower-body body #f))))

; Lower `if` (213): tail `if` stays tail; non-tail `if` creates a join point.
(define (mir-lower-if expr cont)
  (let ((test (car (cdr expr)))
        (then-e (car (cdr (cdr expr))))
        (else-e (car (cdr (cdr (cdr expr))))))
    (if cont
        (let ((jid (mir-fresh-join))
              (param (mir-fresh-var "_mir_r_")))
          (mir-let-join jid param (cont (cons 100 param))
            (mir-lower-expr test
              (lambda (tatom)
                (mir-if tatom
                  (mir-lower-expr then-e (lambda (a) (mir-jump jid a)))
                  (mir-lower-expr else-e (lambda (a) (mir-jump jid a))))))))
        (mir-lower-expr test
          (lambda (tatom)
            (mir-if tatom
              (mir-lower-expr then-e #f)
              (mir-lower-expr else-e #f)))))))

; Lower `set!` (217).
(define (mir-lower-set expr cont)
  (let ((sym (car (cdr expr)))
        (val (car (cdr (cdr expr)))))
    (mir-lower-expr val
      (lambda (vatom)
        (if cont
            (mir-seq (mir-set sym vatom) (cont (cons 110 ())))
            (mir-seq (mir-set sym vatom) (mir-return (cons 110 ()))))))))

; Lower `with-continuation-mark` (225).
(define (mir-lower-mark expr cont)
  (let ((key (car (cdr expr)))
        (val (car (cdr (cdr expr))))
        (body (car (cdr (cdr (cdr expr))))))
    (if cont
        (let ((jid (mir-fresh-join))
              (param (mir-fresh-var "_mir_r_")))
          (mir-let-join jid param (cont (cons 100 param))
            (mir-lower-expr key
              (lambda (katom)
                (mir-lower-expr val
                  (lambda (vatom)
                    (mir-with-mark katom vatom
                      (mir-lower-expr body (lambda (a) (mir-jump jid a))))))))))
        (mir-lower-expr key
          (lambda (katom)
            (mir-lower-expr val
              (lambda (vatom)
                (mir-with-mark katom vatom
                  (mir-lower-expr body #f)))))))))

; Lower application (head arg ...).
(define (mir-lower-app expr cont)
  (let ((head (car expr))
        (args (cdr expr)))
    (if (mir-prim-head? head)
        (mir-lower-list args ()
          (lambda (arg-atoms)
            (mir-bind-simple (mir-prim (cdr head) arg-atoms) cont)))
        (mir-lower-expr head
          (lambda (fn-atom)
            (mir-lower-list args ()
              (lambda (arg-atoms)
                (if cont
                    (mir-bind-simple (mir-call-val fn-atom arg-atoms) cont)
                    (mir-call fn-atom arg-atoms)))))))))

; Main expression lowering entry point.
(define (mir-lower-expr expr cont)
  (cond
    ((mir-atom? expr)
     (if cont (cont expr) (mir-return expr)))
    ((not (pair-shape? expr))
     (fatal "mir-lower: unexpected expression"))
    ((number? (car expr))
     (let ((tag (car expr)))
       (cond
         ((= tag 212)
          (mir-bind-simple
            (mir-lambda (car (cdr expr))
                        (mir-lower-body (car (cdr (cdr expr))) #f))
            cont))
         ((= tag 213) (mir-lower-if expr cont))
         ((= tag 214)
          (mir-lower-let (car (cdr expr)) (car (cdr (cdr expr))) cont))
         ((= tag 216) (mir-lower-body (cdr expr) cont))
         ((= tag 217) (mir-lower-set expr cont))
         ((= tag 220)
          (mir-lower-letstar (car (cdr expr)) (car (cdr (cdr expr))) cont))
         ((= tag 221)
          (mir-lower-letrec 221 (car (cdr expr)) (car (cdr (cdr expr))) cont))
         ((= tag 222)
          (mir-lower-letrec 222 (car (cdr expr)) (car (cdr (cdr expr))) cont))
         ((= tag 225) (mir-lower-mark expr cont))
         (else (fatal (string-append "mir-lower: unhandled core tag "
                                     (number->string tag)))))))
    (else (mir-lower-app expr cont))))

; ---- Conservative effect summary for a MirTerm ----

(define (mir-term-has-tag? term tag)
  (cond
    ((not (pair-shape? term)) #f)
    ((mir-tagged? term tag) #t)
    ((mir-tagged? term MIR-LET-TAG)
     (if (mir-simple-has-tag? (mir-let-rhs term) tag)
         #t
         (mir-term-has-tag? (mir-let-body term) tag)))
    ((mir-tagged? term MIR-JOIN-TAG)
     (if (mir-term-has-tag? (mir-join-jbody term) tag)
         #t
         (mir-term-has-tag? (mir-join-body term) tag)))
    ((mir-tagged? term MIR-IF-TAG)
     (if (mir-term-has-tag? (mir-if-then term) tag)
         #t
         (mir-term-has-tag? (mir-if-else term) tag)))
    ((mir-tagged? term MIR-LETREC-TAG)
     (if (mir-bindings-have-tag? (mir-letrec-bindings term) tag)
         #t
         (mir-term-has-tag? (mir-letrec-body term) tag)))
    ((mir-tagged? term MIR-MARK-TAG)
     (mir-term-has-tag? (mir-mark-body term) tag))
    ((mir-tagged? term MIR-SEQ-TAG)
     (if (mir-simple-has-tag? (mir-seq-simple term) tag)
         #t
         (mir-term-has-tag? (mir-seq-next term) tag)))
    (else #f)))

(define (mir-simple-has-tag? s tag)
  (cond
    ((mir-tagged? s tag) #t)
    ((mir-tagged? s MIR-LAMBDA-TAG)
     (mir-term-has-tag? (mir-lambda-body s) tag))
    (else #f)))

(define (mir-bindings-have-tag? bs tag)
  (if (null? bs)
      #f
      (if (mir-term-has-tag? (cdr (car bs)) tag)
          #t
          (mir-bindings-have-tag? (cdr bs) tag))))

(define (mir-compute-effects term)
  (+ (if (mir-term-has-tag? term MIR-SET-TAG) MIR-EFF-WRITE 0)
     (+ (if (mir-term-has-tag? term MIR-MARK-TAG) MIR-EFF-MARKS 0)
        (+ (if (mir-term-has-tag? term MIR-CALL-TAG) MIR-EFF-CONT 0)
           (if (mir-term-has-tag? term MIR-CALL-VAL-TAG) MIR-EFF-CONT 0)))))

; ---- Top-level program lowering ----

(define (mir-lower-forms forms globals fns inits)
  (if (null? forms)
      (cons (rev globals) (cons (rev fns) (cons (rev inits) ())))
      (let ((form (car forms)))
        (cond
          ((mir-tagged? form 211)
           (let ((name (cdr (car (car (cdr form)))))
                 (params (cdr (car (cdr form))))
                 (body (mir-lower-body (car (cdr (cdr form))) #f)))
             (mir-lower-forms (cdr forms) globals
               (cons (make-mir-fn name params "exported"
                                  (mir-compute-effects body) body)
                     fns)
               inits)))
          ((mir-tagged? form 200)
           (let ((name (cdr (car (cdr form))))
                 (init (mir-lower-expr (car (cdr (cdr form))) #f)))
             (mir-lower-forms (cdr forms)
               (cons (cons name "exported") globals)
               fns
               (cons (make-mir-init-global name init) inits))))
          ((mir-tagged? form 216)
           (mir-lower-forms (append-list (cdr form) (cdr forms))
                            globals fns inits))
          (else
           (mir-lower-forms (cdr forms) globals fns
             (cons (make-mir-init-expr (mir-lower-expr form #f)) inits)))))))

(define (mir-lower-program module-id forms)
  (mir-reset-counters!)
  (let ((parts (mir-lower-forms forms () () ())))
    (make-mir-module module-id "program"
      (car parts)
      (car (cdr parts))
      (car (cdr (cdr parts))))))
