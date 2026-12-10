; Lexical environments, capture analysis, and closure construction.

; ---------------- expression emission ----------------

; A binding entry is (name kind . op):
;   #f -> immutable SSA value (op is SSA temp)
;   #t -> heap cell (op is tagged NplPair cell)
;   2  -> stack slot (op is alloc8 8 address, uncaptured local set! target)
(define (env-extend env nm cell-op) (cons (cons nm (cons #t cell-op)) env))
(define (env-extend-slot env nm slot-op) (cons (cons nm (cons 2 slot-op)) env))
(define (env-extend-value env nm value)
  (cons (cons nm (cons #f value)) env))
(define (env-entry-kind entry) (car (cdr entry)))
(define (env-entry-cell? entry) (eq? (car (cdr entry)) #t))
(define (env-entry-slot? entry) (eq? (car (cdr entry)) 2))
(define (env-entry-op entry) (cdr (cdr entry)))

(define (env-entry env nm)
  (if (null? env)
      #f
      (if (string=? (car (car env)) nm)
          (car env)
          (env-entry (cdr env) nm))))

; Cell operand for writes; "" when the name is not lexically bound.
(define (env-lookup env nm)
  (let ((entry (env-entry env nm)))
    (if entry
        (if (env-entry-cell? entry)
            (env-entry-op entry)
            (fatal (string-append "internal: write to non-cell " nm)))
        "")))

; Write value to a lexical binding (heap cell or stack slot); returns #t if
; lexically bound, #f if free (caller writes global).
(define (env-write! env nm value)
  (let ((entry (env-entry env nm)))
    (if entry
        (begin
          (cond
            ((env-entry-cell? entry) (write-cell-op (env-entry-op entry) value))
            ((env-entry-slot? entry)
             (func-line (string-append "storel " value ", " (env-entry-op entry))))
            (else (fatal (string-append "internal: write to immutable " nm))))
          #t)
        #f)))

; Value operand for reads; "" when the name is not lexically bound.
(define (env-read env nm)
  (let ((entry (env-entry env nm)))
    (if entry
        (cond
          ((env-entry-cell? entry) (read-cell-op (env-entry-op entry)))
          ((env-entry-slot? entry)
           (let ((val (new-tmp)))
             (func-line (string-append val " =l loadl " (env-entry-op entry)))
             val))
          (else (env-entry-op entry)))
        "")))

; Collect names from a core form. The walk follows core node shapes so bare
; integer arguments are never mistaken for node tags, and it never enters
; literal data, which may be circular (datum labels). Unknown nodes are walked
; as expression lists. With refs #f it collects set! targets; with refs #t it
; also collects every variable reference. Both results over-approximate (they
; ignore shadowing), which is the safe direction for cell allocation and
; closure capture: an assigned variable never loses its cell and a referenced
; variable is never left uncaptured.
(define (core-names-list es refs acc)
  (if (pair-shape? es)
      (core-names-list (cdr es) refs (core-names (car es) refs acc))
      acc))

(define (core-names-bindings bs refs acc)
  (if (pair-shape? bs)
      (core-names-bindings
        (cdr bs) refs
        (if (pair-shape? (car bs))
            (core-names (cdr (car bs)) refs acc)
            acc))
      acc))

(define (core-names e refs acc)
  (if (not (pair-shape? e))
      acc
      (if (not (number? (car e)))
          (core-names-list e refs acc)
          (case (car e)
            ((100) (if refs (cons (cdr e) acc) acc))
            ((101 102 103 104 108 109 110 204) acc)
            ((200) (core-names (car (cdr (cdr e))) refs acc))
            ((211 212) (core-names-list (car (cdr (cdr e))) refs acc))
            ; (224 lambda): the wrapped continuation lambda's names.
            ((224) (core-names (car (cdr e)) refs acc))
            ; (219 cps-lambda params body): the CPS lambda's names.
            ((219) (core-names (car (cdr e)) refs acc))
            ; (223 head arguments continuation): a closure call site.
            ((223)
             (core-names (car (cdr e)) refs
               (core-names-list (car (cdr (cdr e))) refs
                 (core-names (car (cdr (cdr (cdr e)))) refs acc))))
            ((214 220 221 222)
             (core-names-list
               (car (cdr (cdr e))) refs
               (core-names-bindings (car (cdr e)) refs acc)))
            ((217)
             (core-names
               (car (cdr (cdr e))) refs
               (if (sym-atom? (car (cdr e)))
                   (cons (cdr (car (cdr e))) acc)
                   acc)))
            (else (core-names-list (cdr e) refs acc))))))

(define (collect-assigned e acc) (core-names e #f acc))

; Collect all variable names referenced inside any nested lambda (212/219)
; within a form or expression list. Over-approximates (ignores shadowing) so
; no variable captured by a closure ever gets a stack slot.
(define (collect-captured-list es acc)
  (if (pair-shape? es)
      (collect-captured-list (cdr es) (collect-captured-expr (car es) acc))
      acc))

(define (collect-captured-bindings bs acc)
  (if (pair-shape? bs)
      (collect-captured-bindings
        (cdr bs)
        (if (pair-shape? (car bs))
            (collect-captured-expr (cdr (car bs)) acc)
            acc))
      acc))

(define (collect-captured-expr e acc)
  (if (not (pair-shape? e))
      acc
      (if (not (number? (car e)))
          (collect-captured-list e acc)
          (case (car e)
            ((100 101 102 103 104 108 109 110 204) acc)
            ((200) (collect-captured-expr (car (cdr (cdr e))) acc))
            ((211 218) (collect-captured-list (car (cdr (cdr e))) acc))
            ((212) (core-names-list (car (cdr (cdr e))) #t acc))
            ((219)
             (core-names (car (cdr e)) #t
               (core-names-list (car (cdr (cdr (cdr e)))) #t acc)))
            ((224) (collect-captured-expr (car (cdr e)) acc))
            ((223)
             (collect-captured-expr (car (cdr e))
               (collect-captured-list (car (cdr (cdr e)))
                 (collect-captured-expr (car (cdr (cdr (cdr e)))) acc))))
            ((214 220 221 222)
             (collect-captured-list
               (car (cdr (cdr e)))
               (collect-captured-bindings (car (cdr e)) acc)))
            ((217) (collect-captured-expr (car (cdr (cdr e))) acc))
            (else (collect-captured-list (cdr e) acc))))))

(define (assigned-name? nm names)
  (if (null? names)
      #f
      (if (string=? nm (car names)) #t (assigned-name? nm (cdr names)))))

(define (make-slot-op value)
  (let ((slot (new-tmp)))
    (emit-alloc8 slot "8")
    (func-line (string-append "storel " value ", " slot))
    slot))

; Bind an initialized variable:
;   - unassigned -> immutable SSA value
;   - assigned & captured by a nested lambda -> heap cell
;   - assigned & uncaptured -> QBE stack slot (zero heap alloc, no barrier)
(define (env-bind env nm value)
  (if (assigned-name? nm (cell-get ASSIGNED-NAMES))
      (if (assigned-name? nm (cell-get CAPTURED-NAMES))
          (env-extend env nm (make-cell-op value))
          (env-extend-slot env nm (make-slot-op value)))
      (env-extend-value env nm value)))

(define (env-name-seen? name seen)
  (if (null? seen)
      #f
      (if (string=? name (car seen))
          #t
          (env-name-seen? name (cdr seen)))))

; Innermost visible bindings whose names the lambda body may reference.
(define (lambda-captures env body)
  (let ((referenced (core-names-list body #t ())))
    (captured-entries env referenced ())))

(define (captured-entries env referenced seen)
  (if (null? env)
      ()
      (let ((entry (car env)))
        (if (env-name-seen? (car entry) seen)
            (captured-entries (cdr env) referenced seen)
            (if (env-name-seen? (car entry) referenced)
                (cons entry
                      (captured-entries (cdr env) referenced
                                        (cons (car entry) seen)))
                (captured-entries (cdr env) referenced
                                  (cons (car entry) seen)))))))

(define (variadic-parameters? params)
  (if (pair-shape? params)
      (if (number? (car params)) (= (car params) 230) #f)
      #f))

(define (variadic-fixed-parameters params) (car (cdr params)))
(define (variadic-rest-parameter params) (car (cdr (cdr params))))
(define (variadic-continuation-parameter params)
  (car (cdr (cdr (cdr params)))))

(define (parameter-arity params)
  (if (variadic-parameters? params)
      (- 0 (+ (count-up (variadic-fixed-parameters params) 0) 2))
      (count-up params 0)))

(define (load-argv index)
  (let ((address
          (if (= index 0)
              "%npl_argv"
              (let ((slot (new-tmp)))
                (func-line
                  (string-append slot " =l add %npl_argv, "
                                 (number->string (* index 8))))
                slot))))
    (let ((value (new-tmp)))
      (func-line (string-append value " =l loadl " address))
      value)))

(define (load-last-argv)
  (let ((last (new-tmp)))
    (func-line (string-append last " =l sub %npl_argc, 1"))
    (let ((offset (new-tmp)))
      (func-line (string-append offset " =l mul " last ", 8"))
      (let ((address (new-tmp)))
        (func-line
          (string-append address " =l add %npl_argv, " offset))
        (let ((value (new-tmp)))
          (func-line (string-append value " =l loadl " address))
          value)))))

(define (bind-variadic-params params env)
  (let ((fixed (variadic-fixed-parameters params)))
    (let ((rest-value (new-tmp)))
      ; Validate argc via npl_rest_arguments before reading fixed argv slots.
      (func-line
        (string-append rest-value
          " =l call $npl_rest_arguments(l %npl_argc, l %npl_argv, l "
          (number->string (count-up fixed 0)) ", l 1)"))
      (let ((fixed-env (bind-generic-params fixed 0 env))
            (continuation-value (load-last-argv)))
        (env-bind
          (env-bind fixed-env
            (cdr (variadic-rest-parameter params)) rest-value)
          (cdr (variadic-continuation-parameter params))
          continuation-value)))))

(define (bind-generic-params params index env)
  (if (variadic-parameters? params)
      (bind-variadic-params params env)
      (if (null? params)
          env
          (let ((value (load-argv index)))
            (bind-generic-params
              (cdr params) (+ index 1)
              (env-bind env (cdr (car params)) value))))))

; A lambda's environment is its flat closure (runtime npl_make_flat_closure):
; capture i is the word at byte 48 + 8i of NplClosure, and %npl_env carries
; pointer tag 1. Only this lambda's creation site builds closures for its
; function, so the layout needs no check.
(define (capture-offset index) (number->string (+ 47 (* index 8))))
; NplClosure.direct, as an offset from the tagged closure pointer.
(define CLOSURE-DIRECT-OFFSET "39")

(define (bind-captures captures index env)
  (if (null? captures)
      env
      (let ((address (new-tmp)) (binding (new-tmp)))
        (func-line
          (string-append address " =l add %npl_env, " (capture-offset index)))
        (func-line (string-append binding " =l loadl " address))
        ; A captured cell stays shared; a captured value is copied.
        (bind-captures
          (cdr captures) (+ index 1)
          (cons (cons (car (car captures))
                      (cons (env-entry-cell? (car captures)) binding))
                env)))))

(define (capture-ops captures)
  (if (null? captures)
      ()
      (begin
        (if (env-entry-slot? (car captures))
            (fatal (string-append "internal: stack slot captured: "
                                  (car (car captures))))
            0)
        (cons (env-entry-op (car captures)) (capture-ops (cdr captures))))))

(define (emit-flat-closure name params captures)
  (let ((ops (capture-ops captures)))
    (let ((argv (argv-op ops)) (closure (new-tmp)))
      (func-line
        (string-append closure " =l call $npl_make_flat_closure(l $" name
                       ", l " (number->string (parameter-arity params))
                       ", l " (number->string (count-up ops 0))
                       ", l " argv ")"))
      closure)))

(define (emit-lambda e env) (emit-named-lambda e env #f))

; (219 cps-lambda params direct-body) (frontend direct-calls.scm): the CPS
; lambda's closure, with the direct entry stored in it.
(define (emit-direct-lambda e env)
  ; The CPS lambda takes the next number; lambdas nested in it come after.
  ; The direct entry loads the same captures, in the same order.
  (let ((name (lambda-symbol (+ 1 (cell-get LAMBDA-N)))))
    (let ((closure (emit-lambda (car (cdr e)) env)))
      (emit-lambda-direct-entry name (car (cdr (cdr e)))
        (car (cdr (cdr (cdr e))))
        (lambda-captures env (car (cdr (cdr (car (cdr e)))))))
      (let ((slot (new-tmp)))
        (func-line (string-append slot " =l add " closure ", "
                                  CLOSURE-DIRECT-OFFSET))
        (func-line (string-append "storel $" name "_d, " slot)))
      closure)))

(define (lambda-symbol n) (string-append "_lambda_" (number->string n)))

; A named loop's lambda (self-name, from bindings.scm) may jump to itself
; when its parameters are fixed and unassigned and it captures its name.
(define (self-lambda-entry self-name params capture-env)
  (if (not self-name)
      #f
      (if (self-loop-eligible-params? params)
          (env-entry capture-env self-name)
          #f)))

(define (emit-lambda-body self-name params body capture-env)
  (let ((body-env (bind-generic-params params 0 capture-env))
        (entry (self-lambda-entry self-name params capture-env)))
    (if entry
        (emit-self-loop-body self-name params entry body body-env)
        (emit-tail-body body body-env))))

(define (emit-named-lambda e env self-name)
  (let ((params (car (cdr e))))
    (let ((body (car (cdr (cdr e)))))
      (let ((captures (lambda-captures env body)))
        (cell-set! LAMBDA-N (+ 1 (cell-get LAMBDA-N)))
        (let ((name (lambda-symbol (cell-get LAMBDA-N))))
          (let ((saved-mode (cell-get CURBUF)))
            (let ((saved-local (cell-get LOCAL-BUF))
                  (saved-self (cell-get SELF-FUNCTION))
                  (saved-cells (cell-get LOCAL-LOOP-CELLS))
                  (saved-direct (cell-get DIRECT-ENTRY))
                  (saved-captured (cell-get CAPTURED-NAMES)))
              (cell-set! LOCAL-BUF ())
              (cell-set! LOCAL-LOOP-CELLS ())
              (cell-set! CAPTURED-NAMES (collect-captured-list body ()))
              (cell-set! CURBUF "X")
              ; A lambda is its own C function: a call to the enclosing
              ; top-level function from it is never a direct self jump, and
              ; its body is CPS even inside a direct entry.
              (cell-set! SELF-FUNCTION #f)
              (cell-set! DIRECT-ENTRY #f)
              (func-line
                (string-append "function l $" name
                               "(l %npl_env, l %npl_argc, l %npl_argv) {"))
              (func-line "@start")
              (emit-lambda-body self-name params body
                                (bind-captures captures 0 ()))
              (func-line "}")
              (print-lines (rev (cell-get DATA-BUF)))
              (cell-set! DATA-BUF ())
              (print-lines (rev (cell-get LOCAL-BUF)))
              (cell-set! LOCAL-BUF saved-local)
              (cell-set! LOCAL-LOOP-CELLS saved-cells)
              (cell-set! SELF-FUNCTION saved-self)
              (cell-set! DIRECT-ENTRY saved-direct)
              (cell-set! CAPTURED-NAMES saved-captured)
              (cell-set! CURBUF saved-mode)
              (emit-flat-closure name params captures))))))))
