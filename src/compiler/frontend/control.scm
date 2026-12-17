; Whole-program CPS conversion for the evolving full compiler.
;
; Primitive operations remain synchronous. Every source procedure receives an
; explicit final continuation argument, and every source procedure/closure call
; is emitted in tail position. Generated continuation lambdas are ordinary heap
; closures whose bodies are already in CPS.

(define CONTROL-NEXT-NAME (cell 0))

(define (control-fresh-name prefix)
  (cell-set! CONTROL-NEXT-NAME (+ 1 (cell-get CONTROL-NEXT-NAME)))
  (string-append prefix (number->string (cell-get CONTROL-NEXT-NAME))))

(define (control-symbol name) (cons 100 name))

(define (control-tagged? expression tag)
  (if (pair-shape? expression)
      (if (number? (car expression)) (= (car expression) tag) #f)
      #f))

;; Registered intrinsics (backend/primitives.scm) evaluate synchronously and
;; stay outside CPS, except apply, which transfers control (tail call).
; A registered intrinsic or a public numeric alias exported by a standard
; library is synchronous: it never receives a continuation, so it may be
; evaluated in place. Aliases keep the library procedure for operand sets the
; inline fixnum operation does not cover; see numeric.scm.
(define (control-stack-intrinsic-name? name)
  (cond
    ((string=? name "%stack-cons") #t)
    ((string=? name "%stack-vector") #t)
    ((string=? name "%stack-record") #t)
    ((string=? name "%stack-free") #t)
    (else #f)))

(define (control-primitive-name? name)
  (if (string=? name "apply")
      #f
      (if (control-stack-intrinsic-name? name)
          #t
          (if (primitive-row name)
              #t
              (> (string-length (numeric-alias-primitive-name name)) 0)))))

(define (control-primitive-head? head)
  (if (sym-atom? head)
      (control-primitive-name? (cdr head))
      #f))

; A call of a declared C primitive whose result is values is not simple: it
; sends its result to a continuation, which checks for one value where one
; is required, as npli does.
(define (control-single-value-row? row)
  (if row (not (primitive-row-multiple-values? row)) #t))

(define (control-single-value-primitive-head? head)
  (if (control-primitive-head? head)
      (control-single-value-row? (primitive-row (cdr head)))
      #f))

(define (control-simple-list? expressions)
  (if (null? expressions)
      #t
      (if (control-simple? (car expressions))
          (control-simple-list? (cdr expressions))
          #f)))

(define (control-simple? expression)
  (cond
    ((number? expression) #t)
    ((null? expression) #t)
    ((not (pair-shape? expression)) #f)
    ((not (number? (car expression)))
     (if (control-synchronous-call? expression)
         (control-simple-list? (cdr expression))
         #f))
    ((= (car expression) 212) #t)
    ((= (car expression) 100) #t)
    ((= (car expression) 101) #t)
    ((= (car expression) 102) #t)
    ((= (car expression) 103) #t)
    ((= (car expression) 104) #t)
    ((= (car expression) 108) #t)
    ((= (car expression) 109) #t)
    ((= (car expression) 110) #t)
    ((= (car expression) 204) #t)
    ((= (car expression) 205) #t)
    ; A continuation expression already in CPS (control-segment) has no
    ; control effect of its own and can stay embedded in a value position.
    ((= (car expression) 224) #t)
    (else #f)))

(define (control-transform-simple-list expressions)
  (if (null? expressions)
      ()
      (cons (control-transform-simple (car expressions))
            (control-transform-simple-list (cdr expressions)))))

(define (control-transform-symbol expression)
  (if (control-transfer-name? (cdr expression))
      (control-transform-lambda (control-transfer-procedure (cdr expression)))
      expression))

;; Control-transfer operators are CPS special forms, not runtime
;; primitives. Used as values (for example (map values xs) or
;; (call/cc procedure?)), each becomes a procedure that applies the operator:
;; (lambda args (apply name args)), with apply spreading the arguments into
;; the operator's own CPS form.
(define (control-transfer-name? name)
  (if (string=? name "values") #t
      (if (string=? name "call-with-values") #t
          (if (string=? name "call/cc") #t
              (if (string=? name "call-with-current-continuation") #t
                  (if (string=? name "dynamic-wind") #t
                      (if (string=? name "with-exception-handler") #t
                          (if (string=? name "raise") #t
                              (if (string=? name "raise-continuable") #t
                                  (if (string=? name "virtual-thread-yield!") #t
                                      (string=? name "virtual-thread-block!")))))))))))

(define (control-transfer-params count acc)
  (if (= count 0)
      (rev acc)
      (control-transfer-params
        (- count 1)
        (cons (control-symbol (control-fresh-name "_npl_arg_")) acc))))

(define (control-transfer-procedure name)
  (if (string=? name "values")
      (let ((arguments (control-symbol (control-fresh-name "_npl_arguments_"))))
        (cons 212
          (cons arguments
            (cons
              (cons (cons (control-symbol "npl_list_to_values")
                          (cons arguments ()))
                    ())
              ()))))
      (let ((params (control-transfer-params (control-transfer-arity name) ())))
        (cons 212
          (cons params
            (cons
              (cons (cons (control-symbol name) params) ())
              ()))))))

(define (control-transfer-arity name)
  (if (string=? name "dynamic-wind") 3
      (if (string=? name "call-with-values") 2
          (if (string=? name "with-exception-handler") 2
              (if (string=? name "virtual-thread-yield!") 0 1)))))

(define (control-transform-simple expression)
  (cond
    ((number? expression) expression)
    ((null? expression) expression)
    ((not (number? (car expression)))
     (cons (control-transform-simple (car expression))
           (control-transform-simple-list (cdr expression))))
    ((= (car expression) 100) (control-transform-symbol expression))
    ((= (car expression) 212) (control-transform-lambda expression))
    ((= (car expression) 213)
     (cons 213 (control-transform-simple-list (cdr expression))))
    ((= (car expression) 224) expression)
    (else expression)))

; An if test that is itself an if of simple parts ((if (and a b) ...)) is
; evaluated in place as a value (backend emit-if). Converting it like any
; non-simple test would send the continuation, the whole if, to both of
; its branches; control-send inlines it there, so each such test doubled
; the code after it (match clauses chain them: exponential).
(define (control-simple-test? expression)
  (if (control-simple? expression)
      #t
      (if (pair-shape? expression)
          (if (number? (car expression))
              (if (= (car expression) 213)
                  (if (control-simple-test? (car (cdr expression)))
                      (if (control-simple-test? (car (cdr (cdr expression))))
                          (control-simple-test?
                            (car (cdr (cdr (cdr expression)))))
                          #f)
                      #f)
                  #f)
              #f)
          #f)))

(define (control-raw-continuation parameter body)
  (cons 212
        (cons (cons (control-symbol parameter) ())
              (cons (cons body ()) ()))))

; A single-value continuation checks its argument and rebinds it with a let
; that shadows the parameter. Assigning the parameter instead would make it
; a set! target, which the backend gives a heap cell on every call
; (backend/environment.scm env-bind).
(define (control-continuation parameter body)
  (control-raw-continuation
    parameter
    (cons 214
      (cons
        (cons (cons (control-symbol parameter)
                    (cons (control-symbol "npl_expect_one")
                          (cons (control-symbol parameter) ())))
              ())
        (cons (cons body ()) ())))))

; Sending a value to a continuation written as a one-parameter lambda (the
; rest of the enclosing evaluation) binds it with a let instead: the lambda
; would otherwise become a closure, built and called through the
; trampoline once per evaluation (map: two closures per element).
(define (control-send continuation value)
  (if (control-inline-continuation? continuation)
      (cons 214
        (cons (cons (cons (car (car (cdr continuation))) value) ())
          (cons (car (cdr (cdr continuation))) ())))
      (cons continuation (cons value ()))))

(define (control-inline-continuation? continuation)
  (if (pair-shape? continuation)
      (if (number? (car continuation))
          (if (= (car continuation) 212)
              (let ((formals (car (cdr continuation))))
                (if (pair-shape? formals)
                    (if (sym-atom? (car formals)) (null? (cdr formals)) #f)
                    #f))
              #f)
          #f)
      #f))

(define (control-append-one values value)
  (if (null? values)
      (cons value ())
      (cons (car values)
            (control-append-one (cdr values) value))))

(define (control-proper-formals? formals)
  (if (null? formals)
      #t
      (if (pair-shape? formals)
          (control-proper-formals? (cdr formals))
          #f)))

(define (control-fixed-formals formals)
  (if (sym-atom? formals)
      ()
      (if (pair-shape? formals)
          (cons (car formals) (control-fixed-formals (cdr formals)))
          ())))

(define (control-rest-formal formals)
  (if (sym-atom? formals)
      formals
      (if (pair-shape? formals)
          (control-rest-formal (cdr formals))
          formals)))

(define (control-add-continuation-formal formals continuation)
  (if (control-proper-formals? formals)
      (control-append-one formals continuation)
      (cons 230
        (cons (control-fixed-formals formals)
          (cons (control-rest-formal formals)
            (cons continuation ()))))))

(define (control-evaluate-list expressions values finish)
  (if (null? expressions)
      (finish (rev values))
      (if (control-simple? (car expressions))
          (control-evaluate-list
            (cdr expressions)
            (cons (control-transform-simple (car expressions)) values)
            finish)
          (let ((temporary (control-fresh-name "_npl_value_")))
            (control-cps-expression
              (car expressions)
              (control-continuation
                temporary
                (control-evaluate-list
                  (cdr expressions)
                  (cons (control-symbol temporary) values)
                  finish)))))))

(define (control-cps-primitive application continuation)
  (control-evaluate-list
    (cdr application) ()
    (lambda (arguments)
      (control-send
        continuation
        (cons (car application) arguments)))))

;; A procedure value that a control form applies in CPS (with an extra
;; continuation argument). A primitive name there means the primitive's
;; closure, not an inline primitive call, so it is wrapped in a lambda that
;; calls it with its own arguments.
(define (control-procedure-value value)
  (if (if (sym-atom? value) (control-primitive-name? (cdr value)) #f)
      (let ((argument (control-symbol (control-fresh-name "_npl_argument_"))))
        (control-transform-lambda
          (cons 212
            (cons (cons argument ())
              (cons (cons (cons value (cons argument ())) ()) ())))))
      value))

(define (control-thunk-value value)
  (if (if (sym-atom? value) (control-primitive-name? (cdr value)) #f)
      (control-transform-lambda
        (cons 212 (cons () (cons (cons (cons value ()) ()) ()))))
      value))

; A call of a closure value with a literal continuation is marked for the
; backend's direct-entry fast path (direct-calls.scm
; control-closure-call-site?).
(define (control-cps-known-call head arguments continuation)
  (control-evaluate-list
    arguments ()
    (lambda (values)
      (if (control-closure-call-site? head continuation)
          (cons 223 (cons head (cons values (cons continuation ()))))
          (cons head
                (control-append-one values
                                    (control-segment continuation)))))))

(define (control-values-call values)
  (cons (control-symbol "npl_make_values") values))

(define (control-cps-values application continuation)
  (control-evaluate-list
    (cdr application) ()
    (lambda (values)
      (control-send continuation (control-values-call values)))))

(define (control-values-collector consumer continuation)
  (let ((packed-name (control-fresh-name "_npl_values_")))
    (control-raw-continuation
      packed-name
      (cons (control-symbol "_npl_values_dispatch")
        (cons consumer
          (cons continuation
            (cons (control-symbol packed-name) ())))))))

;; (apply f a ... list): evaluate every operand, then let the runtime spread
;; the final list into a tail call of f with the continuation appended.
; Too few operands is a runtime error (npl_apply_tail raises a catchable
; error object), as for any other procedure call.
(define (control-cps-apply application continuation)
  (control-evaluate-list
    (cdr application) ()
    (lambda (values)
      (cons (control-symbol "_npl_apply")
        (cons (control-segment continuation) values)))))

(define (control-cps-call-with-values application continuation)
  (if (not (= (count-up (cdr application) 0) 2))
      (fatal "call-with-values needs producer and consumer"))
  (control-evaluate-list
    (cdr application) ()
    (lambda (procedures)
      (let ((segment-name (control-fresh-name "_npl_values_k_")))
        (core-single-let
          (cons (control-symbol segment-name)
                (control-segment continuation))
          (cons (control-thunk-value (car procedures))
            (cons
              (control-segment
                (control-values-collector
                  (car (cdr procedures)) (control-symbol segment-name)))
              ())))))))

; T2b: virtual-thread-yield! is a scheduler safepoint, not a call/cc. It
; hands the RAW current CPS continuation to the runtime and stops the current
; trampoline; the backend emits `call $npl_vthread_park(l K); ret 2` with no
; tail request. A call/cc wrapper would be wrong here: resuming it would run
; dynamic-wind before/after thunks, which a scheduler yield must not do.
(define (control-vthread-yield-name? head)
  (if (sym-atom? head)
      (string=? (cdr head) "virtual-thread-yield!")
      #f))

(define (control-cps-vthread-yield application continuation)
  (if (not (= (count-up (cdr application) 0) 0))
      (fatal "virtual-thread-yield! needs no arguments"))
  (cons (control-symbol "_npl_vthread_park")
        (cons continuation ())))

; T2b: virtual-thread-block! parks the virtual thread until a synchronous
; blocking thunk has run on a helper worker. Like yield it hands over the RAW
; CPS continuation; unlike yield it does not immediately re-enqueue, the helper
; re-enqueues with the work result. Outside a virtual thread the runtime runs
; the thunk synchronously.
(define (control-vthread-block-name? head)
  (if (sym-atom? head)
      (string=? (cdr head) "virtual-thread-block!")
      #f))

(define (control-cps-vthread-block application continuation)
  (if (not (= (count-up (cdr application) 0) 1))
      (fatal "virtual-thread-block! needs one thunk"))
  (control-evaluate-list
    (cdr application) ()
    (lambda (works)
      (cons (control-symbol "_npl_vthread_await")
        (cons (car works)
          (cons continuation ()))))))

(define (control-cps-dynamic-wind application continuation)
  (if (not (= (count-up (cdr application) 0) 3))
      (fatal "dynamic-wind needs before, thunk, and after"))
  (control-evaluate-list
    (cdr application) ()
    (lambda (procedures)
      (let ((before (control-thunk-value (car procedures))))
        (let ((thunk (control-thunk-value (car (cdr procedures)))))
          (let ((after (control-thunk-value (car (cdr (cdr procedures))))))
            (let ((frame-name (control-fresh-name "_npl_wind_frame_")))
              (let ((before-name (control-fresh-name "_npl_before_value_")))
                (let ((body-name (control-fresh-name "_npl_body_values_")))
                  (let ((after-name
                          (control-fresh-name "_npl_after_value_")))
                    (let ((after-continuation
                            (control-raw-continuation
                              after-name
                              (control-send
                                continuation
                                (control-symbol body-name)))))
                      (let ((body-continuation
                              (control-raw-continuation
                                body-name
                                (cons 216
                                  (cons
                                    (cons (control-symbol "npl_wind_pop")
                                      (cons (control-symbol frame-name) ()))
                                    (cons
                                      (cons after
                                        (cons (control-segment
                                                after-continuation)
                                              ()))
                                      ()))))))
                        (let ((before-continuation
                                (control-raw-continuation
                                  before-name
                                  (core-single-let
                                    (cons (control-symbol frame-name)
                                      (cons (control-symbol "npl_wind_push")
                                        (cons before (cons after ()))))
                                    (cons thunk
                                      (cons (control-wind-body-segment
                                              application body-continuation continuation)
                                            ()))))))
                          (cons before
                            (cons (control-segment before-continuation)
                                  ())))))))))))))))

(define (control-dynamic-wind-name? head)
  (if (sym-atom? head)
      (string=? (cdr head) "dynamic-wind")
      #f))

(define (control-cps-application application continuation)
  (let ((head (car application)))
    (if (if (sym-atom? head) (string=? (cdr head) "values") #f)
        (control-cps-values application continuation)
        (if (if (sym-atom? head) (string=? (cdr head) "apply") #f)
            (control-cps-apply application continuation)
        (if (control-with-handler-name? head)
            (control-cps-with-exception-handler application continuation)
            (if (control-raise-name? head "raise")
                (control-cps-raise application continuation #f)
                (if (control-raise-name? head "raise-continuable")
                    (control-cps-raise application continuation #t)
                    (if (control-dynamic-wind-name? head)
                        (control-cps-dynamic-wind application continuation)
                        (if (control-call-cc-name? head)
                            (control-cps-call-cc application continuation)
                            (if (control-vthread-yield-name? head)
                                (control-cps-vthread-yield
                                  application continuation)
                            (if (control-vthread-block-name? head)
                                (control-cps-vthread-block
                                  application continuation)
                            (if (if (sym-atom? head)
                                    (string=? (cdr head) "call-with-values")
                                    #f)
                                (control-cps-call-with-values
                                  application continuation)
                                (if (control-primitive-or-direct?
                                      application)
                                    (control-cps-primitive
                                      application continuation)
                                    (if (sym-atom? head)
                                        (control-cps-known-call
                                          head (cdr application) continuation)
                                        (if (control-simple? head)
                                            (control-cps-known-call
                                              (control-transform-simple head)
                                              (cdr application) continuation)
                                            (let ((callee-name
                                                    (control-fresh-name
                                                      "_npl_callee_")))
                                              (control-cps-expression
                                                head
                                                (control-continuation
                                                  callee-name
                                                  (control-cps-known-call
                                                    (control-symbol
                                                      callee-name)
                                                    (cdr application)
                                                    continuation)))))))))))))))))))

(define (control-cps-if-branches test expression continuation)
  (if (sym-atom? continuation)
      (cons 213
        (cons test
          (cons
            (control-cps-expression
              (car (cdr (cdr expression))) continuation)
            (cons
              (control-cps-expression
                (car (cdr (cdr (cdr expression)))) continuation)
              ()))))
      (let ((name (control-fresh-name "_npl_if_k_")))
        (cons 214
          (cons (cons (cons (control-symbol name)
                            (control-segment continuation))
                      ())
                (cons (cons (control-cps-if-branches
                              test expression (control-symbol name))
                            ())
                      ()))))))

(define (control-cps-if expression continuation)
  (let ((test (car (cdr expression))))
    (if (control-simple-test? test)
        (control-cps-if-branches
          (control-transform-simple test) expression continuation)
        (let ((test-name (control-fresh-name "_npl_test_")))
          (control-cps-expression
            test
            (control-continuation
              test-name
              (control-cps-if-branches
                (control-symbol test-name)
                expression continuation)))))))

; A simple non-final expression (a primitive application, literal, or
; lambda) cannot capture a continuation, so it is evaluated in place, as an
; operand is, and the sequence continues in the same function. A loop body
; such as (begin (vector-set! ...) (loop ...)) then keeps the loop call in
; the loop lambda (backend/bindings.scm self-loop-binding?).
(define (control-cps-sequence expressions continuation)
  (if (null? expressions)
      (control-send continuation ())
      (if (null? (cdr expressions))
          (control-cps-expression (car expressions) continuation)
          (if (control-simple? (car expressions))
              (cons 216
                (cons (control-transform-simple (car expressions))
                  (cons
                    (control-cps-sequence (cdr expressions) continuation)
                    ())))
              (control-cps-sequence-step expressions continuation)))))

(define (control-cps-sequence-step expressions continuation)
  (let ((ignored (control-fresh-name "_npl_ignored_")))
    (control-cps-expression
      (car expressions)
      (control-raw-continuation
        ignored
        (control-cps-sequence (cdr expressions) continuation)))))

(define (control-set-and-continue expression value continuation)
  (cons 216
    (cons
      (cons 217
        (cons (car (cdr expression))
              (cons value ())))
      (cons (control-send continuation (cons 110 ())) ()))))

(define (control-cps-set expression continuation)
  (let ((value (car (cdr (cdr expression)))))
    (if (control-simple? value)
        (control-set-and-continue
          expression (control-transform-simple value) continuation)
        (let ((value-name (control-fresh-name "_npl_set_value_")))
          (control-cps-expression
            value
            (control-continuation
              value-name
              (control-set-and-continue
                expression (control-symbol value-name)
                continuation)))))))

(define (control-binding-names bindings)
  (if (null? bindings)
      ()
      (cons (car (car bindings))
            (control-binding-names (cdr bindings)))))

(define (control-binding-values bindings)
  (if (null? bindings)
      ()
      (cons (cdr (car bindings))
            (control-binding-values (cdr bindings)))))

(define (control-cps-let expression continuation)
  (let ((bindings (car (cdr expression))))
    (if (control-simple-list? (control-binding-values bindings))
        (control-cps-simple-let bindings (car (cdr (cdr expression)))
                                continuation)
        (let ((lambda-expression
                (cons 212
                  (cons (control-binding-names bindings)
                        (cons (car (cdr (cdr expression))) ())))))
          (control-cps-application
            (cons lambda-expression (control-binding-values bindings))
            continuation)))))

; A let whose inits are simple cannot capture a continuation while they are
; evaluated, so it stays a let around the converted body instead of becoming
; a closure applied to the inits. A continuation that is not a variable is
; bound to a fresh name first: the body may send to it from several places
; (both branches of an if), and control-send would copy an inline
; continuation into each.
(define (control-cps-simple-let bindings body continuation)
  (if (sym-atom? continuation)
      (cons 214
        (cons (control-transform-simple-bindings bindings)
              (cons (cons (control-cps-body body continuation) ()) ())))
      (let ((name (control-fresh-name "_npl_let_k_")))
        (cons 214
          (cons (cons (cons (control-symbol name)
                            (control-segment continuation))
                      ())
                (cons (cons (control-cps-simple-let
                              bindings body (control-symbol name))
                            ())
                      ()))))))

(define (control-transform-simple-bindings bindings)
  (if (null? bindings)
      ()
      (cons (cons (car (car bindings))
                  (control-transform-simple (cdr (car bindings))))
            (control-transform-simple-bindings (cdr bindings)))))

(define (control-placeholder-bindings bindings)
  (if (null? bindings)
      ()
      (cons (cons (car (car bindings)) ())
            (control-placeholder-bindings (cdr bindings)))))

(define (control-assignment name value)
  (cons 217 (cons name (cons value ()))))

(define (control-assignments names values tail)
  (if (null? names)
      tail
      (cons (control-assignment (car names) (car values))
            (control-assignments (cdr names) (cdr values) tail))))

(define (control-cps-letrec-parallel bindings body continuation)
  (let ((names (control-binding-names bindings)))
    (cons 222
      (cons (control-placeholder-bindings bindings)
        (cons
          (cons
            (control-evaluate-list
              (control-binding-values bindings) ()
              (lambda (values)
                (cons 216
                  (control-assignments
                    names values
                    (cons (control-cps-body body continuation) ())))))
            ())
          ())))))

; A simple init (a lambda, literal, or primitive application) cannot
; capture a continuation, so it is assigned directly instead of being passed
; to a continuation closure; the assignment then stays in the same function
; as the letrec, where backend/bindings.scm can recognize a named loop.
(define (control-cps-letrec-sequential bindings body continuation)
  (if (null? bindings)
      (control-cps-body body continuation)
      (if (control-simple? (cdr (car bindings)))
          (cons 216
            (cons
              (control-assignment
                (car (car bindings))
                (control-transform-simple (cdr (car bindings))))
              (cons
                (control-cps-letrec-sequential
                  (cdr bindings) body continuation)
                ())))
          (control-cps-letrec-init bindings body continuation))))

(define (control-cps-letrec-init bindings body continuation)
  (let ((value-name (control-fresh-name "_npl_init_")))
    (control-cps-expression
      (cdr (car bindings))
      (control-continuation
        value-name
        (cons 216
          (cons
            (control-assignment
              (car (car bindings)) (control-symbol value-name))
            (cons
              (control-cps-letrec-sequential
                (cdr bindings) body continuation)
              ())))))))

(define (control-cps-letrec expression continuation sequential)
  (let ((bindings (car (cdr expression))))
    (let ((body (car (cdr (cdr expression)))))
      (if sequential
          (cons 222
            (cons (control-placeholder-bindings bindings)
              (cons
                (cons
                  (control-cps-letrec-sequential
                    bindings body continuation)
                  ())
                ())))
          (control-cps-letrec-parallel
            bindings body continuation)))))

(define (control-cps-body body continuation)
  (control-cps-expression (core-body-expression body) continuation))

; A lambda whose body is direct-safe also gets a direct entry
; (direct-calls.scm control-direct-lambda).
(define (control-transform-lambda expression)
  (let ((cps (control-cps-lambda expression)))
    (if (direct-lambda? expression)
        (control-direct-lambda cps expression)
        cps)))

(define (control-cps-lambda expression)
  (let ((continuation-name (control-fresh-name "_npl_return_")))
    (cons 212
      (cons
        (control-add-continuation-formal
          (car (cdr expression))
          (control-symbol continuation-name))
        (cons
          (cons
            (control-cps-body
              (car (cdr (cdr expression)))
              (control-symbol continuation-name))
            ())
          ())))))

(define (control-cps-expression expression continuation)
  (cond
    ((control-simple? expression)
     (control-send continuation
                   (control-transform-simple expression)))
    ((not (pair-shape? expression))
     (fatal "control conversion: bad expression"))
    ((not (number? (car expression)))
     (control-cps-application expression continuation))
    ((= (car expression) 213)
     (control-cps-if expression continuation))
    ((= (car expression) 214)
     (control-cps-let expression continuation))
    ((= (car expression) 216)
     (control-cps-sequence (cdr expression) continuation))
    ((= (car expression) 217)
     (control-cps-set expression continuation))
    ((= (car expression) 225)
     (control-cps-continuation-mark expression continuation))
    ((= (car expression) 220)
     (control-cps-expression
       (core-expand-letstar
         (car (cdr expression))
         (car (cdr (cdr expression))))
       continuation))
    ((= (car expression) 221)
     (control-cps-letrec expression continuation #f))
    ((= (car expression) 222)
     (control-cps-letrec expression continuation #t))
    (else
     (fatal "control conversion: unsupported core form"))))
