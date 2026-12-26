; Effect analysis over NPL-MIR (P2.1 + call effect classification).
;
; Computes exact 8-bit MIR-EFF-* bitmasks for primitives, simple expressions,
; MIR terms, and whole-module fixed points. Unknown, shadowed, or set!-mutated
; calls conservatively assume MIR-EFF-ALL.

; mir-eff-or and mir-eff-bit? are imported directly (renamed) from
; (npl compiler support). `bit` passed to mir-eff-bit? must be a non-zero
; non-negative bitmask (bit = 0 / MIR-EFF-PURE always returns #f).

(define MIR-EFF-ALL 255)
(define MIR-EFF-READ-RAISES 10)
(define MIR-EFF-WRITE-RAISES 12)
(define MIR-EFF-ALLOC-SAFEPOINT 129)
(define MIR-EFF-ALLOC-RAISES 137)
(define MIR-EFF-ALLOC-WRITE-RAISES 141)
(define MIR-EFF-SAFEPOINT-POLL 192)
(define MIR-EFF-BLOCKS-SAFEPOINT-RAISES 200)
(define MIR-EFF-BLOCKS-MEM-SAFEPOINT-RAISES 206)
(define MIR-EFF-CALL-UNKNOWN MIR-EFF-ALL)
(define MIR-EFF-CALL-CPS MIR-EFF-ALL)
(define MIR-EFF-CALL-FFI MIR-EFF-ALL)
; External cross-module .nplm IPO effect summaries: ((canon . mask) ...).
(define MIR-EXTERNAL-EFFECTS '())
(define (mir-set-external-effects! alist)
  (set! MIR-EXTERNAL-EFFECTS alist))

; Effect query predicates.
(define (mir-eff-pure? mask) (= mask MIR-EFF-PURE))
(define (mir-eff-may-alloc? mask) (mir-eff-bit? mask MIR-EFF-ALLOC))
(define (mir-eff-may-read? mask) (mir-eff-bit? mask MIR-EFF-READ))
(define (mir-eff-may-write? mask) (mir-eff-bit? mask MIR-EFF-WRITE))
(define (mir-eff-may-raise? mask) (mir-eff-bit? mask MIR-EFF-RAISES))
(define (mir-eff-may-capture-cont? mask) (mir-eff-bit? mask MIR-EFF-CONT))
(define (mir-eff-may-touch-marks? mask) (mir-eff-bit? mask MIR-EFF-MARKS))
(define (mir-eff-may-block? mask) (mir-eff-bit? mask MIR-EFF-BLOCKS))
(define (mir-eff-may-safepoint? mask) (mir-eff-bit? mask MIR-EFF-SAFEPOINT))

(define (mir-prim-pure? op)
  (cond
    ((string=? op "not") #t)
    ((string=? op "null?") #t)
    ((string=? op "pair?") #t)
    ((string=? op "boolean?") #t)
    ((string=? op "number?") #t)
    ((string=? op "integer?") #t)
    ((string=? op "symbol?") #t)
    ((string=? op "string?") #t)
    ((string=? op "vector?") #t)
    ((string=? op "bytevector?") #t)
    ((string=? op "char?") #t)
    ((string=? op "procedure?") #t)
    ((string=? op "eq?") #t)
    ((string=? op "eqv?") #t)
    ((string=? op "eof-object?") #t)
    ((string=? op "keyword?") #t)
    ((string=? op "npl_integer_p") #t)
    ((string=? op "npl_inexact_p") #t)
    ((string=? op "npl_complex_p") #t)
    ((string=? op "npl_vector_p") #t)
    ((string=? op "npl_bytevector_p") #t)
    ((string=? op "npl_char_p") #t)
    ((string=? op "npl_record_p") #t)
    ((string=? op "npl_hash_table_p") #t)
    ((string=? op "%fx<") #t)
    ((string=? op "%fx<=") #t)
    ((string=? op "%fx=") #t)
    ((string=? op "%fx>") #t)
    ((string=? op "%fx>=") #t)
    (else #f)))

(define (mir-prim-effects op)
  (cond
    ((mir-prim-pure? op) MIR-EFF-PURE)
    ; Backend-inserted GC/preemption safepoint poll.
    ((string=? op "npl_safepoint_poll") MIR-EFF-SAFEPOINT-POLL)
    ; Cooperative yield / blocking synchronization primitives: mutate sync
    ; state and act as shared-memory barriers across suspension points.
    ((cond ((string=? op "virtual-thread-yield!") #t)
           ((string=? op "npl_vt_yield") #t)
           ((string=? op "thread-sleep!") #t)
           ((string=? op "mutex-lock!") #t)
           ((string=? op "condition-variable-wait!") #t)
           (else #f))
     MIR-EFF-BLOCKS-MEM-SAFEPOINT-RAISES)
    ; Continuation capture / abort primitives.
    ((cond ((string=? op "call/cc") #t)
           ((string=? op "call-with-current-continuation") #t)
           ((string=? op "call-with-composable-continuation") #t)
           ((string=? op "abort-current-continuation") #t)
           ((string=? op "npl_call_cc") #t)
           ((string=? op "npl_abort_prompt") #t)
           (else #f))
     MIR-EFF-ALL)
    ; Comparisons & char conversions: may raise on bad type/domain, never allocate.
    ((cond ((string=? op "=") #t)
           ((string=? op "<") #t)
           ((string=? op "<=") #t)
           ((string=? op ">") #t)
           ((string=? op ">=") #t)
           ((string=? op "char->integer") #t)
           ((string=? op "integer->char") #t)
           (else #f))
     MIR-EFF-RAISES)
    ; Arithmetic: may raise on bad type/div-by-zero and may allocate bignum/float
    ; on overflow, triggering a nursery GC safepoint.
    ((cond ((string=? op "+") #t)
           ((string=? op "-") #t)
           ((string=? op "*") #t)
           ((string=? op "npl_number_div") #t)
           ((string=? op "npl_number_quotient") #t)
           ((string=? op "npl_number_remainder") #t)
           ((string=? op "npl_number_gcd") #t)
           (else #f))
     MIR-EFF-ALLOC-RAISES)
    ((cond ((string=? op "%unsafe-car") #t)
           ((string=? op "%unsafe-cdr") #t)
           ((string=? op "%unsafe-vector-length") #t)
           ((string=? op "%unsafe-bytevector-length") #t)
           ((string=? op "%unsafe-vector-ref") #t)
           ((string=? op "%unsafe-bytevector-u8-ref") #t)
           (else #f))
     MIR-EFF-READ)
    ((cond ((string=? op "%unsafe-vector-set!") #t)
           ((string=? op "%unsafe-bytevector-u8-set!") #t)
           ((string=? op "%unsafe-vector-set-nobarrier!") #t)
           ((string=? op "%unsafe-set-car-nobarrier!") #t)
           ((string=? op "%unsafe-set-cdr-nobarrier!") #t)
           (else #f))
     MIR-EFF-WRITE)
    ((cond ((string=? op "car") #t)
           ((string=? op "cdr") #t)
           ((string=? op "vector-ref") #t)
           ((string=? op "vector-length") #t)
           ((string=? op "string-length") #t)
           ((string=? op "string-byte-ref") #t)
           ((string=? op "string=?") #t)
           ((string=? op "bytevector-length") #t)
           ((string=? op "bytevector-u8-ref") #t)
           ((string=? op "npl_record_ref") #t)
           (else #f))
     MIR-EFF-READ-RAISES)
    ((cond ((string=? op "cons") #t)
           ((string=? op "%stack-cons") #t)
           ((string=? op "%stack-vector") #t)
           ((string=? op "%stack-record") #t)
           ((string=? op "npl_cons") #t)
           ((string=? op "vector") #t)
           ((string=? op "list") #t)
           (else #f))
     MIR-EFF-ALLOC-SAFEPOINT)
    ((cond ((string=? op "make-vector") #t)
           ((string=? op "make-bytevector") #t)
           ((string=? op "make-string") #t)
           (else #f))
     MIR-EFF-ALLOC-RAISES)
    ; Hash-table mutation may resize/rehash, allocating on the heap and
    ; triggering a nursery GC safepoint.
    ((string=? op "npl_hash_table_set")
     MIR-EFF-ALLOC-WRITE-RAISES)
    ((cond ((string=? op "set-car!") #t)
           ((string=? op "%stack-free") #t)
           ((string=? op "set-cdr!") #t)
           ((string=? op "vector-set!") #t)
           ((string=? op "bytevector-u8-set!") #t)
           ((string=? op "npl_record_set") #t)
           (else #f))
     MIR-EFF-WRITE-RAISES)
    (else MIR-EFF-ALL)))

; Internal helpers for variable names, shadowing, and O(1)/alist lookup.
(define (mir-eff-sym-name x)
  (cond
    ((mir-tagged? x 100) (cdr x))
    ((string? x) x)
    (else #f)))

(define (mir-eff-push-params params shadowed)
  (cond
    ((null? params) shadowed)
    ((mir-tagged? params 100) (cons (cdr params) shadowed))
    ((string? params) (cons params shadowed))
    ((pair? params)
     (let ((name (mir-eff-sym-name (car params))))
       (mir-eff-push-params (cdr params)
         (if name (cons name shadowed) shadowed))))
    (else shadowed)))

(define (mir-eff-push-bindings bs shadowed)
  (if (null? bs)
      shadowed
      (let ((name (mir-eff-sym-name (car (car bs)))))
        (mir-eff-push-bindings (cdr bs)
          (if name (cons name shadowed) shadowed)))))

(define (mir-known-effects-lookup known name)
  (if (compiler-name-table? known)
      (compiler-name-table-ref known name #f)
      (let ((entry (compiler-string-assoc name known)))
        (if (null? entry) #f (cdr entry)))))

; Classify the effect mask of a call site given its callee atom, a known-effects
; map (either a compiler-name-table or an alist ((name . mask) ...)), a list of
; lexically shadowed variable names, and call-kind:
;   'direct    -- known direct-entry call (always includes entry safepoint poll)
;   'cps       -- CPS / continuation-passing call (conservatively MIR-EFF-ALL)
;   'ffi       -- foreign C call (conservatively MIR-EFF-ALL)
;   'safepoint -- backend-inserted safepoint poll (BLOCKS | SAFEPOINT)
;   'unknown   -- indirect/unknown call (conservatively MIR-EFF-ALL)
(define (mir-call-effects-with fn-atom known-effects shadowed call-kind)
  (cond
    ((eq? call-kind 'safepoint) MIR-EFF-SAFEPOINT-POLL)
    ((eq? call-kind 'ffi) MIR-EFF-CALL-FFI)
    ((eq? call-kind 'cps) MIR-EFF-CALL-CPS)
    ((eq? call-kind 'direct)
     (if (and (mir-tagged? fn-atom 100)
              (not (compiler-string-member? (cdr fn-atom) shadowed)))
         (let ((eff (mir-known-effects-lookup known-effects (cdr fn-atom))))
           (if eff
               (mir-eff-or eff MIR-EFF-SAFEPOINT)
               MIR-EFF-CALL-UNKNOWN))
         MIR-EFF-CALL-UNKNOWN))
    (else MIR-EFF-CALL-UNKNOWN)))

(define (mir-call-effects fn-atom known-effects call-kind)
  (mir-call-effects-with fn-atom known-effects '() call-kind))

(define (mir-simple-effects-in s known-effects shadowed)
  (cond
    ((mir-atom? s) MIR-EFF-PURE)
    ((mir-tagged? s MIR-LAMBDA-TAG) MIR-EFF-ALLOC-SAFEPOINT)
    ((mir-tagged? s MIR-PRIM-TAG) (mir-prim-effects (mir-prim-op s)))
    ((mir-tagged? s MIR-SET-TAG) MIR-EFF-WRITE)
    ((mir-tagged? s MIR-CALL-VAL-TAG)
     (mir-call-effects-with (mir-call-val-fn s) known-effects shadowed 'direct))
    (else MIR-EFF-ALL)))

(define (mir-simple-effects-with s known-effects)
  (mir-simple-effects-in s known-effects '()))

(define (mir-simple-effects s)
  (mir-simple-effects-in s '() '()))

(define (mir-bindings-effects-in bs known-effects shadowed)
  (if (null? bs)
      MIR-EFF-PURE
      (mir-eff-or (mir-compute-effects-in (cdr (car bs)) known-effects shadowed)
                  (mir-bindings-effects-in (cdr bs) known-effects shadowed))))

(define (mir-bindings-effects-with bs known-effects)
  (mir-bindings-effects-in bs known-effects '()))

(define (mir-bindings-effects bs)
  (mir-bindings-effects-in bs '() '()))

(define (mir-compute-effects-in term known-effects shadowed)
  (cond
    ((mir-tagged? term MIR-RET-TAG) MIR-EFF-PURE)
    ((mir-tagged? term MIR-JUMP-TAG) MIR-EFF-PURE)
    ((mir-tagged? term MIR-LET-TAG)
     (let ((rhs-eff (mir-simple-effects-in (mir-let-rhs term) known-effects shadowed))
           (var-name (mir-eff-sym-name (mir-let-var term))))
       (mir-eff-or rhs-eff
                   (mir-compute-effects-in (mir-let-body term)
                                           known-effects
                                           (if var-name
                                               (cons var-name shadowed)
                                               shadowed)))))
    ((mir-tagged? term MIR-JOIN-TAG)
     (let ((param-name (mir-eff-sym-name (mir-join-param term))))
       (mir-eff-or (mir-compute-effects-in (mir-join-jbody term)
                                           known-effects
                                           (if param-name
                                               (cons param-name shadowed)
                                               shadowed))
                   (mir-compute-effects-in (mir-join-body term)
                                           known-effects
                                           shadowed))))
    ((mir-tagged? term MIR-IF-TAG)
     (mir-eff-or (mir-compute-effects-in (mir-if-then term) known-effects shadowed)
                 (mir-compute-effects-in (mir-if-else term) known-effects shadowed)))
    ((mir-tagged? term MIR-CALL-TAG)
     (mir-call-effects-with (mir-call-fn term) known-effects shadowed 'direct))
    ((mir-tagged? term MIR-LETREC-TAG)
     (let ((bs (mir-letrec-bindings term)))
       (let ((inner-shadowed (mir-eff-push-bindings bs shadowed)))
         (mir-eff-or (mir-bindings-effects-in bs known-effects inner-shadowed)
                     (mir-compute-effects-in (mir-letrec-body term)
                                             known-effects
                                             inner-shadowed)))))
    ((mir-tagged? term MIR-MARK-TAG)
     (mir-eff-or MIR-EFF-MARKS
                 (mir-compute-effects-in (mir-mark-body term) known-effects shadowed)))
    ((mir-tagged? term MIR-SEQ-TAG)
     (mir-eff-or (mir-simple-effects-in (mir-seq-simple term) known-effects shadowed)
                 (mir-compute-effects-in (mir-seq-next term) known-effects shadowed)))
    (else MIR-EFF-ALL)))

(define (mir-compute-effects-with term known-effects)
  (mir-compute-effects-in term known-effects '()))

(define (mir-compute-effects term)
  (mir-compute-effects-in term '() '()))

; Collect all set!-mutated variable names across a MIR module so mutated
; top-level function bindings are conservatively treated as MIR-EFF-ALL.
(define (mir-eff-record-sets-simple! s mutated)
  (cond
    ((mir-tagged? s MIR-SET-TAG)
     (let ((name (mir-eff-sym-name (mir-set-sym s))))
       (if name (compiler-name-table-set! mutated name #t) #f)))
    ((mir-tagged? s MIR-LAMBDA-TAG)
     (mir-eff-record-sets-term! (mir-lambda-body s) mutated))
    (else #f)))

(define (mir-eff-record-sets-bindings! bs mutated)
  (if (null? bs)
      #f
      (begin
        (mir-eff-record-sets-term! (cdr (car bs)) mutated)
        (mir-eff-record-sets-bindings! (cdr bs) mutated))))

(define (mir-eff-record-sets-term! term mutated)
  (cond
    ((mir-tagged? term MIR-LET-TAG)
     (mir-eff-record-sets-simple! (mir-let-rhs term) mutated)
     (mir-eff-record-sets-term! (mir-let-body term) mutated))
    ((mir-tagged? term MIR-JOIN-TAG)
     (mir-eff-record-sets-term! (mir-join-jbody term) mutated)
     (mir-eff-record-sets-term! (mir-join-body term) mutated))
    ((mir-tagged? term MIR-IF-TAG)
     (mir-eff-record-sets-term! (mir-if-then term) mutated)
     (mir-eff-record-sets-term! (mir-if-else term) mutated))
    ((mir-tagged? term MIR-LETREC-TAG)
     (mir-eff-record-sets-bindings! (mir-letrec-bindings term) mutated)
     (mir-eff-record-sets-term! (mir-letrec-body term) mutated))
    ((mir-tagged? term MIR-MARK-TAG)
     (mir-eff-record-sets-term! (mir-mark-body term) mutated))
    ((mir-tagged? term MIR-SEQ-TAG)
     (mir-eff-record-sets-simple! (mir-seq-simple term) mutated)
     (mir-eff-record-sets-term! (mir-seq-next term) mutated))
    (else #f)))

(define (mir-eff-record-sets-fns! fns mutated)
  (if (null? fns)
      #f
      (begin
        (mir-eff-record-sets-term! (mir-fn-body (car fns)) mutated)
        (mir-eff-record-sets-fns! (cdr fns) mutated))))

(define (mir-eff-record-sets-inits! inits mutated)
  (if (null? inits)
      #f
      (let ((item (car inits)))
        (if (mir-tagged? item MIR-INIT-GLOBAL-TAG)
            (mir-eff-record-sets-term! (car (cdr (cdr item))) mutated)
            (if (mir-tagged? item MIR-INIT-EXPR-TAG)
                (mir-eff-record-sets-term! (car (cdr item)) mutated)
                #f))
        (mir-eff-record-sets-inits! (cdr inits) mutated))))

; Fixed-point effect computation across all functions in a MIR module using
; O(1) compiler-name-table lookup. Every direct function entry executes a
; safepoint poll (MIR-EFF-SAFEPOINT). Any function whose name is mutated via
; set! or duplicated within the module is pinned to MIR-EFF-ALL.
(define (mir-init-fn-effects-table! fns known mutated)
  (if (null? fns)
      known
      (let ((name (mir-fn-name (car fns))))
        (if (or (compiler-name-table-contains? mutated name)
                (compiler-name-table-contains? known name))
            (begin
              (compiler-name-table-set! mutated name #t)
              (compiler-name-table-set! known name MIR-EFF-ALL))
            (compiler-name-table-set! known name MIR-EFF-SAFEPOINT))
        (mir-init-fn-effects-table! (cdr fns) known mutated))))

(define (mir-step-fn-effects-table! fns known mutated changed)
  (if (null? fns)
      changed
      (let* ((fn (car fns))
             (name (mir-fn-name fn)))
        (if (compiler-name-table-contains? mutated name)
            (mir-step-fn-effects-table! (cdr fns) known mutated changed)
            (let* ((old (compiler-name-table-ref known name MIR-EFF-SAFEPOINT))
                   (shadowed (mir-eff-push-params (mir-fn-params fn) '()))
                   (body-eff (mir-compute-effects-in (mir-fn-body fn) known shadowed))
                   (next (mir-eff-or old (mir-eff-or MIR-EFF-SAFEPOINT body-eff))))
              (if (= next old)
                  (mir-step-fn-effects-table! (cdr fns) known mutated changed)
                  (begin
                    (compiler-name-table-set! known name next)
                    (mir-step-fn-effects-table! (cdr fns) known mutated #t))))))))

(define (mir-fixpoint-fn-effects-table! fns known mutated)
  (if (mir-step-fn-effects-table! fns known mutated #f)
      (mir-fixpoint-fn-effects-table! fns known mutated)
      known))

(define (mir-seed-external-effects! ext known)
  (if (null? ext)
      known
      (begin
        (compiler-name-table-set! known (car (car ext)) (cdr (car ext)))
        (mir-seed-external-effects! (cdr ext) known))))

(define (mir-compute-module-effects-table mod)
  (let ((fns (mir-module-functions mod))
        (inits (mir-module-inits mod))
        (known (make-compiler-name-table))
        (mutated (make-compiler-name-table)))
    (mir-seed-external-effects! MIR-EXTERNAL-EFFECTS known)
    (mir-eff-record-sets-fns! fns mutated)
    (mir-eff-record-sets-inits! inits mutated)
    (mir-init-fn-effects-table! fns known mutated)
    (mir-fixpoint-fn-effects-table! fns known mutated)))

(define (mir-fn-effects-table->alist fns known)
  (if (null? fns)
      '()
      (let ((name (mir-fn-name (car fns))))
        (cons (cons name (compiler-name-table-ref known name MIR-EFF-ALL))
              (mir-fn-effects-table->alist (cdr fns) known)))))

(define (mir-compute-module-effects mod)
  (let ((known (mir-compute-module-effects-table mod)))
    (mir-fn-effects-table->alist (mir-module-functions mod) known)))

; Write whole-module fixed-point effects back into every mir-fn's effects field.
(define (mir-annotate-fns fns known)
  (if (null? fns)
      '()
      (let* ((fn (car fns))
             (name (mir-fn-name fn))
             (eff (compiler-name-table-ref known name MIR-EFF-ALL)))
        (cons (make-mir-fn name (mir-fn-params fn) (mir-fn-vis fn) eff (mir-fn-body fn))
              (mir-annotate-fns (cdr fns) known)))))

(define (mir-annotate-module-effects mod)
  (let ((known (mir-compute-module-effects-table mod)))
    (make-mir-module
      (mir-module-id mod)
      (mir-module-kind mod)
      (mir-module-globals mod)
      (mir-annotate-fns (mir-module-functions mod) known)
      (mir-module-inits mod))))
