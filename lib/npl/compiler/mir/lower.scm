; Core AST -> NPL-MIR (ANF + Join Points) lowering (P1.2).
;
; Every non-atomic operand is bound left-to-right via mir-let.
; Non-tail `if` introduces a local mir-let-join so the continuation is never
; duplicated into both branches. Tail `if` lowers both branches directly in
; tail position with zero extra join point.

(define MIR-NEXT-TMP (cell 0))
(define MIR-NEXT-JOIN (cell 0))
(define MIR-SHADOWED-PRIMS (cell ()))
; When #f (mutable evaluator interaction-environment), only library-mangled
; primitives are lowered as mir-prim so user redefinitions stay observable.
(define MIR-ALLOW-BARE-PRIMS (cell #t))
; Active local escape call/cc join map: ((k-name . jid) ...).
(define MIR-ESCAPE-JOINS (cell ()))

(define (mir-collect-defined-names forms acc)
  (if (null? forms)
      acc
      (let ((form (car forms)))
        (cond
          ((mir-tagged? form 211)
           (mir-collect-defined-names (cdr forms)
             (cons (cdr (car (car (cdr form)))) acc)))
          ((mir-tagged? form 200)
           (mir-collect-defined-names (cdr forms)
             (cons (cdr (car (cdr form))) acc)))
          ((mir-tagged? form 216)
           (mir-collect-defined-names (append (cdr form) (cdr forms)) acc))
          (else (mir-collect-defined-names (cdr forms) acc))))))

; Names assigned anywhere in the unit can change during operand evaluation.
(define MIR-DEFINED (cell #f))
(define MIR-ASSIGNED (cell #f))
(define MIR-USED-NAMES (cell #f))

(define (mir-assigned? name)
  (npl_hash_table_ref (cell-get MIR-ASSIGNED) name #f))

(define (mir-record-names! table names)
  (if (pair? names)
      (begin
        (npl_hash_table_set table (car names) #t)
        (mir-record-names! table (cdr names)))))

(define (mir-fresh-var prefix)
  (cell-set! MIR-NEXT-TMP (+ 1 (cell-get MIR-NEXT-TMP)))
  (let ((name (string-append prefix (number->string (cell-get MIR-NEXT-TMP)))))
    (if (or (npl_hash_table_ref (cell-get MIR-DEFINED) name #f)
            (and (cell-get MIR-USED-NAMES)
                 (npl_hash_table_ref (cell-get MIR-USED-NAMES) name #f)))
        (mir-fresh-var prefix)
        name)))

(define (mir-fresh-join)
  (cell-set! MIR-NEXT-JOIN (+ 1 (cell-get MIR-NEXT-JOIN)))
  (string-append "_mir_j_" (number->string (cell-get MIR-NEXT-JOIN))))

(define (mir-reset-counters!)
  (cell-set! MIR-NEXT-TMP 0)
  (cell-set! MIR-NEXT-JOIN 0)
  (cell-set! MIR-ESCAPE-JOINS ()))

; Conservative check for whether a call head is a registered synchronous
; primitive (reusing frontend/control.scm's primitive-row check).
(define (mir-prim-head? head)
  (if (sym-atom? head)
      (let ((name (cdr head)))
        (if (or (string=? name "apply")
                (npl_hash_table_ref (cell-get MIR-DEFINED) name #f))
            #f
            (if (or (cell-get MIR-ALLOW-BARE-PRIMS)
                    (mangle-library-symbol? name)
                    (mangle-has-prefix? name "_npl_l_"))
                (if (primitive-row name)
                    #t
                    (> (string-length (numeric-alias-primitive-name name)) 0))
                #f)))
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
  (mir-letrec kind (mir-lower-letrec-bindings bindings)
    (mir-lower-body body cont)))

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

; Reject direct-join lowering if `k` is referenced inside a `letrec` body
; (letrec loops stay on control-escape-cc-candidate in control-capture.scm).
(define (mir-escape-no-letrec-list? k exprs)
  (if (null? exprs)
      #t
      (if (mir-escape-no-letrec-expr? k (car exprs))
          (mir-escape-no-letrec-list? k (cdr exprs))
          #f)))

(define (mir-escape-no-letrec-bindings? k bs)
  (if (null? bs)
      #t
      (if (mir-escape-no-letrec-expr? k (cdr (car bs)))
          (mir-escape-no-letrec-bindings? k (cdr bs))
          #f)))

(define (mir-escape-no-letrec-expr? k expr)
  (if (not (pair? expr))
      #t
      (if (number? (car expr))
          (let ((tag (car expr)))
            (cond
              ((or (= tag 221) (= tag 222))
               (if (control-escape-bindings-shadow? k (car (cdr expr)))
                   #t
                   (and (control-escape-no-ref-bindings k (car (cdr expr)))
                        (control-escape-check-no-ref k (car (cdr (cdr expr)))))))
              ((= tag 212) #t)
              ((= tag 213) (mir-escape-no-letrec-list? k (cdr expr)))
              ((= tag 216) (mir-escape-no-letrec-list? k (cdr expr)))
              ((= tag 217) (mir-escape-no-letrec-expr? k (car (cdr (cdr expr)))))
              ((= tag 214)
               (and (mir-escape-no-letrec-bindings? k (car (cdr expr)))
                    (if (control-escape-bindings-shadow? k (car (cdr expr)))
                        #t
                        (mir-escape-no-letrec-list? k (car (cdr (cdr expr)))))))
              ((= tag 220)
               (let loop ((bs (car (cdr expr))))
                 (cond
                   ((null? bs) (mir-escape-no-letrec-list? k (car (cdr (cdr expr)))))
                   ((not (mir-escape-no-letrec-expr? k (cdr (car bs)))) #f)
                   ((string=? k (cdr (car (car bs)))) #t)
                   (else (loop (cdr bs))))))
              (else #t)))
          (mir-escape-no-letrec-list? k expr))))

(define (mir-escape-cc-direct-candidate head args)
  (if (and (sym-atom? head)
           (control-call-cc-name? head)
           (or (mangle-library-symbol? (cdr head))
               (cell-get MIR-ALLOW-BARE-PRIMS))
           (not (npl_hash_table_ref (cell-get MIR-DEFINED) (cdr head) #f))
           (pair? args)
           (null? (cdr args)))
      (let ((esc (control-escape-cc-candidate (car args))))
        (if (and esc (mir-escape-no-letrec-list? (car esc) (cdr esc)))
            esc
            #f))
      #f))

(define (mir-cwv-name? name)
  (or (and (cell-get MIR-ALLOW-BARE-PRIMS) (string=? name "call-with-values"))
      (string=? name "npl__M6_scheme4_base__call_2dwith_2dvalues")))

(define (mir-values-name? name)
  (or (and (cell-get MIR-ALLOW-BARE-PRIMS) (string=? name "values"))
      (string=? name "npl__M6_scheme4_base__values")))

(define (mir-proper-sym-params? ps)
  (cond
    ((null? ps) #t)
    ((pair? ps) (and (sym-atom? (car ps)) (mir-proper-sym-params? (cdr ps))))
    (else #f)))

; Recognize a tail `(values e1 ... en)` (possibly wrapped in begin/let/let*)
; with exact arity `n` for unboxed multi-value producer-consumer fusion.
(define (mir-cwv-values-tail? expr n)
  (cond
    ((not (pair? expr)) #f)
    ((number? (car expr))
     (let ((tag (car expr)))
       (cond
         ((= tag 216) (mir-cwv-values-seq? (cdr expr) n))
         ((or (= tag 214) (= tag 220))
          (and (null? (core-leading-bindings (car (cdr (cdr expr)))))
               (mir-cwv-values-seq? (car (cdr (cdr expr))) n)))
         (else #f))))
    ((and (sym-atom? (car expr))
          (mir-values-name? (cdr (car expr)))
          (not (npl_hash_table_ref (cell-get MIR-DEFINED) (cdr (car expr)) #f))
          (= (length (cdr expr)) n))
     #t)
    (else #f)))

(define (mir-cwv-values-seq? exprs n)
  (cond
    ((null? exprs) #f)
    ((null? (cdr exprs)) (mir-cwv-values-tail? (car exprs) n))
    (else (mir-cwv-values-seq? (cdr exprs) n))))

(define (mir-lower-cwv-producer expr finish)
  (cond
    ((and (pair? expr) (number? (car expr)))
     (let ((tag (car expr)))
       (cond
         ((= tag 216) (mir-lower-cwv-seq (cdr expr) finish))
         ((= tag 214)
          (mir-lower-let-eval (car (cdr expr)) ()
            (lambda (pairs)
              (mir-wrap-let-pairs pairs
                (mir-lower-cwv-seq (car (cdr (cdr expr))) finish)))))
         ((= tag 220)
          (mir-lower-cwv-letstar (car (cdr expr)) (car (cdr (cdr expr))) finish))
         (else (fatal "mir-lower-cwv-producer: unexpected tag")))))
    (else (mir-lower-list (cdr expr) () finish))))

(define (mir-lower-cwv-seq exprs finish)
  (if (null? (cdr exprs))
      (mir-lower-cwv-producer (car exprs) finish)
      (mir-lower-expr (car exprs)
        (lambda (ignored) (mir-lower-cwv-seq (cdr exprs) finish)))))

(define (mir-lower-cwv-letstar bindings body finish)
  (if (null? bindings)
      (mir-lower-cwv-seq body finish)
      (let ((b (car bindings)))
        (mir-lower-expr (cdr b)
          (lambda (atom)
            (mir-let (cdr (car b)) atom
              (mir-lower-cwv-letstar (cdr bindings) body finish)))))))

(define (mir-zip-params-atoms params atoms)
  (if (null? params)
      ()
      (cons (cons (cdr (car params)) (car atoms))
            (mir-zip-params-atoms (cdr params) (cdr atoms)))))

; Try fusing (call-with-values (lambda () ... (values e1..en)) (lambda (p1..pn) body))
; into direct mir-let bindings with zero BOX_VALUES / closure allocation.
(define (mir-try-lower-cwv head args cont)
  (if (and (sym-atom? head)
           (mir-cwv-name? (cdr head))
           (not (npl_hash_table_ref (cell-get MIR-DEFINED) (cdr head) #f))
           (pair? args) (pair? (cdr args)) (null? (cdr (cdr args))))
      (let ((prod (car args)) (cons-lam (car (cdr args))))
        (if (and (mir-tagged? prod 212) (null? (car (cdr prod)))
                 (mir-tagged? cons-lam 212) (mir-proper-sym-params? (car (cdr cons-lam)))
                 (null? (core-leading-bindings (car (cdr (cdr prod)))))
                 (mir-cwv-values-seq? (car (cdr (cdr prod)))
                                      (length (car (cdr cons-lam)))))
            (let ((params (car (cdr cons-lam)))
                  (cbody (car (cdr (cdr cons-lam)))))
              (mir-lower-cwv-seq (car (cdr (cdr prod)))
                (lambda (atoms)
                  (mir-wrap-let-pairs (mir-zip-params-atoms params atoms)
                    (mir-lower-body cbody cont)))))
            #f))
      #f))

; Lower application (head arg ...).
(define (mir-lower-app expr cont)
  (let ((head (car expr))
        (args (cdr expr)))
    (let ((esc-jid (if (sym-atom? head)
                       (string-assoc-value (cdr head) (cell-get MIR-ESCAPE-JOINS))
                       #f)))
      (if (and esc-jid (pair? args) (null? (cdr args)))
          (mir-lower-expr (car args) (lambda (a) (mir-jump esc-jid a)))
          (let ((cwv (mir-try-lower-cwv head args cont)))
            (if cwv
                cwv
                (let ((esc-cand (mir-escape-cc-direct-candidate head args)))
                  (if esc-cand
                      (let* ((k-name (car esc-cand))
                             (body (cdr esc-cand))
                             (jid (mir-fresh-join))
                             (param (mir-fresh-var "_mir_esc_"))
                             (jbody (if cont (cont (cons 100 param))
                                        (mir-return (cons 100 param))))
                             (saved (cell-get MIR-ESCAPE-JOINS)))
                        (cell-set! MIR-ESCAPE-JOINS (cons (cons k-name jid) saved))
                        (let ((lowered (mir-lower-body body (lambda (a) (mir-jump jid a)))))
                          (cell-set! MIR-ESCAPE-JOINS saved)
                          (mir-let-join jid param jbody lowered)))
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
                                      (mir-call fn-atom arg-atoms)))))))))))))))

; Main expression lowering entry point.
(define (mir-lower-expr expr cont)
  (cond
    ((mir-atom? expr)
     (cond
       ((not cont) (mir-return expr))
       ((if (sym-atom? expr) (mir-assigned? (cdr expr)) #f)
        (let ((name (mir-fresh-var "_mir_read_")))
          (mir-let name expr (cont (cons 100 name)))))
       (else (cont expr))))
    ((not (pair? expr))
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
           (mir-lower-forms (append (cdr form) (cdr forms))
                            globals fns inits))
          (else
           (mir-lower-forms (cdr forms) globals fns
             (cons (make-mir-init-expr (mir-lower-expr form #f)) inits)))))))

; A unit that defines or references a stack-allocation intrinsic name keeps
; its own source binding: MIR-STACK-OPS-ACTIVE goes false, mir/escape.scm
; leaves every allocation on the heap, and the generated ops that the other
; passes classify by name (control.scm, direct-calls.scm, the backend) can
; never be confused with a source call.
(define (mir-stack-op-name-used? names)
  (if (null? names)
      #f
      (if (stack-op-name? (car names))
          #t
          (mir-stack-op-name-used? (cdr names)))))

(define (mir-lower-program module-id forms)
  (mir-reset-counters!)
  (let ((defined (mir-collect-defined-names forms ()))
        (all-names (core-names-list forms #t ())))
    (cell-set! MIR-SHADOWED-PRIMS defined)
    (cell-set! MIR-STACK-OPS-ACTIVE
      (not (mir-stack-op-name-used? (append defined all-names))))
    (cell-set! MIR-DEFINED (npl_make_hash_table 3 #f #f 0))
    (mir-record-names! (cell-get MIR-DEFINED) (cell-get MIR-SHADOWED-PRIMS))
    (cell-set! MIR-USED-NAMES (npl_make_hash_table 3 #f #f 0))
    (mir-record-names! (cell-get MIR-USED-NAMES) all-names)
    (cell-set! MIR-ASSIGNED (npl_make_hash_table 3 #f #f 0))
    (mir-record-names! (cell-get MIR-ASSIGNED) (core-names-list forms #f ())))
  (let ((parts (mir-lower-forms forms () () ())))
    (make-mir-module module-id "program"
      (car parts)
      (car (cdr parts))
      (car (cdr (cdr parts))))))
