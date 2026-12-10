; Structural verifier for NPL-MIR modules (P1.2).
;
; Checks ANF and Join Point invariants:
;   - Every mir-if test is an Atom.
;   - Every mir-jump targets a lexically enclosing mir-let-join with an Atom arg.
;   - Every mir-let RHS is a valid Simple (no nested control flow).
;   - Every mir-prim / mir-call / mir-call-val operand is an Atom.
;   - Every mir-with-mark key and val is an Atom.

(define (mir-verify-fail msg)
  (fatal (string-append "MIR verify error: " msg)))

(define (mir-verify-atom! node ctx)
  (if (mir-atom? node)
      0
      (mir-verify-fail (string-append "expected atom in " ctx))))

(define (mir-verify-atoms! nodes ctx)
  (if (null? nodes)
      0
      (begin
        (mir-verify-atom! (car nodes) ctx)
        (mir-verify-atoms! (cdr nodes) ctx))))

(define (mir-join-in-scope? jid joins)
  (cond
    ((null? joins) #f)
    ((string=? jid (car joins)) #t)
    (else (mir-join-in-scope? jid (cdr joins)))))

(define (mir-verify-simple! s joins)
  (cond
    ((mir-atom? s) 0)
    ((mir-tagged? s MIR-PRIM-TAG)
     (mir-verify-atoms! (mir-prim-args s) "mir-prim"))
    ((mir-tagged? s MIR-LAMBDA-TAG)
     ; A lambda body starts a fresh join-point scope (cannot jump to outer joins).
     (mir-verify-term! (mir-lambda-body s) ()))
    ((mir-tagged? s MIR-SET-TAG)
     (mir-verify-atom! (mir-set-sym s) "mir-set! target")
     (mir-verify-atom! (mir-set-val s) "mir-set! value"))
    ((mir-tagged? s MIR-CALL-VAL-TAG)
     (mir-verify-atom! (mir-call-val-fn s) "mir-call-val fn")
     (mir-verify-atoms! (mir-call-val-args s) "mir-call-val args"))
    (else (mir-verify-fail "invalid mir-simple node"))))

(define (mir-verify-letrec-bindings! bs joins)
  (if (null? bs)
      0
      (begin
        (mir-verify-term! (cdr (car bs)) ())
        (mir-verify-letrec-bindings! (cdr bs) joins))))

(define (mir-verify-term! term joins)
  (cond
    ((mir-tagged? term MIR-RET-TAG)
     (mir-verify-atom! (mir-return-atom term) "mir-return"))
    ((mir-tagged? term MIR-LET-TAG)
     (mir-verify-simple! (mir-let-rhs term) joins)
     (mir-verify-term! (mir-let-body term) joins))
    ((mir-tagged? term MIR-JOIN-TAG)
     (let ((jid (mir-join-id term)))
       (mir-verify-term! (mir-join-jbody term) joins)
       (mir-verify-term! (mir-join-body term) (cons jid joins))))
    ((mir-tagged? term MIR-JUMP-TAG)
     (if (not (mir-join-in-scope? (mir-jump-id term) joins))
         (mir-verify-fail (string-append "jump to out-of-scope join "
                                         (mir-jump-id term))))
     (mir-verify-atom! (mir-jump-arg term) "mir-jump arg"))
    ((mir-tagged? term MIR-IF-TAG)
     (mir-verify-atom! (mir-if-test term) "mir-if test")
     (mir-verify-term! (mir-if-then term) joins)
     (mir-verify-term! (mir-if-else term) joins))
    ((mir-tagged? term MIR-CALL-TAG)
     (mir-verify-atom! (mir-call-fn term) "mir-call fn")
     (mir-verify-atoms! (mir-call-args term) "mir-call args"))
    ((mir-tagged? term MIR-LETREC-TAG)
     (mir-verify-letrec-bindings! (mir-letrec-bindings term) joins)
     (mir-verify-term! (mir-letrec-body term) joins))
    ((mir-tagged? term MIR-MARK-TAG)
     (mir-verify-atom! (mir-mark-key term) "mir-with-mark key")
     (mir-verify-atom! (mir-mark-val term) "mir-with-mark val")
     (mir-verify-term! (mir-mark-body term) joins))
    ((mir-tagged? term MIR-SEQ-TAG)
     (mir-verify-simple! (mir-seq-simple term) joins)
     (mir-verify-term! (mir-seq-next term) joins))
    (else (mir-verify-fail "invalid mir-term node"))))

(define (mir-verify-fns! fns)
  (if (null? fns)
      0
      (begin
        (mir-verify-term! (mir-fn-body (car fns)) ())
        (mir-verify-fns! (cdr fns)))))

(define (mir-verify-inits! inits)
  (if (null? inits)
      0
      (let ((item (car inits)))
        (cond
          ((mir-tagged? item MIR-INIT-GLOBAL-TAG)
           (mir-verify-term! (car (cdr (cdr item))) ()))
          ((mir-tagged? item MIR-INIT-EXPR-TAG)
           (mir-verify-term! (car (cdr item)) ()))
          (else (mir-verify-fail "invalid mir-init item")))
        (mir-verify-inits! (cdr inits)))))

(define (mir-verify-module! mod)
  (if (not (mir-tagged? mod MIR-MOD-TAG))
      (mir-verify-fail "expected mir-module"))
  (mir-verify-fns! (mir-module-functions mod))
  (mir-verify-inits! (mir-module-inits mod))
  mod)
