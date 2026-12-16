; NPL-MIR (Mid-tier Intermediate Representation) core data model (P1.2).
;
; Tag space 300..314 is disjoint from Core AST tags (100..230).
;
; Module layer:
;   (300 id kind globals functions inits)
;   mir-global: (name vis)
;   mir-fn:     (name params vis effects body-term)
;   mir-init:   (314 name term)  -- global initializer
;             | (315 term)       -- top-level effect expression
;
; Terms (explicit control flow):
;   (301 atom)                         mir-return
;   (302 var-name simple body-term)    mir-let
;   (303 join-id param jbody body)     mir-let-join
;   (304 join-id arg-atom)             mir-jump
;   (305 test-atom then-term else-term) mir-if
;   (306 fn-atom arg-atoms)            mir-call (tail position)
;   (307 kind bindings body-term)      mir-letrec (kind = 221 | 222)
;   (308 key-atom val-atom body-term)  mir-with-mark
;   (309 simple next-term)             mir-seq
;
; Simple expressions (RHS of mir-let / mir-seq):
;   Any Core atom (number, (), 100, 101, 102, 104, 108, 109, 110, 204, 205)
;   (310 op-name arg-atoms)            mir-prim
;   (311 params body-term)             mir-lambda
;   (312 sym-atom val-atom)            mir-set!
;   (313 fn-atom arg-atoms)            mir-call-val (non-tail call)

(define MIR-MOD-TAG 300)
(define MIR-RET-TAG 301)
(define MIR-LET-TAG 302)
(define MIR-JOIN-TAG 303)
(define MIR-JUMP-TAG 304)
(define MIR-IF-TAG 305)
(define MIR-CALL-TAG 306)
(define MIR-LETREC-TAG 307)
(define MIR-MARK-TAG 308)
(define MIR-SEQ-TAG 309)
(define MIR-PRIM-TAG 310)
(define MIR-LAMBDA-TAG 311)
(define MIR-SET-TAG 312)
(define MIR-CALL-VAL-TAG 313)
(define MIR-INIT-GLOBAL-TAG 314)
(define MIR-INIT-EXPR-TAG 315)

; Effect bitmask flags.
(define MIR-EFF-PURE 0)
(define MIR-EFF-ALLOC 1)
(define MIR-EFF-READ 2)
(define MIR-EFF-WRITE 4)
(define MIR-EFF-RAISES 8)
(define MIR-EFF-CONT 16)
(define MIR-EFF-MARKS 32)
(define MIR-EFF-BLOCKS 64)
(define MIR-EFF-SAFEPOINT 128)

