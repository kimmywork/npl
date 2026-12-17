; Continuation capture, segment construction, mark placement, and the graft
; path.
;
; Split from control.scm (which keeps the CPS expression walk): the segment
; wrapper marks non-tail user-call frame boundaries, with-continuation-mark
; annotates the expression's semantic frame, and the captured continuation
; dispatches ordinary values or a call-in graft after the shared
; wind/context transfer.  Included after control.scm, whose helpers these
; definitions use.

; Wrap a local continuation closure in a compiler-visible segment at a
; non-direct user procedure call boundary.  The runtime reads the current
; segment as the parent, so a segment created while evaluating a callee's
; argument belongs to the same frame chain as the enclosing call.
(define (control-segment expression)
  (if (control-inline-continuation? expression)
      (cons 224 (cons expression ()))
      expression))

; The derived parameterize has a zero-argument cleanup thunk containing
; only npl_parameters_leave. Its cleanup shares the destination frame; an
; ordinary dynamic-wind thunk must retain its separate semantic frame.
(define (control-parameter-cleanup? expression)
  (if (control-tagged? expression 212)
      (let ((body (car (cdr (cdr expression)))))
        (if (and (null? (car (cdr expression)))
                 (pair-shape? body) (null? (cdr body)))
            (let ((call (car body)))
              (if (pair-shape? call)
                  (if (sym-atom? (car call))
                      (string=? (cdr (car call)) "npl_parameters_leave")
                      #f)
                  #f))
            #f))
      #f))

(define (control-wind-body-segment application body continuation)
  (if (control-parameter-cleanup? (car (cdr (cdr (cdr application)))))
      (control-application "npl_segment_relay"
        (cons body (cons (control-segment continuation) ())))
      (control-segment body)))

(define (control-application name arguments)
  (cons (control-symbol name) arguments))

; (225 key value expression): annotate the expression's continuation frame
; with a mark and evaluate the body against the marked continuation.  The
; runtime copies the frame on write, so a tail mark replaces metadata without
; growing the frame; a non-tail continuation gets a fresh semantic frame.
(define (control-cps-continuation-mark expression continuation)
  (let ((key (car (cdr expression)))
        (value (car (cdr (cdr expression))))
        (body (car (cdr (cdr (cdr expression))))))
    (control-evaluate-list
      (cons key (cons value ())) ()
      (lambda (values)
        (let ((marked-name (control-fresh-name "_npl_marked_frame_")))
          (core-single-let
            (cons (control-symbol marked-name)
              (control-application "npl_segment_mark"
                (cons (control-segment continuation)
                  (cons (car values) (cons (car (cdr values)) ())))))
            (control-cps-expression body (control-symbol marked-name))))))))

(define (control-let-one name value body)
  (core-single-let (cons (control-symbol name) value) body))

(define (control-let-two first-name first-value
                         second-name second-value body)
  (cons 214
    (cons
      (cons (cons (control-symbol first-name) first-value)
        (cons (cons (control-symbol second-name) second-value) ()))
      (cons (cons body ()) ()))))

; Control packet in the captured continuation: after the wind transfer has
; reinstated the target dynamic environment, install the one-shot prompt
; override (if any) and then either deliver the packet's values to the saved
; successor or call its procedure with the successor as the continuation.
(define (control-graft-branch continuation dynamic-context target-handler
                              graft-expression)
  (let ((procedure-name (control-fresh-name "_npl_graft_procedure_")))
    (let ((arguments-name (control-fresh-name "_npl_graft_arguments_")))
      (let ((prompt-name (control-fresh-name "_npl_graft_prompt_")))
        (let ((target-name (control-fresh-name "_npl_graft_target_")))
          (let ((resume-name (control-fresh-name "_npl_graft_resume_")))
            (control-let-two
              procedure-name
              (control-application "npl_graft_procedure"
                (cons graft-expression ()))
              arguments-name
              (control-application "npl_graft_arguments"
                (cons graft-expression ()))
              (control-let-two
                prompt-name
                (control-application "npl_graft_prompt"
                  (cons graft-expression ()))
                target-name
                (control-application "npl_graft_target"
                  (cons graft-expression ()))
                (control-application "_npl_wind_transfer"
                  (cons dynamic-context
                    (cons target-handler
                      (cons
                        (control-raw-continuation
                          resume-name
                          (cons 216
                            (cons
                              (cons 213
                                (cons (control-symbol prompt-name)
                                  (cons
                                    (control-application
                                      "npl_prompt_install_override"
                                      (cons (control-symbol prompt-name)
                                        (cons (control-symbol target-name) ())))
                                    (cons (cons 109 ()) ()))))
                              (cons
                                (cons 213
                                  (cons
                                    (control-application "null?"
                                      (cons (control-symbol procedure-name) ()))
                                    (cons
                                      (cons continuation
                                        (cons
                                          (control-application
                                            "npl_list_to_values"
                                            (cons (control-symbol arguments-name) ()))
                                          ()))
                                      (cons
                                        (control-application "_npl_apply"
                                          (cons continuation
                                            (cons (control-symbol procedure-name)
                                              (cons (control-symbol arguments-name) ()))))
                                        ()))))
                                ()))))
                        (cons graft-expression ())))))))))))))

(define (control-call-cc-name? head)
  (if (not (sym-atom? head))
      #f
      (if (string=? (cdr head) "call/cc")
          #t
          (string=? (cdr head) "call-with-current-continuation"))))

; The first capture is a runtime NplDynamicContext (wind, handler,
; parameters, prompts and the source thread's initial handler).
; npl_wind_transfer reinstates it on the invoking thread, which may be a
; different thread.  A graft packet is the primitive behind
; call-in-continuation.
(define (control-captured-continuation
          continuation dynamic-context target-handler)
  (let ((values-name (control-fresh-name "_npl_jump_values_")))
    (let ((ignored-name (control-fresh-name "_npl_abandoned_")))
      (let ((graft-name (control-fresh-name "_npl_graft_")))
        (let ((formals
                (cons 230
                  (cons ()
                    (cons (control-symbol values-name)
                      (cons (control-symbol ignored-name) ()))))))
          (let ((normal-body
                  (control-application "_npl_wind_transfer"
                    (cons dynamic-context
                      (cons target-handler
                        (cons continuation
                          (cons
                            (control-application "npl_list_to_values"
                              (cons (control-symbol values-name) ()))
                            ())))))))
            (let ((graft-body
                    (control-let-one
                      graft-name
                      (control-application "car"
                        (cons (control-symbol values-name) ()))
                      (control-graft-branch
                        continuation dynamic-context target-handler
                        (control-symbol graft-name)))))
              (let ((graft-test
                      (cons 213
                        (cons
                          (control-application "pair?"
                            (cons (control-symbol values-name) ()))
                          (cons
                            (cons 213
                              (cons
                                (control-application "npl_graft_p"
                                  (cons
                                    (control-application "car"
                                      (cons (control-symbol values-name) ()))
                                    ()))
                                (cons graft-body (cons normal-body ()))))
                            (cons normal-body ()))))))
                (cons 212
                  (cons formals
                    (cons (cons graft-test ()) ())))))))))))


; ---- Local escape continuation direct-jump optimization (Issue #41) ----
;
; When `(call/cc (lambda (k) body ...))` uses `k` strictly as a 1-argument
; direct call `(k expr)` within the same dynamic extent (no dynamic-wind,
; exception handler, prompt, continuation mark, nested call/cc, yield/block,
; or capture of `k` by a nested lambda), we skip dynamic-context capture,
; segment allocation, and `_npl_wind_transfer` and lower `k` directly to a
; local CPS jump closure `(lambda (v _ignored) (ek v))`.

(define (control-escape-unsafe-head? name)
  (cond
    ((string=? name "dynamic-wind") #t)
    ((string=? name "with-exception-handler") #t)
    ((string=? name "call/cc") #t)
    ((string=? name "call-with-current-continuation") #t)
    ((string=? name "call-with-continuation-prompt") #t)
    ((string=? name "abort-current-continuation") #t)
    ((string=? name "virtual-thread-yield!") #t)
    ((string=? name "virtual-thread-block!") #t)
    ((string=? name "npl_push_parameterization") #t)
    ((string=? name "npl_with_parameterization") #t)
    ((string=? name "npl_call_with_prompt") #t)
    ((string=? name "npl_with_continuation_mark") #t)
    ((string=? name "apply") #t)
    (else #f)))

(define (control-escape-bindings-shadow? k bindings)
  (if (null? bindings)
      #f
      (if (string=? k (cdr (car (car bindings))))
          #t
          (control-escape-bindings-shadow? k (cdr bindings)))))

(define (control-escape-check-list k exprs)
  (if (null? exprs)
      #t
      (if (control-escape-check-expr k (car exprs))
          (control-escape-check-list k (cdr exprs))
          #f)))

(define (control-escape-check-bindings k bindings)
  (if (null? bindings)
      #t
      (if (control-escape-check-expr k (cdr (car bindings)))
          (control-escape-check-bindings k (cdr bindings))
          #f)))

(define (control-escape-check-letstar k bindings body)
  (if (null? bindings)
      (control-escape-check-list k body)
      (let ((b (car bindings)))
        (if (control-escape-check-expr k (cdr b))
            (if (string=? k (cdr (car b)))
                #t
                (control-escape-check-letstar k (cdr bindings) body))
            #f))))

; Check that `expr` never lets `k` escape, never mutates `k`, never captures
; `k` in a nested lambda, and contains no dynamic-extent boundary forms.
(define (control-escape-check-expr k expr)
  (if (not (pair-shape? expr))
      #t
      (if (number? (car expr))
          (let ((tag (car expr)))
            (cond
              ((= tag 100) (not (string=? k (cdr expr))))
              ((or (= tag 101) (= tag 102) (= tag 103) (= tag 104)
                   (= tag 108) (= tag 109) (= tag 110) (= tag 204) (= tag 205))
               #t)
              ((= tag 212)
               ; Reject any nested lambda that references k (could escape)
               ; or uses dynamic-extent forms.
               (let ((params (car (cdr expr)))
                     (lbody (car (cdr (cdr expr)))))
                 (if (control-formals-has? k params)
                     #t
                     (control-escape-check-no-ref k lbody))))
              ((= tag 213)
               (control-escape-check-list k (cdr expr)))
              ((= tag 216)
               (control-escape-check-list k (cdr expr)))
              ((= tag 217)
               (let ((sym (car (cdr expr)))
                     (val (car (cdr (cdr expr)))))
                 (if (if (sym-atom? sym) (string=? k (cdr sym)) #f)
                     #f
                     (control-escape-check-expr k val))))
              ((= tag 214)
               (let ((bs (car (cdr expr)))
                     (body (car (cdr (cdr expr)))))
                 (if (control-escape-check-bindings k bs)
                     (if (control-escape-bindings-shadow? k bs)
                         #t
                         (control-escape-check-list k body))
                     #f)))
              ((= tag 220)
               (control-escape-check-letstar k (car (cdr expr))
                 (car (cdr (cdr expr)))))
              ((or (= tag 221) (= tag 222))
               (let ((bs (car (cdr expr)))
                     (body (car (cdr (cdr expr)))))
                 (if (control-escape-bindings-shadow? k bs)
                     #t
                     (if (control-escape-check-bindings k bs)
                         (control-escape-check-list k body)
                         #f))))
              ((= tag 225) #f)
              (else #f)))
          ; Application `(head arg ...)`
          (let ((head (car expr))
                (args (cdr expr)))
            (if (sym-atom? head)
                (let ((hname (cdr head)))
                  (cond
                    ((string=? hname k)
                     ; Direct 1-arg escape call `(k arg)` is allowed as long
                     ; as `arg` itself doesn't escape `k`.
                     (if (= (count-up args 0) 1)
                         (control-escape-check-expr k (car args))
                         #f))
                    ((control-escape-unsafe-head? hname) #f)
                    (else (control-escape-check-list k args))))
                (if (control-escape-check-expr k head)
                    (control-escape-check-list k args)
                    #f))))))

(define (control-formals-has? k params)
  (cond
    ((null? params) #f)
    ((pair-shape? params)
     (if (if (number? (car params)) (= (car params) 230) #f)
         (if (control-formals-has? k (car (cdr params)))
             #t
             (string=? k (cdr (car (cdr (cdr params))))))
         (if (if (sym-atom? (car params)) (string=? k (cdr (car params))) #f)
             #t
             (control-formals-has? k (cdr params)))))
    (else #f)))

; Verify `k` is not referenced at all inside a nested lambda body.
(define (control-escape-check-no-ref k exprs)
  (if (null? exprs)
      #t
      (if (control-escape-no-ref-expr k (car exprs))
          (control-escape-check-no-ref k (cdr exprs))
          #f)))

(define (control-escape-no-ref-expr k expr)
  (if (not (pair-shape? expr))
      #t
      (if (number? (car expr))
          (let ((tag (car expr)))
            (cond
              ((= tag 100) (not (string=? k (cdr expr))))
              ((or (= tag 101) (= tag 102) (= tag 103) (= tag 104)
                   (= tag 108) (= tag 109) (= tag 110) (= tag 204) (= tag 205))
               #t)
              ((= tag 212)
               (if (control-formals-has? k (car (cdr expr)))
                   #t
                   (control-escape-check-no-ref k (car (cdr (cdr expr))))))
              ((= tag 213) (control-escape-check-no-ref k (cdr expr)))
              ((= tag 216) (control-escape-check-no-ref k (cdr expr)))
              ((= tag 217)
               (if (if (sym-atom? (car (cdr expr)))
                       (string=? k (cdr (car (cdr expr))))
                       #f)
                   #f
                   (control-escape-no-ref-expr k (car (cdr (cdr expr))))))
              ((= tag 214)
               (let ((bs (car (cdr expr)))
                     (body (car (cdr (cdr expr)))))
                 (if (control-escape-no-ref-bindings k bs)
                     (if (control-escape-bindings-shadow? k bs)
                         #t
                         (control-escape-check-no-ref k body))
                     #f)))
              ((= tag 220)
               (control-escape-no-ref-letstar k (car (cdr expr))
                 (car (cdr (cdr expr)))))
              ((or (= tag 221) (= tag 222))
               (let ((bs (car (cdr expr)))
                     (body (car (cdr (cdr expr)))))
                 (if (control-escape-bindings-shadow? k bs)
                     #t
                     (if (control-escape-no-ref-bindings k bs)
                         (control-escape-check-no-ref k body)
                         #f))))
              ((= tag 225)
               (if (control-escape-no-ref-expr k (car (cdr expr)))
                   (if (control-escape-no-ref-expr k (car (cdr (cdr expr))))
                       (control-escape-no-ref-expr k (car (cdr (cdr (cdr expr)))))
                       #f)
                   #f))
              (else #f)))
          (control-escape-check-no-ref k expr))))

(define (control-escape-no-ref-bindings k bs)
  (if (null? bs)
      #t
      (if (control-escape-no-ref-expr k (cdr (car bs)))
          (control-escape-no-ref-bindings k (cdr bs))
          #f)))

(define (control-escape-no-ref-letstar k bs body)
  (if (null? bs)
      (control-escape-check-no-ref k body)
      (let ((b (car bs)))
        (if (control-escape-no-ref-expr k (cdr b))
            (if (string=? k (cdr (car b)))
                #t
                (control-escape-no-ref-letstar k (cdr bs) body))
            #f))))

; Returns `(k-name . body-forms)` if `proc` is a proven local escape lambda
; `(lambda (k) body ...)`, or #f otherwise.
(define (control-escape-cc-candidate proc)
  (if (if (pair-shape? proc) (= (car proc) 212) #f)
      (let ((params (car (cdr proc)))
            (body (car (cdr (cdr proc)))))
        (if (if (pair-shape? params)
                (if (null? (cdr params))
                    (sym-atom? (car params))
                    #f)
                #f)
            (let ((k (cdr (car params))))
              (if (control-escape-check-list k body)
                  (cons k body)
                  #f))
            #f))
      #f))

(define (control-cps-escape-call-cc k-name body continuation)
  (let ((ek-name (control-fresh-name "_npl_ek_"))
        (val-name (control-fresh-name "_npl_ev_"))
        (ign-name (control-fresh-name "_npl_eign_")))
    (let ((jump-closure
            (cons 212
              (cons (cons (control-symbol val-name)
                          (cons (control-symbol ign-name) ()))
                    (cons (cons (cons (control-symbol ek-name)
                                      (cons (control-symbol val-name) ()))
                                ())
                          ())))))
      (core-single-let
        (cons (control-symbol ek-name) continuation)
        (core-single-let
          (cons (control-symbol k-name) jump-closure)
          (control-cps-body body (control-symbol ek-name)))))))

(define (control-cps-call-cc application continuation)
  (if (not (= (count-up (cdr application) 0) 1))
      (fatal "call/cc needs one procedure"))
  (let ((esc (control-escape-cc-candidate (car (cdr application)))))
    (if esc
        (control-cps-escape-call-cc (car esc) (cdr esc) continuation)
        (control-evaluate-list
    (cdr application) ()
    (lambda (procedures)
      (let ((segment-name (control-fresh-name "_npl_segment_")))
        (core-single-let
          (cons (control-symbol segment-name)
                (control-segment continuation))
          (let ((target-name
                  (control-fresh-name "_npl_dynamic_context_")))
            (let ((handler-name
                    (control-fresh-name "_npl_target_handler_")))
              (core-single-let
                (cons (control-symbol target-name)
                      (cons (control-symbol "npl_capture_dynamic_context") ()))
                (core-single-let
                  (cons (control-symbol handler-name)
                        (cons (control-symbol "npl_current_handler") ()))
                  (cons (control-procedure-value (car procedures))
                    (cons
                      (control-captured-continuation
                        (control-symbol segment-name)
                        (control-symbol target-name)
                        (control-symbol handler-name))
                      (cons (control-symbol segment-name) ()))))))))))))))
