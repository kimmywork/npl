; Top-level registration, global initialization, and compiler entry point.

; ---------------- top-level ----------------

(define (fun-def? f)
  (control-tagged? f 211))

(define (defined-name e) (cdr (car (car (cdr e)))))

(define (duplicate-definition name)
  (fatal (string-append "duplicate top-level definition: " name)))

; R7RS makes it an error to define the same identifier twice in a body. A
; duplicate would otherwise produce a call that silently mixes a function and
; a variable binding, so reject it during registration.
(define (check-new-function name)
  (if (> (string-length (lookup-func name)) 0)
      (duplicate-definition name)
      (if (> (string-length (lookup-glob name)) 0)
          (duplicate-definition name))))

(define (pass-register-functions forms)
  (if (null? forms)
      0
      (begin
        (if (fun-def? (car forms))
            (begin
              (check-new-function (defined-name (car forms)))
              (register-func
                (defined-name (car forms))
                (parameter-arity (cdr (car (cdr (car forms)))))))
            0)
        (pass-register-functions (cdr forms)))))

; Definitions are visible throughout a program body (R7RS 5.1), so a procedure
; may call a variable that is defined later. Register every top-level
; variable's global slot before emitting any form; otherwise such a call,
; whose callee is still unknown, is rejected as an unknown builtin. The slot
; and its initializer are still emitted with the definition itself.
(define (global-slot nm) (string-append "$gv_" (mangle-backend-ident nm)))

(define (variable-name e) (cdr (car (cdr e))))

(define (pass-register-globals forms)
  (if (null? forms)
      0
      (begin
        (if (var-def? (car forms))
            (let ((name (variable-name (car forms))))
              (if (> (string-length (lookup-glob name)) 0)
                  (duplicate-definition name)
                  (if (> (string-length (lookup-func name)) 0)
                      (duplicate-definition name)))
              (register-glob name (global-slot name)))
            0)
        (pass-register-globals (cdr forms)))))

(define (variable-def e)
  (let ((nm-e (car (cdr e))))
    (let ((init (car (cdr (cdr e)))))
      (if (not (sym-atom? nm-e))
          (fatal "bad define-variable name")
          (let ((slot (global-slot (cdr nm-e))))
            (register-glob (cdr nm-e) slot)
            ; Global slots live in the data segment, which the collector does
            ; not scan; register every slot so set! and runtime initializers
            ; keep their values alive.
            (cell-set! GLOBAL-ROOTS (cons slot (cell-get GLOBAL-ROOTS)))
            (emit-global-slot (cdr nm-e) init))))))