(define (mir-tagged? node tag)
  (if (pair-shape? node)
      (if (number? (car node)) (= (car node) tag) #f)
      #f))

; ---- Atom predicates ----

(define (mir-atom? node)
  (cond
    ((number? node) #t)
    ((null? node) #t)
    ((pair-shape? node)
     (if (number? (car node))
         (let ((t (car node)))
           (cond
             ((= t 100) #t)
             ((= t 101) #t)
             ((= t 102) #t)
             ((= t 103) #t)
             ((= t 104) #t)
             ((= t 108) #t)
             ((= t 109) #t)
             ((= t 110) #t)
             ((= t 204) #t)
             ((= t 205) #t)
             (else #f)))
         #f))
    (else #f)))

(define (mir-const-false? atom)
  (mir-tagged? atom 109))

(define (mir-const-truthy? atom)
  (cond
    ((number? atom) #t)
    ((null? atom) #t)
    ((mir-tagged? atom 101) #t)
    ((mir-tagged? atom 102) #t)
    ((mir-tagged? atom 103) #t)
    ((mir-tagged? atom 104) #t)
    ((mir-tagged? atom 108) #t)
    ((mir-tagged? atom 205) #t)
    (else #f)))

; ---- Constructors & accessors ----

(define (make-mir-module id kind globals functions inits)
  (cons MIR-MOD-TAG
    (cons id (cons kind (cons globals (cons functions (cons inits ())))))))

(define (mir-module-id mod) (car (cdr mod)))
(define (mir-module-kind mod) (car (cdr (cdr mod))))
(define (mir-module-globals mod) (car (cdr (cdr (cdr mod)))))
(define (mir-module-functions mod) (car (cdr (cdr (cdr (cdr mod))))))
(define (mir-module-inits mod) (car (cdr (cdr (cdr (cdr (cdr mod)))))))

(define (make-mir-fn name params vis effects body)
  (cons name (cons params (cons vis (cons effects (cons body ()))))))

(define (mir-fn-name fn) (car fn))
(define (mir-fn-params fn) (car (cdr fn)))
(define (mir-fn-vis fn) (car (cdr (cdr fn))))
(define (mir-fn-effects fn) (car (cdr (cdr (cdr fn)))))
(define (mir-fn-body fn) (car (cdr (cdr (cdr (cdr fn))))))

(define (make-mir-init-global name term)
  (cons MIR-INIT-GLOBAL-TAG (cons name (cons term ()))))
(define (make-mir-init-expr term)
  (cons MIR-INIT-EXPR-TAG (cons term ())))

(define (mir-return atom) (cons MIR-RET-TAG (cons atom ())))
(define (mir-return-atom t) (car (cdr t)))

(define (mir-let var simple body)
  (cons MIR-LET-TAG (cons var (cons simple (cons body ())))))
(define (mir-let-var t) (car (cdr t)))
(define (mir-let-rhs t) (car (cdr (cdr t))))
(define (mir-let-body t) (car (cdr (cdr (cdr t)))))

(define (mir-let-join jid param jbody body)
  (cons MIR-JOIN-TAG (cons jid (cons param (cons jbody (cons body ()))))))
(define (mir-join-id t) (car (cdr t)))
(define (mir-join-param t) (car (cdr (cdr t))))
(define (mir-join-jbody t) (car (cdr (cdr (cdr t)))))
(define (mir-join-body t) (car (cdr (cdr (cdr (cdr t))))))

(define (mir-jump jid arg)
  (cons MIR-JUMP-TAG (cons jid (cons arg ()))))
(define (mir-jump-id t) (car (cdr t)))
(define (mir-jump-arg t) (car (cdr (cdr t))))

(define (mir-if test then-term else-term)
  (cons MIR-IF-TAG (cons test (cons then-term (cons else-term ())))))
(define (mir-if-test t) (car (cdr t)))
(define (mir-if-then t) (car (cdr (cdr t))))
(define (mir-if-else t) (car (cdr (cdr (cdr t)))))

(define (mir-call fn args)
  (cons MIR-CALL-TAG (cons fn (cons args ()))))
(define (mir-call-fn t) (car (cdr t)))
(define (mir-call-args t) (car (cdr (cdr t))))

(define (mir-letrec kind bindings body)
  (cons MIR-LETREC-TAG (cons kind (cons bindings (cons body ())))))
(define (mir-letrec-kind t) (car (cdr t)))
(define (mir-letrec-bindings t) (car (cdr (cdr t))))
(define (mir-letrec-body t) (car (cdr (cdr (cdr t)))))

(define (mir-with-mark key val body)
  (cons MIR-MARK-TAG (cons key (cons val (cons body ())))))
(define (mir-mark-key t) (car (cdr t)))
(define (mir-mark-val t) (car (cdr (cdr t))))
(define (mir-mark-body t) (car (cdr (cdr (cdr t)))))

(define (mir-seq simple next)
  (cons MIR-SEQ-TAG (cons simple (cons next ()))))
(define (mir-seq-simple t) (car (cdr t)))
(define (mir-seq-next t) (car (cdr (cdr t))))

(define (mir-prim op args)
  (cons MIR-PRIM-TAG (cons op (cons args ()))))
(define (mir-prim-op s) (car (cdr s)))
(define (mir-prim-args s) (car (cdr (cdr s))))

(define (mir-lambda params body)
  (cons MIR-LAMBDA-TAG (cons params (cons body ()))))
(define (mir-lambda-params s) (car (cdr s)))
(define (mir-lambda-body s) (car (cdr (cdr s))))

(define (mir-set sym val)
  (cons MIR-SET-TAG (cons sym (cons val ()))))
(define (mir-set-sym s) (car (cdr s)))
(define (mir-set-val s) (car (cdr (cdr s))))

(define (mir-call-val fn args)
  (cons MIR-CALL-VAL-TAG (cons fn (cons args ()))))
(define (mir-call-val-fn s) (car (cdr s)))
(define (mir-call-val-args s) (car (cdr (cdr s))))

(define (mir-simple? node)
  (cond
    ((mir-atom? node) #t)
    ((mir-tagged? node MIR-PRIM-TAG) #t)
    ((mir-tagged? node MIR-LAMBDA-TAG) #t)
    ((mir-tagged? node MIR-SET-TAG) #t)
    ((mir-tagged? node MIR-CALL-VAL-TAG) #t)
    (else #f)))
