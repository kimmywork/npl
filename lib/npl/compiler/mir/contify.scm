; MIR Local Loop Lifting / Contification (P2.2).
;
; Lifts non-escaping, tail-called single-binding local loops (named-let
; `(let-join j r jbody (letrec ((loop (lambda ...))) (jump j loop)))` and
; direct `(letrec ((loop (lambda ...))) body)`) to private top-level MIR
; functions with explicit immutable free-variable parameters.
;
; This eliminates closure & cell allocation for local loops and unlocks
; direct-safe self-loop compilation for both the loop and its enclosing
; function.

(define MIR-LIFT-N (cell 0))
(define MIR-LIFTED-FNS (cell ()))

(define (mir-fresh-lifted-name)
  (cell-set! MIR-LIFT-N (+ 1 (cell-get MIR-LIFT-N)))
  (let ((name (string-append "_mir_loop_" (number->string (cell-get MIR-LIFT-N)))))
    (if (npl_hash_table_ref (cell-get MIR-DEFINED) name #f)
        (mir-fresh-lifted-name)
        name)))

; Extract (params . body) from a letrec RHS of shape:
;   (mir-let tmp (mir-lambda params lbody) (mir-return (100 . tmp)))
(define (mir-extract-loop-lambda term)
  (if (mir-tagged? term MIR-LET-TAG)
      (let ((var (mir-let-var term))
            (rhs (mir-let-rhs term))
            (body (mir-let-body term)))
        (if (if (mir-tagged? rhs MIR-LAMBDA-TAG)
                (if (mir-tagged? body MIR-RET-TAG)
                    (mir-var-in-atom? var (mir-return-atom body))
                    #f)
                #f)
            (cons (mir-lambda-params rhs) (mir-lambda-body rhs))
            #f))
      #f))

(define (mir-fixed-param-names params)
  (cond
    ((null? params) ())
    ((if (pair? params) (sym-atom? (car params)) #f)
     (let ((rest (mir-fixed-param-names (cdr params))))
       (if rest (cons (cdr (car params)) rest) #f)))
    (else #f)))

; ---- Free jump check (cannot lift a body that jumps to an outer join) ----

(define (mir-has-free-jump-bindings? bs bound-joins)
  (if (null? bs)
      #f
      (if (mir-has-free-jump? (cdr (car bs)) bound-joins)
          #t
          (mir-has-free-jump-bindings? (cdr bs) bound-joins))))

(define (mir-has-free-jump? term bound-joins)
  (cond
    ((mir-tagged? term MIR-JUMP-TAG)
     (not (string-member? (mir-jump-id term) bound-joins)))
    ((mir-tagged? term MIR-LET-TAG)
     (if (if (mir-tagged? (mir-let-rhs term) MIR-LAMBDA-TAG)
             (mir-has-free-jump? (mir-lambda-body (mir-let-rhs term)) bound-joins)
             #f)
         #t
         (mir-has-free-jump? (mir-let-body term) bound-joins)))
    ((mir-tagged? term MIR-JOIN-TAG)
     (let ((next-joins (cons (mir-join-id term) bound-joins)))
       (if (mir-has-free-jump? (mir-join-jbody term) bound-joins)
           #t
           (mir-has-free-jump? (mir-join-body term) next-joins))))
    ((mir-tagged? term MIR-IF-TAG)
     (if (mir-has-free-jump? (mir-if-then term) bound-joins)
         #t
         (mir-has-free-jump? (mir-if-else term) bound-joins)))
    ((mir-tagged? term MIR-LETREC-TAG)
     (if (mir-has-free-jump-bindings? (mir-letrec-bindings term) bound-joins)
         #t
         (mir-has-free-jump? (mir-letrec-body term) bound-joins)))
    ((mir-tagged? term MIR-MARK-TAG)
     (mir-has-free-jump? (mir-mark-body term) bound-joins))
    ((mir-tagged? term MIR-SEQ-TAG)
     (mir-has-free-jump? (mir-seq-next term) bound-joins))
    (else #f)))

; ---- Non-escaping call-only check ----
; allow-val: #t allows (mir-call-val (100 . name) args) as well as mir-call.
(define (mir-call-only-simple? name arity allow-val s)
  (cond
    ((mir-atom? s) (not (mir-var-in-atom? name s)))
    ((mir-tagged? s MIR-PRIM-TAG)
     (not (mir-var-in-atoms? name (mir-prim-args s))))
    ((mir-tagged? s MIR-LAMBDA-TAG)
     (if (mir-param-has? name (mir-lambda-params s))
         #t
         (mir-call-only-term? name arity allow-val (mir-lambda-body s))))
    ((mir-tagged? s MIR-SET-TAG)
     (if (mir-var-in-atom? name (mir-set-sym s))
         #f
         (not (mir-var-in-atom? name (mir-set-val s)))))
    ((mir-tagged? s MIR-CALL-VAL-TAG)
     (if (mir-var-in-atoms? name (mir-call-val-args s))
         #f
         (if (mir-var-in-atom? name (mir-call-val-fn s))
             (if allow-val (= (length (mir-call-val-args s)) arity) #f)
             #t)))
    (else #f)))

(define (mir-call-only-bindings? name arity allow-val bs)
  (if (null? bs)
      #t
      (if (mir-call-only-term? name arity allow-val (cdr (car bs)))
          (mir-call-only-bindings? name arity allow-val (cdr bs))
          #f)))

(define (mir-call-only-term? name arity allow-val term)
  (cond
    ((mir-tagged? term MIR-RET-TAG)
     (not (mir-var-in-atom? name (mir-return-atom term))))
    ((mir-tagged? term MIR-JUMP-TAG)
     (not (mir-var-in-atom? name (mir-jump-arg term))))
    ((mir-tagged? term MIR-LET-TAG)
     (if (mir-call-only-simple? name arity allow-val (mir-let-rhs term))
         (if (string=? name (mir-let-var term))
             #t
             (mir-call-only-term? name arity allow-val (mir-let-body term)))
         #f))
    ((mir-tagged? term MIR-JOIN-TAG)
     (if (if (string=? name (mir-join-param term))
             #t
             (mir-call-only-term? name arity allow-val (mir-join-jbody term)))
         (mir-call-only-term? name arity allow-val (mir-join-body term))
         #f))
    ((mir-tagged? term MIR-IF-TAG)
     (if (mir-var-in-atom? name (mir-if-test term))
         #f
         (if (mir-call-only-term? name arity allow-val (mir-if-then term))
             (mir-call-only-term? name arity allow-val (mir-if-else term))
             #f)))
    ((mir-tagged? term MIR-CALL-TAG)
     (if (mir-var-in-atoms? name (mir-call-args term))
         #f
         (if (mir-var-in-atom? name (mir-call-fn term))
             (= (length (mir-call-args term)) arity)
             #t)))
    ((mir-tagged? term MIR-LETREC-TAG)
     (if (assoc-string? name (mir-letrec-bindings term))
         #t
         (if (mir-call-only-bindings? name arity allow-val (mir-letrec-bindings term))
             (mir-call-only-term? name arity allow-val (mir-letrec-body term))
             #f)))
    ((mir-tagged? term MIR-MARK-TAG)
     (if (if (mir-var-in-atom? name (mir-mark-key term))
             #t
             (mir-var-in-atom? name (mir-mark-val term)))
         #f
         (mir-call-only-term? name arity allow-val (mir-mark-body term))))
    ((mir-tagged? term MIR-SEQ-TAG)
     (if (mir-call-only-simple? name arity allow-val (mir-seq-simple term))
         (mir-call-only-term? name arity allow-val (mir-seq-next term))
         #f))
    (else #f)))

; ---- Free local variable collection ----

(define (mir-add-fv name bound locals acc)
  (if (if (string-member? name locals)
          (if (not (string-member? name bound))
              (not (string-member? name acc))
              #f)
          #f)
      (cons name acc)
      acc))

(define (mir-fvs-atom atom bound locals acc)
  (if (sym-atom? atom) (mir-add-fv (cdr atom) bound locals acc) acc))

(define (mir-fvs-atoms atoms bound locals acc)
  (if (null? atoms)
      acc
      (mir-fvs-atoms (cdr atoms) bound locals
        (mir-fvs-atom (car atoms) bound locals acc))))

(define (mir-push-params params bound)
  (cond
    ((null? params) bound)
    ((sym-atom? params) (cons (cdr params) bound))
    ((pair? params)
     (mir-push-params (cdr params) (cons (cdr (car params)) bound)))
    (else bound)))

(define (mir-push-bindings bs bound)
  (if (null? bs) bound (mir-push-bindings (cdr bs) (cons (car (car bs)) bound))))

(define (mir-fvs-simple s bound locals acc)
  (cond
    ((mir-atom? s) (mir-fvs-atom s bound locals acc))
    ((mir-tagged? s MIR-PRIM-TAG)
     (mir-fvs-atoms (mir-prim-args s) bound locals acc))
    ((mir-tagged? s MIR-LAMBDA-TAG)
     (mir-fvs-term (mir-lambda-body s)
       (mir-push-params (mir-lambda-params s) bound) locals acc))
    ((mir-tagged? s MIR-SET-TAG)
     (mir-fvs-atom (mir-set-val s) bound locals
       (mir-fvs-atom (mir-set-sym s) bound locals acc)))
    ((mir-tagged? s MIR-CALL-VAL-TAG)
     (mir-fvs-atoms (mir-call-val-args s) bound locals
       (mir-fvs-atom (mir-call-val-fn s) bound locals acc)))
    (else acc)))

(define (mir-fvs-bindings bs bound locals acc)
  (if (null? bs)
      acc
      (mir-fvs-bindings (cdr bs) bound locals
        (mir-fvs-term (cdr (car bs)) bound locals acc))))

(define (mir-fvs-term term bound locals acc)
  (cond
    ((mir-tagged? term MIR-RET-TAG)
     (mir-fvs-atom (mir-return-atom term) bound locals acc))
    ((mir-tagged? term MIR-JUMP-TAG)
     (mir-fvs-atom (mir-jump-arg term) bound locals acc))
    ((mir-tagged? term MIR-LET-TAG)
     (mir-fvs-term (mir-let-body term)
       (cons (mir-let-var term) bound) locals
       (mir-fvs-simple (mir-let-rhs term) bound locals acc)))
    ((mir-tagged? term MIR-JOIN-TAG)
     (mir-fvs-term (mir-join-body term) bound locals
       (mir-fvs-term (mir-join-jbody term)
         (cons (mir-join-param term) bound) locals acc)))
    ((mir-tagged? term MIR-IF-TAG)
     (mir-fvs-term (mir-if-else term) bound locals
       (mir-fvs-term (mir-if-then term) bound locals
         (mir-fvs-atom (mir-if-test term) bound locals acc))))
    ((mir-tagged? term MIR-CALL-TAG)
     (mir-fvs-atoms (mir-call-args term) bound locals
       (mir-fvs-atom (mir-call-fn term) bound locals acc)))
    ((mir-tagged? term MIR-LETREC-TAG)
     (let ((inner-b (mir-push-bindings (mir-letrec-bindings term) bound)))
       (mir-fvs-term (mir-letrec-body term) inner-b locals
         (mir-fvs-bindings (mir-letrec-bindings term) inner-b locals acc))))
    ((mir-tagged? term MIR-MARK-TAG)
     (mir-fvs-term (mir-mark-body term) bound locals
       (mir-fvs-atom (mir-mark-val term) bound locals
         (mir-fvs-atom (mir-mark-key term) bound locals acc))))
    ((mir-tagged? term MIR-SEQ-TAG)
     (mir-fvs-term (mir-seq-next term) bound locals
       (mir-fvs-simple (mir-seq-simple term) bound locals acc)))
    (else acc)))

; ---- Rewrite calls from old-name to new-name with prepended fv-atoms ----

(define (mir-names->atoms names)
  (if (null? names)
      ()
      (cons (cons 100 (car names)) (mir-names->atoms (cdr names)))))

(define (mir-rewrite-call-simple old-name new-name fv-atoms s)
  (cond
    ((mir-tagged? s MIR-CALL-VAL-TAG)
     (if (mir-var-in-atom? old-name (mir-call-val-fn s))
         (mir-call-val (cons 100 new-name)
                       (append fv-atoms (mir-call-val-args s)))
         s))
    ((mir-tagged? s MIR-LAMBDA-TAG)
     (if (mir-param-has? old-name (mir-lambda-params s))
         s
         (mir-lambda (mir-lambda-params s)
           (mir-rewrite-call-term old-name new-name fv-atoms (mir-lambda-body s)))))
    (else s)))

(define (mir-rewrite-call-bindings old-name new-name fv-atoms bs)
  (if (null? bs)
      ()
      (cons (cons (car (car bs))
                  (mir-rewrite-call-term old-name new-name fv-atoms (cdr (car bs))))
            (mir-rewrite-call-bindings old-name new-name fv-atoms (cdr bs)))))

(define (mir-rewrite-call-term old-name new-name fv-atoms term)
  (cond
    ((mir-tagged? term MIR-LET-TAG)
     (let ((var (mir-let-var term)))
       (mir-let var
         (mir-rewrite-call-simple old-name new-name fv-atoms (mir-let-rhs term))
         (if (string=? var old-name)
             (mir-let-body term)
             (mir-rewrite-call-term old-name new-name fv-atoms (mir-let-body term))))))
    ((mir-tagged? term MIR-JOIN-TAG)
     (mir-let-join (mir-join-id term) (mir-join-param term)
       (if (string=? (mir-join-param term) old-name)
           (mir-join-jbody term)
           (mir-rewrite-call-term old-name new-name fv-atoms (mir-join-jbody term)))
       (mir-rewrite-call-term old-name new-name fv-atoms (mir-join-body term))))
    ((mir-tagged? term MIR-IF-TAG)
     (mir-if (mir-if-test term)
       (mir-rewrite-call-term old-name new-name fv-atoms (mir-if-then term))
       (mir-rewrite-call-term old-name new-name fv-atoms (mir-if-else term))))
    ((mir-tagged? term MIR-CALL-TAG)
     (if (mir-var-in-atom? old-name (mir-call-fn term))
         (mir-call (cons 100 new-name)
                   (append fv-atoms (mir-call-args term)))
         term))
    ((mir-tagged? term MIR-LETREC-TAG)
     (if (assoc-string? old-name (mir-letrec-bindings term))
         term
         (mir-letrec (mir-letrec-kind term)
           (mir-rewrite-call-bindings old-name new-name fv-atoms (mir-letrec-bindings term))
           (mir-rewrite-call-term old-name new-name fv-atoms (mir-letrec-body term)))))
    ((mir-tagged? term MIR-MARK-TAG)
     (mir-with-mark (mir-mark-key term) (mir-mark-val term)
       (mir-rewrite-call-term old-name new-name fv-atoms (mir-mark-body term))))
    ((mir-tagged? term MIR-SEQ-TAG)
     (mir-seq
       (mir-rewrite-call-simple old-name new-name fv-atoms (mir-seq-simple term))
       (mir-rewrite-call-term old-name new-name fv-atoms (mir-seq-next term))))
    (else term)))

(define (mir-any-in-list? xs ys)
  (if (null? xs)
      #f
      (if (string-member? (car xs) ys) #t (mir-any-in-list? (cdr xs) ys))))

(define (mir-try-lift-loop loop-name lterm call-target call-body allow-val locals mutated)
  (let ((pair (mir-extract-loop-lambda lterm)))
    (if (not pair)
        #f
        (let ((params (car pair))
              (lbody (cdr pair)))
          (let ((pnames (mir-fixed-param-names params)))
            (if (not pnames)
                #f
                (let ((arity (length pnames)))
                  (if (if (mir-has-free-jump? lbody ())
                          #f
                          (if (mir-call-only-term? loop-name arity #f lbody)
                              (mir-call-only-term? call-target arity allow-val call-body)
                              #f))
                      (let ((fvs (rev (mir-fvs-term lbody (cons loop-name pnames) locals ()))))
                        (if (if (mir-any-in-list? fvs mutated)
                                #f
                                (<= (+ (length fvs) arity) 10))
                            (let ((lifted-name (mir-fresh-lifted-name))
                                  (fv-atoms (mir-names->atoms fvs)))
                              (let ((raw-lbody
                                      (mir-rewrite-call-term loop-name lifted-name fv-atoms lbody))
                                    (new-cbody
                                      (mir-rewrite-call-term call-target lifted-name fv-atoms call-body)))
                                (let ((lbody-locals (append fvs pnames))
                                      (lbody-mutated (mir-collect-sets-term raw-lbody ())))
                                  (let ((new-lbody
                                          (mir-contify-term raw-lbody lbody-locals lbody-mutated)))
                                    (cell-set! MIR-LIFTED-FNS
                                      (cons (make-mir-fn lifted-name
                                              (append fv-atoms params)
                                              "private"
                                              (mir-compute-effects new-lbody)
                                              new-lbody)
                                            (cell-get MIR-LIFTED-FNS)))
                                    new-cbody))))
                            #f))
                      #f))))))))

; ---- Structural walk ----

(define (mir-contify-simple s locals mutated)
  (if (mir-tagged? s MIR-LAMBDA-TAG)
      (let ((ps (mir-lambda-params s)))
        (mir-lambda ps
          (mir-contify-term (mir-lambda-body s)
            (mir-push-params ps locals) mutated)))
      s))

(define (mir-contify-bindings bs locals mutated)
  (if (null? bs)
      ()
      (cons (cons (car (car bs)) (mir-contify-term (cdr (car bs)) locals mutated))
            (mir-contify-bindings (cdr bs) locals mutated))))

; ---- Mutual-recursion letrec lifting ----
; Extracts ((name params pnames arity lbody) ...) for all bindings, or #f.
(define (mir-extract-mutual-infos bs)
  (if (null? bs)
      ()
      (let ((b (car bs)))
        (let ((pair (mir-extract-loop-lambda (cdr b))))
          (if (not pair)
              #f
              (let ((params (car pair))
                    (lbody (cdr pair)))
                (let ((pnames (mir-fixed-param-names params)))
                  (if (if (not pnames) #t (mir-has-free-jump? lbody ()))
                      #f
                      (let ((rest (mir-extract-mutual-infos (cdr bs))))
                        (if (not rest)
                            #f
                            (cons (cons (car b)
                                    (cons params
                                      (cons pnames
                                        (cons (length pnames)
                                          (cons lbody ())))))
                                  rest)))))))))))

(define (mir-info-name info) (car info))
(define (mir-info-params info) (car (cdr info)))
(define (mir-info-pnames info) (car (cdr (cdr info))))
(define (mir-info-arity info) (car (cdr (cdr (cdr info)))))
(define (mir-info-lbody info) (car (cdr (cdr (cdr (cdr info))))))

(define (mir-mutual-names infos)
  (if (null? infos)
      ()
      (cons (mir-info-name (car infos)) (mir-mutual-names (cdr infos)))))

(define (mir-mutual-call-only-in-bodies? name arity infos)
  (if (null? infos)
      #t
      (if (mir-call-only-term? name arity #t (mir-info-lbody (car infos)))
          (mir-mutual-call-only-in-bodies? name arity (cdr infos))
          #f)))

(define (mir-mutual-all-call-only? check-infos all-infos body)
  (if (null? check-infos)
      #t
      (let ((info (car check-infos)))
        (let ((nm (mir-info-name info))
              (ar (mir-info-arity info)))
          (if (if (mir-call-only-term? nm ar #t body)
                  (mir-mutual-call-only-in-bodies? nm ar all-infos)
                  #f)
              (mir-mutual-all-call-only? (cdr check-infos) all-infos body)
              #f)))))

(define (mir-mutual-collect-fvs infos all-names locals acc)
  (if (null? infos)
      acc
      (let ((info (car infos)))
        (mir-mutual-collect-fvs (cdr infos) all-names locals
          (mir-fvs-term (mir-info-lbody info)
            (append all-names (mir-info-pnames info)) locals acc)))))

(define (mir-mutual-arities-ok? infos nfvs)
  (if (null? infos)
      #t
      (if (<= (+ nfvs (mir-info-arity (car infos))) 10)
          (mir-mutual-arities-ok? (cdr infos) nfvs)
          #f)))

(define (mir-mutual-assign-names infos)
  (if (null? infos)
      ()
      (cons (cons (mir-info-name (car infos)) (mir-fresh-lifted-name))
            (mir-mutual-assign-names (cdr infos)))))

(define (mir-rewrite-many-calls rename-map fv-atoms term)
  (if (null? rename-map)
      term
      (let ((entry (car rename-map)))
        (mir-rewrite-many-calls (cdr rename-map) fv-atoms
          (mir-rewrite-call-term (car entry) (cdr entry) fv-atoms term)))))

(define (mir-emit-mutual-lifted infos rem-map all-map fvs fv-atoms)
  (if (null? infos)
      0
      (let ((info (car infos))
            (lifted-name (cdr (car rem-map))))
        (let ((raw-lbody
                (mir-rewrite-many-calls all-map fv-atoms (mir-info-lbody info)))
              (pnames (mir-info-pnames info)))
          (let ((lbody-locals (append fvs pnames))
                (lbody-mutated (mir-collect-sets-term raw-lbody ())))
            (let ((new-lbody
                    (mir-contify-term raw-lbody lbody-locals lbody-mutated)))
              (cell-set! MIR-LIFTED-FNS
                (cons (make-mir-fn lifted-name
                        (append fv-atoms (mir-info-params info))
                        "private"
                        (mir-compute-effects new-lbody)
                        new-lbody)
                      (cell-get MIR-LIFTED-FNS)))
              (mir-emit-mutual-lifted (cdr infos) (cdr rem-map) all-map fvs fv-atoms)))))))

(define (mir-try-lift-mutual-letrec bs body locals mutated)
  (let ((infos (mir-extract-mutual-infos bs)))
    (if (not infos)
        #f
        (if (mir-mutual-all-call-only? infos infos body)
            (let ((all-names (mir-mutual-names infos)))
              (let ((fvs (rev (mir-mutual-collect-fvs infos all-names locals ()))))
                (if (if (mir-any-in-list? fvs mutated)
                        #f
                        (mir-mutual-arities-ok? infos (length fvs)))
                    (let ((rename-map (mir-mutual-assign-names infos))
                          (fv-atoms (mir-names->atoms fvs)))
                      (mir-emit-mutual-lifted infos rename-map rename-map fvs fv-atoms)
                      (mir-rewrite-many-calls rename-map fv-atoms body))
                    #f)))
            #f))))

; ---- Non-recursive local helper lambda lifting ----
(define (mir-try-lift-local-lambda var lam body locals mutated)
  (if (not (mir-var-used-in-term? var body))
      #f
      (let ((params (mir-lambda-params lam))
            (lbody (mir-lambda-body lam)))
        (let ((pnames (mir-fixed-param-names params)))
          (if (not pnames)
              #f
              (let ((arity (length pnames)))
                (if (if (mir-has-free-jump? lbody ())
                        #f
                        (mir-call-only-term? var arity #t body))
                    (let ((fvs (rev (mir-fvs-term lbody pnames locals ()))))
                      (if (if (mir-any-in-list? fvs mutated)
                              #f
                              (<= (+ (length fvs) arity) 10))
                          (let ((lifted-name (mir-fresh-lifted-name))
                                (fv-atoms (mir-names->atoms fvs)))
                            (let ((new-cbody
                                    (mir-rewrite-call-term var lifted-name fv-atoms body))
                                  (lbody-locals (append fvs pnames))
                                  (lbody-mutated (mir-collect-sets-term lbody ())))
                              (let ((new-lbody
                                      (mir-contify-term lbody lbody-locals lbody-mutated)))
                                (cell-set! MIR-LIFTED-FNS
                                  (cons (make-mir-fn lifted-name
                                          (append fv-atoms params)
                                          "private"
                                          (mir-compute-effects new-lbody)
                                          new-lbody)
                                        (cell-get MIR-LIFTED-FNS)))
                                new-cbody)))
                          #f))
                    #f)))))))

(define (mir-contify-term term locals mutated)
  (cond
    ((mir-tagged? term MIR-JOIN-TAG)
     (let ((jid (mir-join-id term))
           (param (mir-join-param term))
           (jbody (mir-join-jbody term))
           (body (mir-join-body term)))
       ; Shape 1: named-let lowered to (let-join j param jbody (letrec ((loop lam)) (jump j loop)))
       (let ((lifted
               (if (if (mir-tagged? body MIR-LETREC-TAG)
                       (let ((bs (mir-letrec-bindings body))
                             (lr-body (mir-letrec-body body)))
                         (if (if (pair? bs) (null? (cdr bs)) #f)
                             (if (mir-tagged? lr-body MIR-JUMP-TAG)
                                 (if (string=? (mir-jump-id lr-body) jid)
                                     (mir-var-in-atom? (car (car bs)) (mir-jump-arg lr-body))
                                     #f)
                                 #f)
                             #f))
                       #f)
                   (let ((b (car (mir-letrec-bindings body))))
                     (mir-try-lift-loop (car b) (cdr b) param jbody #t locals mutated))
                   #f)))
         (if lifted
             (mir-contify-term lifted locals mutated)
             (mir-let-join jid param
               (mir-contify-term jbody (cons param locals) mutated)
               (mir-contify-term body locals mutated))))))
    ((mir-tagged? term MIR-LETREC-TAG)
     (let ((bs (mir-letrec-bindings term))
           (body (mir-letrec-body term)))
       ; Shape 2: direct single-binding or mutually recursive multi-binding letrec
       (let ((lifted
               (if (pair? bs)
                   (if (null? (cdr bs))
                       (let ((b (car bs)))
                         (mir-try-lift-loop (car b) (cdr b) (car b) body #t locals mutated))
                       (mir-try-lift-mutual-letrec bs body locals mutated))
                   #f)))
         (if lifted
             (mir-contify-term lifted locals mutated)
             (let ((inner-locals (mir-push-bindings bs locals)))
               (mir-letrec (mir-letrec-kind term)
                 (mir-contify-bindings bs inner-locals mutated)
                 (mir-contify-term body inner-locals mutated)))))))
    ((mir-tagged? term MIR-LET-TAG)
     (let ((var (mir-let-var term))
           (rhs (mir-let-rhs term))
           (body (mir-let-body term)))
       (let ((lifted
               (if (mir-tagged? rhs MIR-LAMBDA-TAG)
                   (if (if (mir-tagged? body MIR-LET-TAG)
                           (if (mir-var-in-atom? var (mir-let-rhs body))
                               (not (mir-var-used-in-term? var (mir-let-body body)))
                               #f)
                           #f)
                       (mir-try-lift-local-lambda (mir-let-var body) rhs
                         (mir-let-body body) locals mutated)
                       (mir-try-lift-local-lambda var rhs body locals mutated))
                   #f)))
         (if lifted
             (mir-contify-term lifted locals mutated)
             (mir-let var
               (mir-contify-simple rhs locals mutated)
               (mir-contify-term body (cons var locals) mutated))))))
    ((mir-tagged? term MIR-IF-TAG)
     (mir-if (mir-if-test term)
       (mir-contify-term (mir-if-then term) locals mutated)
       (mir-contify-term (mir-if-else term) locals mutated)))
    ((mir-tagged? term MIR-MARK-TAG)
     (mir-with-mark (mir-mark-key term) (mir-mark-val term)
       (mir-contify-term (mir-mark-body term) locals mutated)))
    ((mir-tagged? term MIR-SEQ-TAG)
     (mir-seq (mir-contify-simple (mir-seq-simple term) locals mutated)
              (mir-contify-term (mir-seq-next term) locals mutated)))
    (else term)))

(define (mir-contify-fns fns)
  (if (null? fns)
      ()
      (let ((fn (car fns)))
        (let ((locals (mir-push-params (mir-fn-params fn) ()))
              (mutated (mir-collect-sets-term (mir-fn-body fn) ())))
          (let ((body (mir-contify-term (mir-fn-body fn) locals mutated)))
            (cons (make-mir-fn (mir-fn-name fn) (mir-fn-params fn)
                               (mir-fn-vis fn) (mir-compute-effects body) body)
                  (mir-contify-fns (cdr fns))))))))

(define (mir-contify-module mod)
  (cell-set! MIR-LIFT-N 0)
  (cell-set! MIR-LIFTED-FNS ())
  (let ((new-fns (mir-contify-fns (mir-module-functions mod))))
    (make-mir-module
      (mir-module-id mod)
      (mir-module-kind mod)
      (mir-module-globals mod)
      (append (rev (cell-get MIR-LIFTED-FNS)) new-fns)
      (mir-module-inits mod))))

(define (mir-optimize-module mod)
  (mir-set-external-effects! (nplm-ipo-effects-list))
  (mir-annotate-module-effects
    (mir-escape-module
      (mir-opt-escape-module
        (mir-cp0-module
          (mir-gvn-module
            (mir-types-module
              (mir-loop-module
                (mir-fusion-module
                  (mir-annotate-module-effects
                    (mir-contify-module
                      (mir-cp0-module
                        (mir-ipo-inline-module mod)))))))))))))

; Single-expression MIR optimization entry point for ORGASM / evaluator:
; shares CP0, branch fusion/sinking, dominator type propagation, GVN/CSE,
; beta-reduction, call-with-values fusion, and pure SROA without emitting
; QBE-only %stack-*/%unsafe-* intrinsics or lifting extra top-level functions.
(define (mir-optimize-expr expr allow-global?)
  (let ((saved-stack (cell-get MIR-STACK-OPS-ACTIVE))
        (saved-bare (cell-get MIR-ALLOW-BARE-PRIMS))
        (saved-ipo (cell-get MIR-IPO-INLINE)))
    (dynamic-wind
      (lambda ()
        (cell-set! MIR-ALLOW-BARE-PRIMS (if allow-global? #t #f))
        (cell-set! MIR-IPO-INLINE #f))
      (lambda ()
        (let ((lowered (mir-lower-program "orgasm" (cons expr ()))))
          (cell-set! MIR-STACK-OPS-ACTIVE #f)
          (mir-set-external-effects! (nplm-ipo-effects-list))
          (let* ((opt (mir-cp0-module
                        (mir-escape-module
                          (mir-opt-escape-module
                            (mir-gvn-module
                              (mir-types-module
                                (mir-cp0-module lowered)))))))
                 (core-forms (mir-module-to-core opt)))
            (cond
              ((null? core-forms) expr)
              ((null? (cdr core-forms)) (car core-forms))
              (else (cons 216 core-forms))))))
      (lambda ()
        (cell-set! MIR-STACK-OPS-ACTIVE saved-stack)
        (cell-set! MIR-ALLOW-BARE-PRIMS saved-bare)
        (cell-set! MIR-IPO-INLINE saved-ipo)))))