(define (emit-global-slot nm init)
  (let ((slot (global-slot nm))
        (dpfx (backend-global-data-prefix nm)))
    (if (number? init)
        (data-line (string-append dpfx slot " = { l "
                                  (integer-literal-op init #t) " }"))
        (if (null? init)
            (data-line (string-append dpfx slot " = { l 2 }"))
            (if (str-atom? init)
                (let ((label (string-literal-label (cdr init))))
                  (data-line (string-append dpfx slot " = { l "
                                            (label-constant label) " }")))
                (if (sym-atom? init)
                    (let ((lab (intern-sym (cdr init))))
                      (record-sym-patch! slot 0 lab)
                      (data-line (string-append dpfx slot " = { l " lab "+5 }")))
                    (if (datum-keyword? init)
                        (let ((lab (intern-keyword (datum-keyword-name init))))
                          (record-sym-patch! slot 0 lab)
                          (data-line (string-append dpfx slot " = { l " lab "+5 }")))
                    ; runtime-computed initializer: placeholder slot now,
                    ; real value stored by $npl_global_inits at startup
                    (begin
                      (data-line (string-append dpfx slot " = { l 2 }"))
                      (cell-set! HAS-INIT 7)
                      (cell-set! CURBUF "I")
                      (let ((v (emit-expr init ())))
                        (func-line (string-append "storel " v ", " slot)))
                      (cell-set! CURBUF "F")
                      0))))))))

(define (emit-function-header nm)
  (func-line
    (string-append (backend-export-prefix nm) "function l $" (function-symbol nm)
                   "(l %npl_env, l %npl_argc, l %npl_argv) {"))
  (func-line "@start"))

(define (emit-function nm params body)
  (if (self-loop-eligible? nm params)
      (emit-self-loop-function nm params body)
      (begin
        (emit-function-header nm)
        (emit-tail-body body (bind-generic-params params 0 ()))
        (func-line "}"))))

; A function may turn a tail call to itself into a jump (tail.scm
; emit-self-jump) when its parameters are fixed and neither they nor its name
; are assigned: each parameter is then one temporary, with no cell to renew
; per iteration.
(define (self-loop-eligible? nm params)
  (if (string-member? nm (cell-get ASSIGNED-NAMES))
      #f
      (self-loop-eligible-params? params)))

(define (self-loop-eligible-params? params)
  (if (variadic-parameters? params)
      #f
      (not (params-assigned? params))))

(define (params-assigned? params)
  (if (null? params)
      #f
      (if (string-member? (cdr (car params)) (cell-get ASSIGNED-NAMES))
          #t
          (params-assigned? (cdr params)))))

(define (param-ops params env)
  (if (null? params)
      ()
      (cons (env-entry-op (env-entry env (cdr (car params))))
            (param-ops (cdr params) env))))

; The body is emitted into an empty FUNC-BUF so its lines can be placed
; after the prologue (header and argument loads) once it is known whether a
; self jump occurred.
(define (emit-self-loop-function nm params body)
  (let ((before (cell-get FUNC-BUF)))
    (cell-set! FUNC-BUF ())
    (emit-function-header nm)
    (let ((env (bind-generic-params params 0 ())))
      (cell-set! FUNC-BUF (append (cell-get FUNC-BUF) before))
      (emit-self-loop-body nm params #f body env)
      (func-line "}"))))

; Emit the body of a function that may jump to itself. The current buffer
; already holds its prologue (header, capture and argument loads); the loop
; label goes after it, so captures and the closure are loaded once.
(define (emit-self-loop-body name params entry body env)
  (emit-hoisted-body name params entry body env (lambda (jumps) ()) #f))

; With name, the body may jump to itself (SELF-FUNCTION). guard: a procedure
; of whether the body made a self jump, returning lines, newest first,
; placed after the hoisted allocs and before the loop label (a direct
; entry's stack check and parameter copies). hoist: move the allocs to
; @start even without a self jump.
(define (emit-hoisted-body name params entry body env guard hoist)
  (let ((prologue (current-buffer)) (label (cell #f)))
    (set-current-buffer! ())
    (if name
        (cell-set! SELF-FUNCTION
          (make-self-function name (length params)
                              (param-ops params env) label entry))
        0)
    (emit-tail-body body env)
    (cell-set! SELF-FUNCTION #f)
    (set-current-buffer!
      (self-loop-lines (current-buffer) (cell-get label)
                       (guard (if (cell-get label) #t #f)) hoist
                       prologue))))

(define (untag-line line) (if (pair? line) (cdr line) line))

; Lines of a newest-first buffer, in the same order: the alloc lines
; (emit-alloc8) when allocs is #t, the others when it is #f.
(define (body-lines lines allocs)
  (if (null? lines)
      ()
      (if (eq? (pair? (car lines)) allocs)
          (cons (untag-line (car lines)) (body-lines (cdr lines) allocs))
          (body-lines (cdr lines) allocs))))

; With a self jump (or hoist) the allocs move to @start, which falls through
; the guard to the loop label; otherwise the body is kept as emitted.
(define (self-loop-lines body label guard hoist entry)
  (if (if label #t hoist)
      (append (body-lines body #f)
        (append (if label (cons label guard) guard)
          (append (body-lines body #t) entry)))
      (append (map-cons untag-line body) (append guard entry))))

; ---------------- direct entries ----------------
;
; The direct entry of a direct-safe function (frontend/direct-calls.scm,
; form 218) takes its arguments as C parameters and returns its value. Its
; body is in direct style: a tail call is a self jump or a value call
; followed by ret (tail.scm tail-call-application?). Below npl_stack_limit
; (runtime/stack.c) it runs the CPS entry through npl_direct_fallback
; instead, whose continuations are on the heap, so deep recursion stays
; bounded on the C stack.

(define (direct-def? f)
  (control-tagged? f 218))

; A variadic entry's formals are (230 fixed rest): its last C parameter is
; the rest list.
(define (direct-formals params)
  (if (variadic-parameters? params)
      (append (variadic-fixed-parameters params)
                   (cons (variadic-rest-parameter params) ()))
      params))

(define (direct-param-ops params index)
  (if (null? params)
      ()
      (cons (string-append "%npl_p" (number->string index))
            (direct-param-ops (cdr params) (+ index 1)))))

(define (direct-param-temps ops)
  (if (null? ops) () (cons (new-tmp) (direct-param-temps (cdr ops)))))

; A parameter that is a set! target gets its cell from the temporary at the
; start of the body (env-bind), after the copies.
(define (bind-direct-params params temps env)
  (if (null? params)
      env
      (bind-direct-params (cdr params) (cdr temps)
        (env-bind env (cdr (car params)) (car temps)))))

; The copies of the parameters into their temporaries, newest first. With a
; self jump the temporaries are the loop variables: combined with
; npl_opaque_zero (runtime/stack.c), which QBE cannot see through, they get
; their own registers. A plain copy lets QBE keep them in the argument
; registers, which costs register moves around every call in the loop
; (loop workload: +6% instructions); without a jump the extra or and load
; cost instructions instead (fib: +16%).
(define (direct-param-lines temps ops jumps)
  (if jumps
      (let ((zero (new-tmp)))
        (cons-copies temps ops " =l or " (string-append ", " zero)
          (cons (string-append zero " =l loadl $npl_opaque_zero") ())))
      (cons-copies temps ops " =l copy " "" ())))

(define (cons-copies temps ops middle suffix acc)
  (if (null? temps)
      acc
      (cons-copies (cdr temps) (cdr ops) middle suffix
        (cons (string-append (car temps) middle (car ops) suffix) acc))))

; The stack check, emitted into the current buffer. slot is the entry's
; argument buffer in @start; its address is the stack position. A variadic
; entry's fallback spreads the rest list (npl_direct_fallback_rest).
;
; T1: npl_stack_limit is a native TLS slot owned by this executable
; (`export thread data`, emitted by emit-program).  QBE `thread $sym` resolves
; the current OS thread's copy in ONE IL instruction: no runtime accessor call
; at each direct entry, so the guard keeps its original emitted-code cost and
; the compiler emits no extra per-entry helper.  Plain `thread` (local-exec on
; ELF, TLV on Apple) is valid on every QBE target nplc builds for; `extern
; thread` (initial-exec, rejected by arm64 ELF / rv64 and unsafe for late
; dlopen) is not needed because the executable owns the slot.
(define (emit-direct-guard name ops slot rest)
  (emit-stack-guard (string-append "$" (lookup-func name)) "2" ops slot rest))

; A safepoint poll at every direct procedure entry.  The common path is one
; global load and a branch; the slow path calls the coordinator, which
; publishes this thread's stack/register snapshot and parks.  QBE does not
; lift the load out of a loop, so the same shape is used at backedges
; (tail.scm emit-self-jump).
(define (emit-safepoint-poll)
  (let ((stop (new-tmp)) (poll (new-label)) (resume (new-label)))
    (func-line (string-append stop " =l loadl $npl_gc_stop_requested"))
    (func-line (string-append "jnz " stop ", " poll ", " resume))
    (func-line poll)
    (func-line "call $npl_safepoint_poll()")
    (func-line resume)))

; function and environment: the CPS entry the fallback runs.
(define (emit-stack-guard function environment ops slot rest)
  (let ((limit (new-tmp)) (below (new-tmp)) (result (new-tmp))
        (fallback (new-label)) (body (new-label)))
    (emit-safepoint-poll)
    (func-line (string-append limit " =l loadl thread $npl_stack_limit"))
    (func-line (string-append below " =w cultl " slot ", " limit))
    (func-line (string-append "jnz " below ", " fallback ", " body))
    (func-line fallback)
    (store-argv ops slot 0)
    (func-line
      (string-append result " =l call $"
                     (if rest "npl_direct_fallback_rest" "npl_direct_fallback")
                     "(l " function ", l " environment ", l "
                     (number->string
                       (if rest (- (length ops) 1) (length ops)))
                     ", l " slot ")"))
    (func-line (string-append "ret " result))
    (func-line body)))

(define (direct-params-plain? params)
  (if (null? params)
      #t
      (let ((nm (cdr (car params))))
        (if (string-member? nm (cell-get ASSIGNED-NAMES))
            #f
            (if (string-member? nm (cell-get CAPTURED-NAMES))
                #f
                (direct-params-plain? (cdr params)))))))

(define (direct-no-gc-prim? nm)
  (cond
    ((string=? nm "null?") #t)
    ((string=? nm "pair?") #t)
    ((string=? nm "boolean?") #t)
    ((string=? nm "not") #t)
    ((string=? nm "eq?") #t)
    ((string=? nm "car") #t)
    ((string=? nm "cdr") #t)
    ((string=? nm "%unsafe-car") #t)
    ((string=? nm "%unsafe-cdr") #t)
    ((string=? nm "vector-length") #t)
    ((string=? nm "%unsafe-vector-length") #t)
    ((string=? nm "bytevector-length") #t)
    ((string=? nm "%unsafe-bytevector-length") #t)
    ((string=? nm "vector-ref") #t)
    ((string=? nm "bytevector-u8-ref") #t)
    ((string=? nm "npl_record_p") #t)
    ((string=? nm "npl_record_ref") #t)
    ((string=? nm "<") #t)
    ((string=? nm "<=") #t)
    ((string=? nm "=") #t)
    ((string=? nm ">") #t)
    ((string=? nm ">=") #t)
    ((string=? nm "char->integer") #t)
    ((string=? nm "integer->char") #t)
    (else #f)))

(define (direct-push-param-names params acc)
  (if (null? params)
      acc
      (direct-push-param-names (cdr params) (cons (cdr (car params)) acc))))

(define (direct-exprs-may-gc? es shadowed)
  (if (null? es)
      #f
      (if (direct-expr-may-gc? (car es) shadowed)
          #t
          (direct-exprs-may-gc? (cdr es) shadowed))))

(define (direct-let-binds-may-gc? bs shadowed)
  (if (null? bs)
      #f
      (if (direct-expr-may-gc? (cdr (car bs)) shadowed)
          #t
          (direct-let-binds-may-gc? (cdr bs) shadowed))))

(define (direct-push-let-names bs shadowed)
  (if (null? bs)
      shadowed
      (direct-push-let-names (cdr bs) (cons (cdr (car (car bs))) shadowed))))

(define (direct-letstar-may-gc? bs body shadowed)
  (if (null? bs)
      (direct-exprs-may-gc? body shadowed)
      (if (direct-expr-may-gc? (cdr (car bs)) shadowed)
          #t
          (direct-letstar-may-gc? (cdr bs) body
            (cons (cdr (car (car bs))) shadowed)))))

(define (direct-expr-may-gc? e shadowed)
  (cond
    ((number? e) #f)
    ((null? e) #f)
    ((not (pair? e)) #f)
    ((pair? (car e))
     (let ((head (car e)))
       (if (sym-atom? head)
           (let ((nm (cdr head)))
             (if (if (direct-no-gc-prim? nm)
                     (if (not (string-member? nm shadowed))
                         (if (= (string-length (lookup-glob nm)) 0)
                             (not (string-member? nm (cell-get MIR-SHADOWED-PRIMS)))
                             #f)
                         #f)
                     #f)
                 (direct-exprs-may-gc? (cdr e) shadowed)
                 #t))
           #t)))
    (else
     (case (car e)
       ((100 102 103 104 108 109 110 204 205) #f)
       ((213) (direct-exprs-may-gc? (cdr e) shadowed))
       ((214)
        (let ((bs (car (cdr e)))
              (b (car (cdr (cdr e)))))
          (if (direct-let-binds-may-gc? bs shadowed)
              #t
              (direct-exprs-may-gc? b (direct-push-let-names bs shadowed)))))
       ((216) (direct-exprs-may-gc? (cdr e) shadowed))
       ((220) (direct-letstar-may-gc? (car (cdr e)) (car (cdr (cdr e))) shadowed))
       (else #t)))))

(define (direct-root-slot-eligible? params rest body)
  (if rest
      #f
      (if (>= (length params) 1)
          (if (direct-params-plain? params)
              (direct-exprs-may-gc? body (direct-push-param-names params ()))
              #f)
          #f)))

(define (direct-root-slice-lines base slots offset)
  (if (null? slots)
      0
      (begin
        (func-line
          (if (= offset 0)
              (string-append (car slots) " =l copy " base)
              (string-append (car slots) " =l add " base ", "
                             (number->string offset))))
        (direct-root-slice-lines base (cdr slots) (+ offset 8)))))

(define (direct-store-slots-lines slots ops acc)
  (if (null? slots)
      acc
      (direct-store-slots-lines (cdr slots) (cdr ops)
        (cons (string-append "storel " (car ops) ", " (car slots)) acc))))

(define (direct-root-call-lines slots acc)
  (if (null? slots)
      acc
      (direct-root-call-lines (cdr slots)
        (cons (string-append "call $npl_gc_root(l " (car slots) ")") acc))))

(define (direct-root-fast-stores slots dst0 offset acc)
  (if (null? slots)
      acc
      (if (= offset 0)
          (direct-root-fast-stores (cdr slots) dst0 8
            (cons (string-append "storel " (car slots) ", " dst0) acc))
          (let ((dst (new-tmp)))
            (direct-root-fast-stores (cdr slots) dst0 (+ offset 8)
              (cons (string-append "storel " (car slots) ", " dst)
                    (cons (string-append dst " =l add " dst0 ", "
                                         (number->string offset))
                          acc)))))))

(define (direct-root-init-lines slots ops saved frame-base frame-end guard)
  (let ((ctx (cell-get CURRENT-EXEC-CTX)))
    (if ctx
        (let* ((n (length slots))
               (has-ctx (new-label)) (fast (new-label))
               (slow (new-label)) (done (new-label))
               (cnt-addr (new-tmp)) (cap-addr (new-tmp))
               (cnt (new-tmp)) (cap (new-tmp))
               (need (new-tmp)) (fits (new-tmp))
               (roots-addr (new-tmp)) (roots (new-tmp))
               (cnt-l (new-tmp)) (off0 (new-tmp)) (dst0 (new-tmp))
               (slow-saved (new-tmp))
               (acc (direct-store-slots-lines slots ops guard))
               (acc (cons (string-append "jnz " ctx ", " has-ctx ", " slow) acc))
               (acc (cons has-ctx acc))
               (acc (cons (string-append cnt-addr " =l add " ctx ", 112") acc))
               (acc (cons (string-append cap-addr " =l add " ctx ", 116") acc))
               (acc (cons (string-append cnt " =w loadw " cnt-addr) acc))
               (acc (cons (string-append cap " =w loadw " cap-addr) acc))
               (acc (cons (string-append need " =w add " cnt ", " (number->string n)) acc))
               (acc (cons (string-append fits " =w cslew " need ", " cap) acc))
               (acc (cons (string-append "jnz " fits ", " fast ", " slow) acc))
               (acc (cons fast acc))
               (acc (cons (string-append roots-addr " =l add " ctx ", 104") acc))
               (acc (cons (string-append roots " =l loadl " roots-addr) acc))
               (acc (cons (string-append cnt-l " =l extsw " cnt) acc))
               (acc (cons (string-append off0 " =l shl " cnt-l ", 3") acc))
               (acc (cons (string-append dst0 " =l add " roots ", " off0) acc))
               (acc (direct-root-fast-stores slots dst0 0 acc))
               (acc (cons (string-append "storew " need ", " cnt-addr) acc))
               (acc (cons (string-append "jmp " done) acc))
               (acc (cons slow acc))
               (acc (cons (string-append slow-saved " =w call $npl_gc_root_count_internal()") acc))
               (acc (direct-root-call-lines slots acc))
               (acc (cons (string-append "jmp " done) acc))
               (acc (cons done acc))
               (acc (cons (string-append saved " =w phi " fast " " cnt ", " slow " " slow-saved) acc)))
          (cons (string-append "call $npl_gc_exempt_range_internal(l "
                               frame-base ", l " frame-end ", w " saved ")")
                acc))
        (cons (string-append "call $npl_gc_exempt_range_internal(l "
                             frame-base ", l " frame-end ", w " saved ")")
              (direct-root-call-lines slots
                (direct-store-slots-lines slots ops
                  (cons (string-append saved " =w call $npl_gc_root_count_internal()")
                        guard)))))))

(define (bind-direct-root-slots params slots env)
  (if (null? params)
      env
      (bind-direct-root-slots (cdr params) (cdr slots)
        (env-extend-slot env (cdr (car params)) (car slots)))))

(define (emit-direct-body-rooted name signature params body slots guard)
  (let ((env (bind-direct-root-slots params slots ())))
    (emit-hoisted-body
      (if (self-loop-eligible? name signature) name #f)
      params #f body env
      (lambda (jumps) guard)
      #t)))

(define (emit-direct-function name signature body)
  (let ((params (direct-formals signature))
        (rest (variadic-parameters? signature)))
  (let ((before (cell-get FUNC-BUF))
        (ops (direct-param-ops params 0))
        (slot (new-tmp))
        (rooted (direct-root-slot-eligible? params rest body)))
    (cell-set! FUNC-BUF ())
    (func-line
      (string-append (backend-export-prefix name) "function l $"
                     (direct-function-symbol name) "("
                     (if (null? ops) "" (args-join ops)) ") {"))
    (func-line "@start")
    (let ((nops (if (null? ops) 1 (length ops)))
          (frame-base (if rooted (new-tmp) #f))
          (frame-end (if rooted (new-tmp) #f))
          (temps (direct-param-temps ops))
          (saved-roots (if rooted (new-tmp) #f))
          (entry-ctx (new-tmp))
          (bounded (direct-bounded-dag-name? name)))
      (if rooted
          (begin
            (func-line (string-append frame-base " =l alloc8 "
                                      (number->string (* 16 nops))))
            (func-line (string-append slot " =l add " frame-base ", "
                                      (number->string (* 8 nops))))
            (func-line (string-append frame-end " =l add " frame-base ", "
                                      (number->string (* 16 nops))))
            (direct-root-slice-lines frame-base temps 0))
          (func-line
            (string-append slot " =l alloc8 " (number->string (* 8 nops)))))
      (func-line (string-append entry-ctx " =l loadl thread $npl_exec_ctx"))
      (let ((prologue (append (cell-get FUNC-BUF) before)))
        (cell-set! FUNC-BUF ())
        (if bounded (emit-safepoint-poll) (emit-direct-guard name ops slot rest))
        (let ((guard (cell-get FUNC-BUF)))
          (cell-set! FUNC-BUF prologue)
          (cell-set! DIRECT-ENTRY #t)
          (cell-set! CURRENT-EXEC-CTX entry-ctx)
          (if rooted
              (begin
                (cell-set! DIRECT-SAVED-ROOTS saved-roots)
                (emit-direct-body-rooted name params params body temps
                  (direct-root-init-lines temps ops saved-roots
                                          frame-base frame-end guard))
                (cell-set! DIRECT-SAVED-ROOTS #f))
              (emit-direct-body name (if rest signature params) params body temps
                (lambda (jumps)
                  (append (direct-param-lines temps ops jumps) guard))))
          (cell-set! CURRENT-EXEC-CTX #f)
          (cell-set! DIRECT-ENTRY #f)
          (func-line "}")))))))

; The body buffer starts empty, so a cell made for an assigned parameter
; comes after the copies and the stack check.
; signature: the formals as written, so a variadic function makes no self
; jump (self-loop-eligible?); params: one per C parameter.
(define (emit-direct-body name signature params body temps guard)
  (let ((prologue (current-buffer)))
    (set-current-buffer! ())
    (let ((env (bind-direct-params params temps ())))
      (let ((cells (current-buffer)))
        (let ((allocs (body-lines cells #t))
              (inits (body-lines cells #f)))
          (set-current-buffer! (append allocs prologue))
          (emit-hoisted-body
            (if (self-loop-eligible? name signature) name #f)
            params #f body env
            (lambda (jumps) (append inits (guard jumps)))
            #t))))))

; The entry nplc generates (CONTROL-ENTRY-NAME, frontend/control-program.scm)
; is the C main. Emitted programs follow the same runtime ABI as stage0
; output: store args, run global initializers, then the entry body.
(define (emit-main params body)
  (func-line "export function l $main(l %argc, l %argv) {")
  (func-line "@start")
  (func-line "call $npl_runtime_init()")
  (func-line "call $npl_store_args(l %argc, l %argv)")
  (func-line "call $npl_global_inits()")
  (func-line "call $npl_default_prompt_begin()")
  (let ((result (emit-body body ())))
    (func-line (string-append "ret " result)))
  (func-line "}"))

(define (var-def? f)
  (control-tagged? f 200))

(define (emit-top-level f)
  (cell-set! ASSIGNED-NAMES (collect-assigned f ()))
  (cell-set! CAPTURED-NAMES (collect-captured-expr f ()))
  (cell-set! LOCAL-LOOP-CELLS ())
  (if (fun-def? f)
      ; sig = ((100 . nm) . params); body-list = (car (cdr (cdr f)))
      (cond
        ((string=? (defined-name f) CONTROL-ENTRY-NAME)
         (emit-main (cdr (car (cdr f))) (car (cdr (cdr f)))))
        ((string=? (defined-name f) MODULE-RUNNER-NAME)
         (emit-module-runner (car (cdr (cdr f)))))
        (else
         (debug-register-fn! (defined-name f))
         (emit-function (defined-name f)
                        (cdr (car (cdr f)))
                        (car (cdr (cdr f))))))
      (if (direct-def? f)
          (begin
            (debug-mark-direct! (defined-name f))
            (emit-direct-function (defined-name f)
                                  (cdr (car (cdr f)))
                                  (car (cdr (cdr f)))))
          (if (var-def? f)
              (variable-def f)
              (fatal "top level must contain definitions")))))

(define (flush-code-buffers)
  (print-lines (rev (cell-get DATA-BUF)))
  (print-lines (rev (cell-get LAMBDA-BUF)))
  (print-lines (rev (cell-get FUNC-BUF)))
  (cell-set! DATA-BUF ())
  (cell-set! LAMBDA-BUF ())
  (cell-set! FUNC-BUF ()))

(define (print-global-roots-items slots first)
  (if (null? slots)
      0
      (begin
        (if first 0 (display ", "))
        (display "l ")
        (display (car slots))
        (print-global-roots-items (cdr slots) #f))))

(define (print-global-roots-table slots)
  (if (null? slots)
      0
      (begin
        (display "data $npl_global_roots_table = { ")
        (print-global-roots-items slots #t)
        (display " }")
        (newline))))

(define (print-global-roots slots)
  (if (null? slots)
      0
      (begin
        (display "call $npl_gc_register_roots_slice(l $npl_global_roots_table, l ")
        (display (length slots))
        (display ")")
        (newline))))

; Static symbol boxes join the runtime intern table before any code runs, so
; quoted symbols are eq? to symbols made by read and string->symbol.
(define (print-static-symbols entries)
  (if (null? entries)
      0
      (let ((lab (cdr (car entries))))
        ; QBE call operands cannot carry an offset; tag the address first.
        (display "%static_symbol =l add ")
        (display lab)
        (display ", 5")
        (newline)
        (display "%canon_symbol =l call $npl_intern_static_symbol(l %static_symbol)")
        (newline)
        (display "storel %canon_symbol, ")
        (display (sym-slot-label lab))
        (newline)
        (print-static-symbols (cdr entries)))))

(define (print-static-keywords entries)
  (if (null? entries)
      0
      (let ((lab (cdr (car entries))))
        (display "%static_keyword =l add ")
        (display lab)
        (display ", 5")
        (newline)
        (display "%canon_keyword =l call $npl_intern_static_keyword(l %static_keyword)")
        (newline)
        (display "storel %canon_keyword, ")
        (display (sym-slot-label lab))
        (newline)
        (print-static-keywords (cdr entries)))))

(define (print-static-sym-patches entries)
  (if (null? entries)
      0
      (let* ((entry (car entries))
             (target (car entry))
             (offset (car (cdr entry)))
             (slot (cdr (cdr entry))))
        (display "%patch_val =l loadl ")
        (display slot)
        (newline)
        (if (= offset 0)
            (begin
              (display "storel %patch_val, ")
              (display target)
              (newline))
            (begin
              (display "%patch_ptr =l add ")
              (display target)
              (display ", ")
              (display (number->string offset))
              (newline)
              (display "storel %patch_val, %patch_ptr")
              (newline)))
        (print-static-sym-patches (cdr entries)))))

(define (dump-and-print)
  ; Top-level forms are flushed incrementally. Only symbol and root
  ; registration and runtime initializer code remain until their function
  ; can be emitted.
  (emit-primitive-wrappers (rev (cell-get PRIMITIVE-VALUES)))
  (flush-code-buffers)
  (let ((roots (rev (cell-get GLOBAL-ROOTS)))
        (descs (rev (cell-get DEBUG-DESCS))))
    (print-global-roots-table roots)
    (print-debug-desc-table "main" descs)
    (display "function l $npl_global_inits() {")
    (newline)
    (display "@start")
    (newline)
    (print-nplm-dep-inits)
    (print-static-symbols (rev (cell-get SYMS)))
    (print-static-keywords (rev (cell-get KEYWORDS)))
    (print-static-sym-patches (rev (cell-get STATIC-SYM-PATCHES)))
    (print-global-roots roots)
    (print-debug-desc-reg "main" descs)
  (if (= (cell-get HAS-INIT) 7)
      (print-lines (rev (cell-get INIT-BUF)))
      0)
    (display "ret 2")
    (newline)
    (display "}")
    (newline)))

(define (print-lines xs)
  (if (null? xs)
      0
      (begin (display (car xs)) (newline) (print-lines (cdr xs)))))

(define (compile-to-mir path)
  (let ((raw-forms
          (expand-includes (parse-source-file path)
                           (path-dir path)
                           (cons path ()))))
    (let ((core
            (arity-specialize-program
              (lower-program
                (expand-source-program raw-forms (path-dir path))))))
      (mir-verify-module!
        (mir-optimize-module
          (mir-lower-program "main" core))))))

(define (emit-mir path port)
  (mir-print-module (compile-to-mir path) port))

(define (emit-program path)
  (reset-string-literals!)
  (let ((lowered (mir-module-to-core (compile-to-mir path))))
      (direct-calls-analyze! lowered)
      (let ((forms (control-program (reachable-forms lowered))))
        (debug-reset!)
        (pass-register-globals forms)
        (pass-register-functions forms)
        (register-external-nplm-symbols!)
        ; T1: the executable owns both direct-entry slots in EVERY link mode.
        ; npl_stack_limit is a `thread data` TLS slot (one per OS thread);
        ; npl_opaque_zero stays a process-wide immutable zero.  The runtime
        ; declares both extern in npl.h and native packages reach the same
        ; slots, so static, shared, and npli builds have one identity and the
        ; backend has no link-mode special case here.  C-only harnesses link
        ; runtime/standalone-slots.c instead.
        (data-line "export thread data $npl_stack_limit = { l 0 }")
        (data-line "export thread data $npl_exec_ctx = { l 0 }")
        (data-line "export data $npl_opaque_zero = { l 0 }")
        ; T1.3: one process-wide world-stop flag read by generated polls.
        ; The coordinator sets it when a collection asks mutators to publish
        ; their context and park; a plain global load keeps the fast path to
        ; one instruction (QBE does not hoist it out of a loop).
        (data-line "export data $npl_gc_stop_requested = { l 0 }")
        (emit-all-forms forms)
        (dump-and-print))))

(define (emit-all-forms forms)
  (if (null? forms)
      0
      (begin
        (emit-top-level (car forms))
        (flush-code-buffers)
        (emit-all-forms (cdr forms)))))

; ---------------- direct entries of lambdas (design-calls C3) ----------------
;
; $<name>_d(l %npl_env, l %npl_p0, ...): the direct entry of a lambda whose
; body is direct-safe. %npl_env is the closure, as for its CPS function
; $<name>, which is the stack-limit fallback. The body is emitted as a
; function's direct entry is, with the captures loaded first; it never
; jumps to itself (a lambda's self call goes through a captured variable).
(define (emit-lambda-direct-entry name params body captures)
  (let ((saved-mode (cell-get CURBUF)) (saved-local (cell-get LOCAL-BUF))
        (saved-self (cell-get SELF-FUNCTION))
        (saved-cells (cell-get LOCAL-LOOP-CELLS))
        (saved-direct (cell-get DIRECT-ENTRY))
        (saved-roots (cell-get DIRECT-SAVED-ROOTS))
        (saved-ctx (cell-get CURRENT-EXEC-CTX))
        (saved-captured (cell-get CAPTURED-NAMES))
        (ops (direct-param-ops params 0)) (slot (new-tmp)))
    (cell-set! LOCAL-BUF ())
    (cell-set! LOCAL-LOOP-CELLS ())
    (cell-set! CAPTURED-NAMES (collect-captured-list body ()))
    (cell-set! CURBUF "X")
    (cell-set! SELF-FUNCTION #f)
    (cell-set! CURRENT-EXEC-CTX #f)
    (func-line
      (string-append "function l $" name "_d(l %npl_env"
                     (if (null? ops) "" (string-append ", " (args-join ops)))
                     ") {"))
    (func-line "@start")
    (let ((capture-env (bind-captures captures 0 ()))
          (temps (direct-param-temps ops))
          (nops (if (null? ops) 1 (length ops)))
          ; A nested direct lambda with neither parameters nor captures holds
          ; nothing but %npl_env, which is #f there: registering a root slot
          ; for it would cost an alloc8 and three runtime calls per entry.
          (rooted (if (if (null? params) (null? captures) #f)
                      #f
                      (direct-params-plain? params))))
      (let ((env-slot (if rooted (new-tmp) #f))
            (frame-base (if rooted (new-tmp) #f))
            (frame-end (if rooted (new-tmp) #f))
            (saved-lam-roots (if rooted (new-tmp) #f))
            (nroots (+ 1 (length ops))))
        (if rooted
            (begin
              (func-line (string-append frame-base " =l alloc8 "
                                        (number->string (* 8 (+ nroots nops)))))
              (func-line (string-append slot " =l add " frame-base ", "
                                        (number->string (* 8 nroots))))
              (func-line (string-append frame-end " =l add " frame-base ", "
                                        (number->string (* 8 (+ nroots nops)))))
              (direct-root-slice-lines frame-base (cons env-slot temps) 0))
            (func-line
              (string-append slot " =l alloc8 " (number->string (* 8 nops)))))
        (let ((prologue (cell-get LOCAL-BUF)))
          (cell-set! LOCAL-BUF ())
          (emit-stack-guard (string-append "$" name) "%npl_env" ops slot #f)
          (let ((guard (cell-get LOCAL-BUF)))
            (cell-set! LOCAL-BUF prologue)
            (cell-set! DIRECT-ENTRY #t)
            (if rooted
                (begin
                  (cell-set! DIRECT-SAVED-ROOTS saved-lam-roots)
                  (let ((env (bind-direct-root-slots params temps capture-env)))
                    (emit-hoisted-body #f params #f body env
                      (lambda (jumps)
                        (direct-root-init-lines
                          (cons env-slot temps)
                          (cons "%npl_env" ops)
                          saved-lam-roots frame-base frame-end guard))
                      #t))
                  (cell-set! DIRECT-SAVED-ROOTS #f))
                (begin
                  (cell-set! DIRECT-SAVED-ROOTS #f)
                  (emit-lambda-direct-body params body temps capture-env
                    (lambda (jumps)
                      (append (direct-param-lines temps ops #f) guard)))))
            (func-line "}")))))
    (print-lines (rev (cell-get DATA-BUF)))
    (cell-set! DATA-BUF ())
    (print-lines (rev (cell-get LOCAL-BUF)))
    (cell-set! LOCAL-BUF saved-local)
    (cell-set! LOCAL-LOOP-CELLS saved-cells)
    (cell-set! SELF-FUNCTION saved-self)
    (cell-set! DIRECT-ENTRY saved-direct)
    (cell-set! DIRECT-SAVED-ROOTS saved-roots)
    (cell-set! CURRENT-EXEC-CTX saved-ctx)
    (cell-set! CAPTURED-NAMES saved-captured)
    (cell-set! CURBUF saved-mode)))

(define (emit-lambda-direct-body params body temps capture-env guard)
  (let ((prologue (current-buffer)))
    (set-current-buffer! ())
    (let ((env (bind-direct-params params temps capture-env)))
      (let ((cells (current-buffer)))
        (let ((allocs (body-lines cells #t))
              (inits (body-lines cells #f)))
          (set-current-buffer! (append allocs prologue))
          (emit-hoisted-body #f params #f body env
            (lambda (jumps) (append inits (guard jumps)))
            #t))))))
