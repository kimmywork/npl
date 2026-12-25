; Compile-time escape analysis, stack allocation, and last-use release (MIR).
;
; Layered hybrid memory management for Scheme:
;   1. Escape analysis classifies local `cons`, small fixed-size `vector`
;      (<= 8 elements), and small fixed-size `npl_make_record` (<= 8 fields)
;      bindings as either escaping (heap/GC) or non-escaping (stack-allocated).
;   2. A binding is eligible for stack allocation only when:
;        - It never escapes via return, join jump, closure capture, mutation
;          (set!/set-car!/set-cdr!/vector-set!/npl_record_set), or general
;          function/primitive calls.
;        - Every read-only observer of it keeps the operand out of the error
;          object it can build (see mir-escape-safe-observer?): a wrong-type
;          rejection stores the rejected operand in a heap R7RS error record
;          that outlives the frame, so an observer whose failure path retains
;          its operand forces heap allocation.
;        - Its live range crosses no non-tail call (`mir-call-val`) and no
;          continuation-mark frame (`mir-with-mark`), guaranteeing soundness
;          across both direct-safe and CPS functions, first-class `call/cc`,
;          and R7RS proper tail recursion (hoisted stack slots reuse O(1)
;          space across tail loops).
;   3. Gojo-style last-use release inserts `%stack-free` immediately after the
;      final use along every control-flow path, clearing child NplVal slots to
;      nil so dead heap references are released before subsequent allocations
;      or GC safepoints.

