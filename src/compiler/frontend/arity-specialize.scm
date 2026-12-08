; General fixed-arity specialization for top-level `case-lambda` procedures.
;
; Any non-mutated top-level `(define f (case-lambda ((p ...) body) ...))`
; (expanded by `(scheme case-lambda)`) has each fixed-arity clause lifted into
; a dedicated top-level fixed-arity function `f$arity<k>`.  Every unshadowed
; direct call `(f a1 ... ak)` is rewritten at compile time to `(f$arity<k> a1 ... ak)`,
; which `direct-calls.scm` then analyzes and compiles as a zero-allocation
; direct call.  The original `f` binding remains intact for higher-order calls
; (`apply`, first-class procedure values, wrong-arity errors), preserving full
; R7RS semantics and differential consistency with `npli`.

; ---- AST helpers ----

(define (as-tag? node tag)
  (if (pair-shape? node)
      (if (number? (car node)) (= (car node) tag) #f)
      #f))

(define (as-sym-named? node name)
  (if (sym-atom? node) (string=? (cdr node) name) #f))

(define (as-unary-call? node fn-name)
  (if (pair-shape? node)
      (if (as-sym-named? (car node) fn-name)
          (if (pair-shape? (cdr node)) (null? (cdr (cdr node))) #f)
          #f)
      #f))

(define (as-cdr-chain? node argname depth)
  (if (= depth 0)
      (as-sym-named? node argname)
      (if (as-unary-call? node "cdr")
          (as-cdr-chain? (car (cdr node)) argname (- depth 1))
          #f)))

(define (as-name-in? name names)
  (cond
    ((null? names) #f)
    ((string=? name (car names)) #t)
    (else (as-name-in? name (cdr names)))))

(define (as-list-len xs n)
  (if (pair-shape? xs) (as-list-len (cdr xs) (+ n 1)) n))

(define (as-reverse xs acc)
  (if (null? xs) acc (as-reverse (cdr xs) (cons (car xs) acc))))

; ---- Collect set!-mutated variable names (never specialize mutated globals) ----

(define (as-collect-mutated-expr expr acc)
  (cond
    ((not (pair-shape? expr)) acc)
    ((sym-atom? expr) acc)
    ((as-tag? expr 204) acc) ; quote
    ((as-tag? expr 217) ; set!
     (let ((target (car (cdr expr)))
           (val (car (cdr (cdr expr)))))
       (as-collect-mutated-expr val
         (if (sym-atom? target) (cons (cdr target) acc) acc))))
    ((as-tag? expr 211) ; define fn
     (as-collect-mutated-list (car (cdr (cdr expr))) acc))
    ((as-tag? expr 200) ; define var
     (as-collect-mutated-expr (car (cdr (cdr expr))) acc))
    ((as-tag? expr 212) ; lambda
     (as-collect-mutated-list (car (cdr (cdr expr))) acc))
    ((or (as-tag? expr 214) (as-tag? expr 220) (as-tag? expr 221) (as-tag? expr 222))
     (as-collect-mutated-bindings (car (cdr expr))
       (as-collect-mutated-list (car (cdr (cdr expr))) acc)))
    (else (as-collect-mutated-list expr acc))))

(define (as-collect-mutated-bindings bindings acc)
  (if (pair-shape? bindings)
      (as-collect-mutated-bindings (cdr bindings)
        (as-collect-mutated-expr (cdr (car bindings)) acc))
      acc))

(define (as-collect-mutated-list xs acc)
  (if (pair-shape? xs)
      (as-collect-mutated-list (cdr xs)
        (as-collect-mutated-expr (car xs) acc))
      acc))

; ---- Match `(scheme case-lambda)` dispatch tree ----

; Unwrap nested `(let ((p_i (car (cdr^i argname)))) ... body)` for depth .. k-1.
; Returns `(params . body-expr)` or `#f`.
(define (as-match-bind-fixed expr argname depth target-arity)
  (if (= depth target-arity)
      (cons () expr)
      (if (as-tag? expr 214)
          (let ((bindings (car (cdr expr)))
                (body (car (cdr (cdr expr)))))
            (if (if (pair-shape? bindings)
                    (if (null? (cdr bindings))
                        (if (pair-shape? body) (null? (cdr body)) #f)
                        #f)
                    #f)
                (let ((param (car (car bindings)))
                      (init (cdr (car bindings))))
                  (if (if (sym-atom? param)
                          (if (as-unary-call? init "car")
                              (as-cdr-chain? (car (cdr init)) argname depth)
                              #f)
                          #f)
                      (let ((rest (as-match-bind-fixed
                                    (car body) argname (+ depth 1) target-arity)))
                        (if rest
                            (cons (cons param (car rest)) (cdr rest))
                            #f))
                      #f))
                #f))
          #f)))

; Match `(if (pair? (cdr^depth arg)) ... next)` down to `(if (null? (cdr^k arg)) then next)`.
; Returns `(arity params body-expr next-branch)` or `#f`.
(define (as-match-exact-clause expr argname depth)
  (if (not (as-tag? expr 213))
      #f
      (let ((test (car (cdr expr)))
            (then-br (car (cdr (cdr expr))))
            (else-br (car (cdr (cdr (cdr expr))))))
        (cond
          ((if (as-unary-call? test "null?")
               (as-cdr-chain? (car (cdr test)) argname depth)
               #f)
           (if (= depth 0)
               (cons 0 (cons () (cons then-br (cons else-br ()))))
               (let ((bound (as-match-bind-fixed then-br argname 0 depth)))
                 (if bound
                     (cons depth (cons (car bound) (cons (cdr bound) (cons else-br ()))))
                     #f))))
          ((if (as-unary-call? test "pair?")
               (as-cdr-chain? (car (cdr test)) argname depth)
               #f)
           (as-match-exact-clause then-br argname (+ depth 1)))
          (else #f)))))

; Extract all leading fixed-arity clauses from a case-lambda dispatch body.
; Returns a list of `(arity params body-expr)`.
(define (as-extract-clauses expr argname seen-arities)
  (let ((matched (as-match-exact-clause expr argname 0)))
    (if matched
        (let ((arity (car matched))
              (params (car (cdr matched)))
              (body (car (cdr (cdr matched))))
              (next (car (cdr (cdr (cdr matched))))))
          (if (as-arity-seen? arity seen-arities)
              (as-extract-clauses next argname seen-arities)
              (cons (cons arity (cons params (cons body ())))
                    (as-extract-clauses next argname (cons arity seen-arities)))))
        ())))

(define (as-arity-seen? arity xs)
  (cond
    ((null? xs) #f)
    ((= arity (car xs)) #t)
    (else (as-arity-seen? arity (cdr xs)))))

; Check if a top-level form is `(define name (lambda args body))` where body
; has one or more fixed-arity `case-lambda` clauses.
; Returns `(name argname clauses)` or `#f`.
(define (as-match-top-case-lambda form mutated)
  (cond
    ((as-tag? form 200)
     (let ((target (car (cdr form)))
           (init (car (cdr (cdr form)))))
       (if (if (sym-atom? target)
               (if (not (as-name-in? (cdr target) mutated))
                   (as-tag? init 212)
                   #f)
               #f)
           (let ((params (car (cdr init)))
                 (body (car (cdr (cdr init)))))
             (if (if (sym-atom? params)
                     (if (pair-shape? body) (null? (cdr body)) #f)
                     #f)
                 (let ((clauses (as-extract-clauses (car body) (cdr params) ())))
                   (if (null? clauses)
                       #f
                       (cons (cdr target) (cons (cdr params) (cons clauses ())))))
                 #f))
           #f)))
    (else #f)))

; ---- Build specialized definitions and lookup table ----

(define (as-spec-name fn-name arity)
  (string-append fn-name "$arity" (number->string arity)))

(define (as-make-spec-defs fn-name clauses)
  (if (null? clauses)
      ()
      (let* ((clause (car clauses))
             (arity (car clause))
             (params (car (cdr clause)))
             (body (car (cdr (cdr clause))))
             (sname (as-spec-name fn-name arity)))
        (cons (cons 211
                (cons (cons (cons 100 sname) params)
                      (cons (cons body ()) ())))
              (as-make-spec-defs fn-name (cdr clauses))))))

(define (as-make-table-entries fn-name clauses)
  (if (null? clauses)
      ()
      (let* ((clause (car clauses))
             (arity (car clause)))
        (cons (cons arity (as-spec-name fn-name arity))
              (as-make-table-entries fn-name (cdr clauses))))))

(define (as-lookup-spec table fn-name arity)
  (cond
    ((null? table) #f)
    ((string=? fn-name (car (car table)))
     (as-lookup-arity (cdr (car table)) arity))
    (else (as-lookup-spec (cdr table) fn-name arity))))

(define (as-lookup-arity entries arity)
  (cond
    ((null? entries) #f)
    ((= arity (car (car entries))) (cdr (car entries)))
    (else (as-lookup-arity (cdr entries) arity))))

; ---- Rewrite unshadowed call sites ----

(define (as-param-names params acc)
  (cond
    ((null? params) acc)
    ((sym-atom? params) (cons (cdr params) acc))
    ((pair-shape? params)
     (as-param-names (cdr params)
       (if (sym-atom? (car params)) (cons (cdr (car params)) acc) acc)))
    (else acc)))

(define (as-binding-names bindings acc)
  (if (pair-shape? bindings)
      (let ((k (car (car bindings))))
        (as-binding-names (cdr bindings)
          (if (sym-atom? k) (cons (cdr k) acc) acc)))
      acc))

(define (as-rewrite-expr expr table shadowed)
  (cond
    ((not (pair-shape? expr)) expr)
    ((sym-atom? expr) expr)
    ((as-tag? expr 204) expr) ; quote
    ((as-tag? expr 101) expr) ; string
    ((as-tag? expr 102) expr) ; char
    ((as-tag? expr 104) expr) ; bytevector
    ((as-tag? expr 108) expr) ; #t
    ((as-tag? expr 109) expr) ; #f
    ((as-tag? expr 110) expr) ; unspecified
    ((as-tag? expr 205) expr) ; keyword
    ((as-tag? expr 211) ; define fn
     (let* ((sig (car (cdr expr)))
            (body (car (cdr (cdr expr))))
            (inner-shadow (as-param-names (cdr sig) shadowed)))
       (cons 211 (cons sig (cons (as-rewrite-list body table inner-shadow) ())))))
    ((as-tag? expr 200) ; define var
     (cons 200 (cons (car (cdr expr))
       (cons (as-rewrite-expr (car (cdr (cdr expr))) table shadowed) ()))))
    ((as-tag? expr 212) ; lambda
     (let* ((params (car (cdr expr)))
            (body (car (cdr (cdr expr))))
            (inner-shadow (as-param-names params shadowed)))
       (cons 212 (cons params (cons (as-rewrite-list body table inner-shadow) ())))))
    ((as-tag? expr 213) ; if
     (cons 213
       (cons (as-rewrite-expr (car (cdr expr)) table shadowed)
         (cons (as-rewrite-expr (car (cdr (cdr expr))) table shadowed)
           (cons (as-rewrite-expr (car (cdr (cdr (cdr expr)))) table shadowed) ())))))
    ((as-tag? expr 216) ; begin
     (cons 216 (as-rewrite-list (cdr expr) table shadowed)))
    ((as-tag? expr 217) ; set!
     (cons 217 (cons (car (cdr expr))
       (cons (as-rewrite-expr (car (cdr (cdr expr))) table shadowed) ()))))
    ((as-tag? expr 214) ; let
     (let* ((bindings (car (cdr expr)))
            (body (car (cdr (cdr expr))))
            (new-bindings (as-rewrite-bindings bindings table shadowed))
            (inner-shadow (as-binding-names bindings shadowed)))
       (cons 214 (cons new-bindings (cons (as-rewrite-list body table inner-shadow) ())))))
    ((as-tag? expr 220) ; let*
     (as-rewrite-letstar (car (cdr expr)) (car (cdr (cdr expr))) table shadowed))
    ((or (as-tag? expr 221) (as-tag? expr 222)) ; letrec / letrec*
     (let* ((bindings (car (cdr expr)))
            (body (car (cdr (cdr expr))))
            (inner-shadow (as-binding-names bindings shadowed)))
       (cons (car expr)
         (cons (as-rewrite-bindings bindings table inner-shadow)
           (cons (as-rewrite-list body table inner-shadow) ())))))
    ((as-tag? expr 225) ; with-continuation-mark
     (cons 225 (as-rewrite-list (cdr expr) table shadowed)))
    ((number? (car expr))
     ; Any other tagged core node: leave tag intact, rewrite subforms.
     (cons (car expr) (as-rewrite-list (cdr expr) table shadowed)))
    (else
     ; Application `(head arg ...)`
     (let* ((head (car expr))
            (args (as-rewrite-list (cdr expr) table shadowed)))
       (if (if (sym-atom? head) (not (as-name-in? (cdr head) shadowed)) #f)
           (let ((spec (as-lookup-spec table (cdr head) (as-list-len args 0))))
             (if spec
                 (cons (cons 100 spec) args)
                 (cons head args)))
           (cons (as-rewrite-expr head table shadowed) args))))))

(define (as-rewrite-bindings bindings table shadowed)
  (if (pair-shape? bindings)
      (cons (cons (car (car bindings))
                  (as-rewrite-expr (cdr (car bindings)) table shadowed))
            (as-rewrite-bindings (cdr bindings) table shadowed))
      bindings))

(define (as-rewrite-letstar bindings body table shadowed)
  (let loop ((bs bindings) (sh shadowed) (acc ()))
    (if (pair-shape? bs)
        (let* ((b (car bs))
               (k (car b))
               (v (as-rewrite-expr (cdr b) table sh))
               (next-sh (if (sym-atom? k) (cons (cdr k) sh) sh)))
          (loop (cdr bs) next-sh (cons (cons k v) acc)))
        (cons 220
          (cons (as-reverse acc ())
            (cons (as-rewrite-list body table sh) ()))))))

(define (as-rewrite-list xs table shadowed)
  (if (pair-shape? xs)
      (cons (as-rewrite-expr (car xs) table shadowed)
            (as-rewrite-list (cdr xs) table shadowed))
      xs))

; ---- Pass entry ----

(define (arity-specialize-program forms)
  (let ((mutated (as-collect-mutated-list forms ())))
    (let scan ((rest forms) (table ()) (out ()))
      (if (null? rest)
          (if (null? table)
              forms
              (as-rewrite-list (as-reverse out ()) table ()))
          (let* ((form (car rest))
                 (matched (as-match-top-case-lambda form mutated)))
            (if matched
                (let* ((fn-name (car matched))
                       (clauses (car (cdr (cdr matched))))
                       (defs (as-make-spec-defs fn-name clauses))
                       (entry (cons fn-name (as-make-table-entries fn-name clauses))))
                  (scan (cdr rest)
                        (cons entry table)
                        (cons form (append-list (as-reverse defs ()) out))))
                (scan (cdr rest) table (cons form out))))))))