(define (mir-escape-var-atom? var atom)
  (if (mir-tagged? atom 100)
      (string=? var (cdr atom))
      #f))

(define (mir-escape-var-in-atoms? var atoms)
  (if (null? atoms)
      #f
      (if (mir-escape-var-atom? var (car atoms))
          #t
          (mir-escape-var-in-atoms? var (cdr atoms)))))

; Shapes of the aggregates this pass owns. The shape decides which observers
; can reject the operand at all: a `%stack-cons` result is always a pair and a
; `%stack-vector` result always a BOX_VECTOR, so their container checks cannot
; fail; a `%stack-record` result still needs a matching type argument.
(define MIR-STACK-SHAPE-PAIR 0)
(define MIR-STACK-SHAPE-VECTOR 1)
(define MIR-STACK-SHAPE-RECORD 2)

; Predicates and comparisons never build an error object, so they cannot
; publish a frame address however the operand classifies.
(define (mir-escape-predicate-observer? op)
  (cond
    ((string=? op "pair?") #t)
    ((string=? op "null?") #t)
    ((string=? op "vector?") #t)
    ((string=? op "npl_record_p") #t)
    ((string=? op "eq?") #t)
    ((string=? op "eqv?") #t)
    ((string=? op "equal?") #t)
    ((string=? op "boolean?") #t)
    ((string=? op "not") #t)
    ((string=? op "%fx<") #t)
    ((string=? op "%fx<=") #t)
    ((string=? op "%fx=") #t)
    ((string=? op "%fx>") #t)
    ((string=? op "%fx>=") #t)
    (else #f)))

; `var` in any operand after the first one: `(cdr args)` of a primitive whose
; first operand is the container.
(define (mir-escape-var-in-rest-atoms? var atoms)
  (if (null? atoms)
      #f
      (if (mir-escape-var-atom? var (car atoms))
          #t
          (mir-escape-var-in-rest-atoms? var (cdr atoms)))))

; Read-only observers that neither retain nor mutate their arguments, never
; invoke user code, and never capture continuations -- on the success path
; *and* on every failure path. A rejected operand is stored in the irritants
; of a heap R7RS error object (runtime/value.c npl_*_status) that the handler
; reads after the allocating frame is gone, so an observer that retains an
; operand keeps that operand on the heap:
;   - car/cdr retain the operand only when it is not a pair; the allocator
;     knows the shape, so a `%stack-cons` result always passes.
;   - vector-length likewise, and vector-ref retains the container only on a
;     wrong type, but always retains an invalid index: an eligible vector may
;     be observed only in the container position.
;   - npl_record_ref retains the record unless the type argument provably
;     matches, which this pass does not track, so it is never safe.
(define (mir-escape-safe-observer? shape op args var)
  (cond
    ((mir-escape-predicate-observer? op) #t)
    ((string=? op "car") (= shape MIR-STACK-SHAPE-PAIR))
    ((string=? op "%unsafe-car") (= shape MIR-STACK-SHAPE-PAIR))
    ((string=? op "cdr") (= shape MIR-STACK-SHAPE-PAIR))
    ((string=? op "%unsafe-cdr") (= shape MIR-STACK-SHAPE-PAIR))
    ((string=? op "vector-length") (= shape MIR-STACK-SHAPE-VECTOR))
    ((string=? op "%unsafe-vector-length") (= shape MIR-STACK-SHAPE-VECTOR))
    ((string=? op "vector-ref")
     (if (= shape MIR-STACK-SHAPE-VECTOR)
         (not (mir-escape-var-in-rest-atoms? var (cdr args)))
         #f))
    ((string=? op "%unsafe-vector-ref")
     (if (= shape MIR-STACK-SHAPE-VECTOR)
         (not (mir-escape-var-in-rest-atoms? var (cdr args)))
         #f))
    (else #f)))

; Check whether `var` is referenced anywhere in `simple` (respecting shadowing).
(define (mir-escape-used-in-simple? var s)
  (cond
    ((mir-atom? s) (mir-escape-var-atom? var s))
    ((mir-tagged? s MIR-PRIM-TAG)
     (mir-escape-var-in-atoms? var (mir-prim-args s)))
    ((mir-tagged? s MIR-LAMBDA-TAG)
     (if (mir-param-has? var (mir-lambda-params s))
         #f
         (mir-escape-used-in-term? var (mir-lambda-body s))))
    ((mir-tagged? s MIR-SET-TAG)
     (if (mir-escape-var-atom? var (mir-set-sym s))
         #t
         (mir-escape-var-atom? var (mir-set-val s))))
    ((mir-tagged? s MIR-CALL-VAL-TAG)
     (if (mir-escape-var-atom? var (mir-call-val-fn s))
         #t
         (mir-escape-var-in-atoms? var (mir-call-val-args s))))
    (else #f)))

(define (mir-escape-used-in-bindings? var bs)
  (if (null? bs)
      #f
      (if (mir-escape-used-in-term? var (cdr (car bs)))
          #t
          (mir-escape-used-in-bindings? var (cdr bs)))))

(define (mir-escape-used-in-term? var term)
  (cond
    ((mir-tagged? term MIR-RET-TAG)
     (mir-escape-var-atom? var (mir-return-atom term)))
    ((mir-tagged? term MIR-LET-TAG)
     (if (mir-escape-used-in-simple? var (mir-let-rhs term))
         #t
         (if (string=? var (mir-let-var term))
             #f
             (mir-escape-used-in-term? var (mir-let-body term)))))
    ((mir-tagged? term MIR-JOIN-TAG)
     (if (if (string=? var (mir-join-param term))
             #f
             (mir-escape-used-in-term? var (mir-join-jbody term)))
         #t
         (mir-escape-used-in-term? var (mir-join-body term))))
    ((mir-tagged? term MIR-JUMP-TAG)
     (mir-escape-var-atom? var (mir-jump-arg term)))
    ((mir-tagged? term MIR-IF-TAG)
     (if (mir-escape-var-atom? var (mir-if-test term))
         #t
         (if (mir-escape-used-in-term? var (mir-if-then term))
             #t
             (mir-escape-used-in-term? var (mir-if-else term)))))
    ((mir-tagged? term MIR-CALL-TAG)
     (if (mir-escape-var-atom? var (mir-call-fn term))
         #t
         (mir-escape-var-in-atoms? var (mir-call-args term))))
    ((mir-tagged? term MIR-LETREC-TAG)
     (if (assoc-string? var (mir-letrec-bindings term))
         #f
         (if (mir-escape-used-in-bindings? var (mir-letrec-bindings term))
             #t
             (mir-escape-used-in-term? var (mir-letrec-body term)))))
    ((mir-tagged? term MIR-MARK-TAG)
     (if (mir-escape-var-atom? var (mir-mark-key term))
         #t
         (if (mir-escape-var-atom? var (mir-mark-val term))
             #t
             (mir-escape-used-in-term? var (mir-mark-body term)))))
    ((mir-tagged? term MIR-SEQ-TAG)
     (if (mir-escape-used-in-simple? var (mir-seq-simple term))
         #t
         (mir-escape-used-in-term? var (mir-seq-next term))))
    (else #f)))

; Does `simple` let `var` escape (or forbid stack allocation while `var` is live)?
; Note: if `s` is a `mir-call-val`, `var` must NOT be live after it (checked by
; the caller) and must NOT be passed into it.
(define (mir-escape-simple-escapes? shape var s live-after)
  (cond
    ((mir-atom? s)
     ; Aliasing `(let ((y var)) ...)` would require alias tracking; treat as escape.
     (mir-escape-var-atom? var s))
    ((mir-tagged? s MIR-PRIM-TAG)
     (let ((args (mir-prim-args s)))
       (if (mir-escape-var-in-atoms? var args)
           (not (mir-escape-safe-observer? shape (mir-prim-op s) args var))
           #f)))
    ((mir-tagged? s MIR-LAMBDA-TAG)
     ; Captured by a closure -> escapes.
     (mir-escape-used-in-simple? var s))
    ((mir-tagged? s MIR-SET-TAG)
     ; Assigned to a cell/global or mutated -> escapes.
     (mir-escape-used-in-simple? var s))
    ((mir-tagged? s MIR-CALL-VAL-TAG)
     ; Non-tail call: escapes if passed in OR if `var` stays live across the call
     ; (CPS trampoline return pops the C stack frame; call may also capture k).
     (if live-after
         #t
         (mir-escape-used-in-simple? var s)))
    (else #t)))

; Returns #t if `var` may escape or cross an unsafe boundary in `term`.
(define (mir-escape-term-escapes? shape var term)
  (cond
    ((mir-tagged? term MIR-RET-TAG)
     (mir-escape-var-atom? var (mir-return-atom term)))
    ((mir-tagged? term MIR-LET-TAG)
     (let ((lvar (mir-let-var term))
           (rhs (mir-let-rhs term))
           (body (mir-let-body term)))
       (let ((shadowed (string=? var lvar)))
         (let ((live-after
                 (if shadowed #f (mir-escape-used-in-term? var body))))
           (if (if (not live-after) (mir-escape-var-atom? var rhs) #f)
               ; Single-use ANF alias `(let ((lvar var)) body)`: transfer ownership to lvar.
               (if (mir-escape-used-in-term? lvar body)
                   (mir-escape-term-escapes? shape lvar body)
                   #f)
               (if (mir-escape-simple-escapes? shape var rhs live-after)
                   #t
                   (if live-after
                       (mir-escape-term-escapes? shape var body)
                       #f)))))))
    ((mir-tagged? term MIR-JOIN-TAG)
     ; Conservative: if `var` is referenced in `jbody`, treat as escaping so
     ; last-use free placement across join targets stays simple and sound.
     (let ((used-in-jbody
             (if (string=? var (mir-join-param term))
                 #f
                 (mir-escape-used-in-term? var (mir-join-jbody term)))))
       (if used-in-jbody
           #t
           (mir-escape-term-escapes? shape var (mir-join-body term)))))
    ((mir-tagged? term MIR-JUMP-TAG)
     (mir-escape-var-atom? var (mir-jump-arg term)))
    ((mir-tagged? term MIR-IF-TAG)
     (if (mir-escape-term-escapes? shape var (mir-if-then term))
         #t
         (mir-escape-term-escapes? shape var (mir-if-else term))))
    ((mir-tagged? term MIR-CALL-TAG)
     (if (mir-escape-var-atom? var (mir-call-fn term))
         #t
         (mir-escape-var-in-atoms? var (mir-call-args term))))
    ((mir-tagged? term MIR-LETREC-TAG)
     (if (assoc-string? var (mir-letrec-bindings term))
         #f
         (if (mir-escape-used-in-bindings? var (mir-letrec-bindings term))
             #t
             (if (mir-escape-used-in-term? var (mir-letrec-body term))
                 #t
                 #f))))
    ((mir-tagged? term MIR-MARK-TAG)
     ; Crossing a continuation-mark frame is treated conservatively as escaping.
     (mir-escape-used-in-term? var term))
    ((mir-tagged? term MIR-SEQ-TAG)
     (let ((live-after (mir-escape-used-in-term? var (mir-seq-next term))))
       (if (mir-escape-simple-escapes? shape var (mir-seq-simple term) live-after)
           #t
           (if live-after
               (mir-escape-term-escapes? shape var (mir-seq-next term))
               #f))))
    (else #t)))

; ---- Last-use `%stack-free` insertion ----

(define (mir-make-stack-free var kind count)
  (mir-prim "%stack-free"
    (cons (cons 100 var) (cons kind (cons count ())))))

; Insert `(mir-seq (%stack-free var kind count) ...)` immediately after the
; final use of `var` along every control-flow path in `term`.
; Precondition: `var` does not escape in `term`.
(define (mir-insert-last-use-free var kind count term)
  (if (not (mir-escape-used-in-term? var term))
      (mir-seq (mir-make-stack-free var kind count) term)
      (cond
        ((mir-tagged? term MIR-LET-TAG)
         (let ((lvar (mir-let-var term))
               (rhs (mir-let-rhs term))
               (body (mir-let-body term)))
           (let ((live-after
                   (if (string=? var lvar)
                       #f
                       (mir-escape-used-in-term? var body))))
             (if (if (not live-after) (mir-escape-var-atom? var rhs) #f)
                 (mir-let lvar rhs
                   (mir-insert-last-use-free lvar kind count body))
                 (if live-after
                     (mir-let lvar rhs
                       (mir-insert-last-use-free var kind count body))
                     (mir-let lvar rhs
                       (mir-seq (mir-make-stack-free var kind count) body)))))))
        ((mir-tagged? term MIR-SEQ-TAG)
         (let ((s (mir-seq-simple term))
               (next (mir-seq-next term)))
           (if (mir-escape-used-in-term? var next)
               (mir-seq s (mir-insert-last-use-free var kind count next))
               (mir-seq s
                 (mir-seq (mir-make-stack-free var kind count) next)))))
        ((mir-tagged? term MIR-IF-TAG)
         (mir-if (mir-if-test term)
           (mir-insert-last-use-free var kind count (mir-if-then term))
           (mir-insert-last-use-free var kind count (mir-if-else term))))
        ((mir-tagged? term MIR-JOIN-TAG)
         (mir-let-join (mir-join-id term) (mir-join-param term)
           (mir-join-jbody term)
           (mir-insert-last-use-free var kind count (mir-join-body term))))
        (else term))))

; ---- Allocation candidate recognition ----
; Returns `(new-op shape kind count)` or #f.
;   shape = MIR-STACK-SHAPE-PAIR / -VECTOR / -RECORD (observer safety)
;   kind  = 0: NplPair (count = 2)
;           1: NplVector / BOX_RECORD (count = number of elements/fields)
(define (mir-stack-alloc-candidate rhs)
  (if (mir-tagged? rhs MIR-PRIM-TAG)
      (let ((op (mir-prim-op rhs))
            (args (mir-prim-args rhs)))
        (let ((n (length args)))
          (cond
            ((if (string=? op "cons") (= n 2) #f)
             (cons "%stack-cons"
               (cons MIR-STACK-SHAPE-PAIR (cons 0 (cons 2 ())))))
            ((if (string=? op "vector") (<= n 8) #f)
             (cons "%stack-vector"
               (cons MIR-STACK-SHAPE-VECTOR (cons 1 (cons n ())))))
            ((if (string=? op "npl_make_record")
                 (if (>= n 1) (<= n 8) #f)
                 #f)
             (cons "%stack-record"
               (cons MIR-STACK-SHAPE-RECORD (cons 1 (cons n ())))))
            (else #f))))
      #f))

; ---- SROA for non-escaping immutable cons & small vector ----

(define (mir-sroa-atom-names atoms acc)
  (if (null? atoms)
      acc
      (let ((a (car atoms)))
        (mir-sroa-atom-names (cdr atoms)
          (if (mir-tagged? a 100) (cons (cdr a) acc) acc)))))

(define (mir-sroa-any-mutated? names term)
  (if (null? names)
      #f
      (if (mir-var-set-in-term? (car names) term)
          #t
          (mir-sroa-any-mutated? (cdr names) term))))

(define (mir-sroa-pair-simple-ok? var s)
  (cond
    ((mir-atom? s) (not (mir-escape-var-atom? var s)))
    ((mir-tagged? s MIR-PRIM-TAG)
     (let ((op (mir-prim-op s))
           (args (mir-prim-args s)))
       (if (not (mir-escape-var-in-atoms? var args))
           #t
           (if (if (pair? args) (null? (cdr args)) #f)
               (cond
                 ((string=? op "car") #t)
                 ((string=? op "%unsafe-car") #t)
                 ((string=? op "cdr") #t)
                 ((string=? op "%unsafe-cdr") #t)
                 ((string=? op "pair?") #t)
                 ((string=? op "null?") #t)
                 (else #f))
               #f))))
    ((mir-tagged? s MIR-LAMBDA-TAG)
     (not (mir-escape-used-in-simple? var s)))
    ((mir-tagged? s MIR-SET-TAG)
     (not (mir-escape-used-in-simple? var s)))
    ((mir-tagged? s MIR-CALL-VAL-TAG)
     (not (mir-escape-used-in-simple? var s)))
    (else #f)))

(define (mir-sroa-pair-ok? var blocked term)
  (cond
    ((mir-tagged? term MIR-RET-TAG)
     (not (mir-escape-var-atom? var (mir-return-atom term))))
    ((mir-tagged? term MIR-JUMP-TAG)
     (not (mir-escape-var-atom? var (mir-jump-arg term))))
    ((mir-tagged? term MIR-LET-TAG)
     (let ((lvar (mir-let-var term))
           (rhs (mir-let-rhs term))
           (body (mir-let-body term)))
       (if (not (mir-sroa-pair-simple-ok? var rhs))
           #f
           (if (string=? var lvar)
               #t
               (if (if (string-member? lvar blocked)
                       (mir-escape-used-in-term? var body)
                       #f)
                   #f
                   (mir-sroa-pair-ok? var blocked body))))))
    ((mir-tagged? term MIR-JOIN-TAG)
     (let ((param (mir-join-param term))
           (jbody (mir-join-jbody term))
           (body (mir-join-body term)))
       (if (if (not (string=? var param))
               (if (string-member? param blocked)
                   (mir-escape-used-in-term? var jbody)
                   (not (mir-sroa-pair-ok? var blocked jbody)))
               #f)
           #f
           (mir-sroa-pair-ok? var blocked body))))
    ((mir-tagged? term MIR-IF-TAG)
     (if (mir-escape-var-atom? var (mir-if-test term))
         #f
         (if (mir-sroa-pair-ok? var blocked (mir-if-then term))
             (mir-sroa-pair-ok? var blocked (mir-if-else term))
             #f)))
    ((mir-tagged? term MIR-CALL-TAG)
     (if (mir-escape-var-atom? var (mir-call-fn term))
         #f
         (not (mir-escape-var-in-atoms? var (mir-call-args term)))))
    ((mir-tagged? term MIR-LETREC-TAG)
     (if (assoc-string? var (mir-letrec-bindings term))
         #t
         (not (mir-escape-used-in-term? var term))))
    ((mir-tagged? term MIR-MARK-TAG)
     (if (if (mir-escape-var-atom? var (mir-mark-key term))
             #t
             (mir-escape-var-atom? var (mir-mark-val term)))
         #f
         (mir-sroa-pair-ok? var blocked (mir-mark-body term))))
    ((mir-tagged? term MIR-SEQ-TAG)
     (if (mir-sroa-pair-simple-ok? var (mir-seq-simple term))
         (mir-sroa-pair-ok? var blocked (mir-seq-next term))
         #f))
    (else #f)))

(define (mir-sroa-pair-rewrite-simple var a d s)
  (if (mir-tagged? s MIR-PRIM-TAG)
      (let ((op (mir-prim-op s))
            (args (mir-prim-args s)))
        (if (if (pair? args)
                (if (null? (cdr args)) (mir-escape-var-atom? var (car args)) #f)
                #f)
            (cond
              ((if (string=? op "car") #t (string=? op "%unsafe-car")) a)
              ((if (string=? op "cdr") #t (string=? op "%unsafe-cdr")) d)
              ((string=? op "pair?") (cons 108 ()))
              ((string=? op "null?") (cons 109 ()))
              (else s))
            s))
      s))

(define (mir-sroa-pair-rewrite-term var a d term)
  (cond
    ((mir-tagged? term MIR-LET-TAG)
     (let ((lvar (mir-let-var term))
           (rhs (mir-sroa-pair-rewrite-simple var a d (mir-let-rhs term)))
           (body (mir-let-body term)))
       (mir-let lvar rhs
         (if (string=? var lvar)
             body
             (mir-sroa-pair-rewrite-term var a d body)))))
    ((mir-tagged? term MIR-JOIN-TAG)
     (let ((param (mir-join-param term)))
       (mir-let-join (mir-join-id term) param
         (if (string=? var param)
             (mir-join-jbody term)
             (mir-sroa-pair-rewrite-term var a d (mir-join-jbody term)))
         (mir-sroa-pair-rewrite-term var a d (mir-join-body term)))))
    ((mir-tagged? term MIR-IF-TAG)
     (mir-if (mir-if-test term)
       (mir-sroa-pair-rewrite-term var a d (mir-if-then term))
       (mir-sroa-pair-rewrite-term var a d (mir-if-else term))))
    ((mir-tagged? term MIR-MARK-TAG)
     (mir-with-mark (mir-mark-key term) (mir-mark-val term)
       (mir-sroa-pair-rewrite-term var a d (mir-mark-body term))))
    ((mir-tagged? term MIR-SEQ-TAG)
     (mir-seq (mir-sroa-pair-rewrite-simple var a d (mir-seq-simple term))
       (mir-sroa-pair-rewrite-term var a d (mir-seq-next term))))
    (else term)))

(define (mir-sroa-nth xs n)
  (if (= n 0) (car xs) (mir-sroa-nth (cdr xs) (- n 1))))

(define (mir-sroa-vec-simple-ok? var n s)
  (cond
    ((mir-atom? s) (not (mir-escape-var-atom? var s)))
    ((mir-tagged? s MIR-PRIM-TAG)
     (let ((op (mir-prim-op s))
           (args (mir-prim-args s)))
       (if (not (mir-escape-var-in-atoms? var args))
           #t
           (cond
             ((if (pair? args) (null? (cdr args)) #f)
              (cond
                ((string=? op "vector-length") #t)
                ((string=? op "%unsafe-vector-length") #t)
                ((string=? op "vector?") #t)
                (else #f)))
             ((if (string=? op "vector-ref")
                  (if (pair? args)
                      (if (pair? (cdr args)) (null? (cdr (cdr args))) #f)
                      #f)
                  #f)
              (let ((v (car args))
                    (idx (car (cdr args))))
                (if (mir-escape-var-atom? var v)
                    (if (if (number? idx) (if (npl_integer_p idx) (not (npl_inexact_p idx)) #f) #f)
                        (if (>= idx 0) (< idx n) #f)
                        #f)
                    #f)))
             (else #f)))))
    ((mir-tagged? s MIR-LAMBDA-TAG)
     (not (mir-escape-used-in-simple? var s)))
    ((mir-tagged? s MIR-SET-TAG)
     (not (mir-escape-used-in-simple? var s)))
    ((mir-tagged? s MIR-CALL-VAL-TAG)
     (not (mir-escape-used-in-simple? var s)))
    (else #f)))

(define (mir-sroa-vec-ok? var n blocked term)
  (cond
    ((mir-tagged? term MIR-RET-TAG)
     (not (mir-escape-var-atom? var (mir-return-atom term))))
    ((mir-tagged? term MIR-JUMP-TAG)
     (not (mir-escape-var-atom? var (mir-jump-arg term))))
    ((mir-tagged? term MIR-LET-TAG)
     (let ((lvar (mir-let-var term))
           (rhs (mir-let-rhs term))
           (body (mir-let-body term)))
       (if (not (mir-sroa-vec-simple-ok? var n rhs))
           #f
           (if (string=? var lvar)
               #t
               (if (if (string-member? lvar blocked)
                       (mir-escape-used-in-term? var body)
                       #f)
                   #f
                   (mir-sroa-vec-ok? var n blocked body))))))
    ((mir-tagged? term MIR-JOIN-TAG)
     (let ((param (mir-join-param term))
           (jbody (mir-join-jbody term))
           (body (mir-join-body term)))
       (if (if (not (string=? var param))
               (if (string-member? param blocked)
                   (mir-escape-used-in-term? var jbody)
                   (not (mir-sroa-vec-ok? var n blocked jbody)))
               #f)
           #f
           (mir-sroa-vec-ok? var n blocked body))))
    ((mir-tagged? term MIR-IF-TAG)
     (if (mir-escape-var-atom? var (mir-if-test term))
         #f
         (if (mir-sroa-vec-ok? var n blocked (mir-if-then term))
             (mir-sroa-vec-ok? var n blocked (mir-if-else term))
             #f)))
    ((mir-tagged? term MIR-CALL-TAG)
     (if (mir-escape-var-atom? var (mir-call-fn term))
         #f
         (not (mir-escape-var-in-atoms? var (mir-call-args term)))))
    ((mir-tagged? term MIR-LETREC-TAG)
     (if (assoc-string? var (mir-letrec-bindings term))
         #t
         (not (mir-escape-used-in-term? var term))))
    ((mir-tagged? term MIR-MARK-TAG)
     (if (if (mir-escape-var-atom? var (mir-mark-key term))
             #t
             (mir-escape-var-atom? var (mir-mark-val term)))
         #f
         (mir-sroa-vec-ok? var n blocked (mir-mark-body term))))
    ((mir-tagged? term MIR-SEQ-TAG)
     (if (mir-sroa-vec-simple-ok? var n (mir-seq-simple term))
         (mir-sroa-vec-ok? var n blocked (mir-seq-next term))
         #f))
    (else #f)))

(define (mir-sroa-vec-rewrite-simple var elems n s)
  (if (mir-tagged? s MIR-PRIM-TAG)
      (let ((op (mir-prim-op s))
            (args (mir-prim-args s)))
        (cond
          ((if (pair? args)
               (if (null? (cdr args)) (mir-escape-var-atom? var (car args)) #f)
               #f)
           (cond
             ((if (string=? op "vector-length") #t (string=? op "%unsafe-vector-length")) n)
             ((string=? op "vector?") (cons 108 ()))
             (else s)))
          ((if (string=? op "vector-ref")
               (if (pair? args) (mir-escape-var-atom? var (car args)) #f)
               #f)
           (mir-sroa-nth elems (car (cdr args))))
          (else s)))
      s))

(define (mir-sroa-vec-rewrite-term var elems n term)
  (cond
    ((mir-tagged? term MIR-LET-TAG)
     (let ((lvar (mir-let-var term))
           (rhs (mir-sroa-vec-rewrite-simple var elems n (mir-let-rhs term)))
           (body (mir-let-body term)))
       (mir-let lvar rhs
         (if (string=? var lvar)
             body
             (mir-sroa-vec-rewrite-term var elems n body)))))
    ((mir-tagged? term MIR-JOIN-TAG)
     (let ((param (mir-join-param term)))
       (mir-let-join (mir-join-id term) param
         (if (string=? var param)
             (mir-join-jbody term)
             (mir-sroa-vec-rewrite-term var elems n (mir-join-jbody term)))
         (mir-sroa-vec-rewrite-term var elems n (mir-join-body term)))))
    ((mir-tagged? term MIR-IF-TAG)
     (mir-if (mir-if-test term)
       (mir-sroa-vec-rewrite-term var elems n (mir-if-then term))
       (mir-sroa-vec-rewrite-term var elems n (mir-if-else term))))
    ((mir-tagged? term MIR-MARK-TAG)
     (mir-with-mark (mir-mark-key term) (mir-mark-val term)
       (mir-sroa-vec-rewrite-term var elems n (mir-mark-body term))))
    ((mir-tagged? term MIR-SEQ-TAG)
     (mir-seq (mir-sroa-vec-rewrite-simple var elems n (mir-seq-simple term))
       (mir-sroa-vec-rewrite-term var elems n (mir-seq-next term))))
    (else term)))

(define (mir-try-sroa-direct var rhs body)
  (if (not (mir-tagged? rhs MIR-PRIM-TAG))
      #f
      (let ((op (mir-prim-op rhs))
            (args (mir-prim-args rhs)))
        (let ((n (length args)))
          (cond
            ((if (string=? op "cons") (= n 2) #f)
             (let ((blocked (mir-sroa-atom-names args ())))
               (if (if (not (mir-sroa-any-mutated? blocked body))
                       (mir-sroa-pair-ok? var blocked body)
                       #f)
                   (mir-sroa-pair-rewrite-term var (car args) (car (cdr args)) body)
                   #f)))
            ((if (string=? op "vector") (<= n 8) #f)
             (let ((blocked (mir-sroa-atom-names args ())))
               (if (if (not (mir-sroa-any-mutated? blocked body))
                       (mir-sroa-vec-ok? var n blocked body)
                       #f)
                   (mir-sroa-vec-rewrite-term var args n body)
                   #f)))
            (else #f))))))

(define (mir-try-sroa var rhs body)
  (if (if (mir-tagged? body MIR-LET-TAG)
          (if (mir-escape-var-atom? var (mir-let-rhs body))
              (not (mir-escape-used-in-term? var (mir-let-body body)))
              #f)
          #f)
      (mir-try-sroa-direct (mir-let-var body) rhs (mir-let-body body))
      (mir-try-sroa-direct var rhs body)))

; ---- Recursive MIR rewrite ----

(define (mir-escape-simple s)
  (if (mir-tagged? s MIR-LAMBDA-TAG)
      (mir-lambda (mir-lambda-params s)
        (mir-escape-term (mir-lambda-body s)))
      s))

(define (mir-escape-bindings bs)
  (if (null? bs)
      ()
      (cons (cons (car (car bs)) (mir-escape-term (cdr (car bs))))
            (mir-escape-bindings (cdr bs)))))

(define (mir-escape-term term)
  (cond
    ((mir-tagged? term MIR-LET-TAG)
     (let ((var (mir-let-var term))
           (rhs (mir-escape-simple (mir-let-rhs term)))
           (body (mir-escape-term (mir-let-body term))))
       (let ((sroa (mir-try-sroa var rhs body)))
         (if sroa
             sroa
             (let ((cand (mir-stack-alloc-candidate rhs)))
               (if (if cand
                       (if (mir-escape-used-in-term? var body)
                           (not (mir-escape-term-escapes? (car (cdr cand)) var body))
                           #f)
                       #f)
                   (let ((new-op (car cand))
                         (kind (car (cdr (cdr cand))))
                         (cnt (car (cdr (cdr (cdr cand))))))
                     (mir-let var
                       (mir-prim new-op (mir-prim-args rhs))
                       (mir-insert-last-use-free var kind cnt body)))
                   (mir-let var rhs body)))))))
    ((mir-tagged? term MIR-JOIN-TAG)
     (mir-let-join (mir-join-id term) (mir-join-param term)
       (mir-escape-term (mir-join-jbody term))
       (mir-escape-term (mir-join-body term))))
    ((mir-tagged? term MIR-IF-TAG)
     (mir-if (mir-if-test term)
       (mir-escape-term (mir-if-then term))
       (mir-escape-term (mir-if-else term))))
    ((mir-tagged? term MIR-LETREC-TAG)
     (mir-letrec (mir-letrec-kind term)
       (mir-escape-bindings (mir-letrec-bindings term))
       (mir-escape-term (mir-letrec-body term))))
    ((mir-tagged? term MIR-MARK-TAG)
     (mir-with-mark (mir-mark-key term) (mir-mark-val term)
       (mir-escape-term (mir-mark-body term))))
    ((mir-tagged? term MIR-SEQ-TAG)
     (mir-seq (mir-escape-simple (mir-seq-simple term))
       (mir-escape-term (mir-seq-next term))))
    (else term)))

(define (mir-escape-fns fns)
  (if (null? fns)
      ()
      (let ((fn (car fns)))
        (let ((body (mir-escape-term (mir-fn-body fn))))
          (cons (make-mir-fn (mir-fn-name fn) (mir-fn-params fn)
                             (mir-fn-vis fn) (mir-fn-effects fn) body)
                (mir-escape-fns (cdr fns)))))))

(define (mir-escape-inits inits)
  (if (null? inits)
      ()
      (let ((item (car inits)))
        (cons (if (mir-tagged? item MIR-INIT-GLOBAL-TAG)
                  (make-mir-init-global (car (cdr item))
                    (mir-escape-term (car (cdr (cdr item)))))
                  (make-mir-init-expr (mir-escape-term (car (cdr item)))))
              (mir-escape-inits (cdr inits))))))

(define (mir-escape-module mod)
  (if (not (cell-get MIR-STACK-OPS-ACTIVE))
      ; A source binding owns one of the intrinsic names (mir/lower.scm), so
      ; no generated operation may claim it: every allocation stays on the heap.
      mod
      (make-mir-module
        (mir-module-id mod)
        (mir-module-kind mod)
        (mir-module-globals mod)
        (mir-escape-fns (mir-module-functions mod))
        (mir-escape-inits (mir-module-inits mod)))))
