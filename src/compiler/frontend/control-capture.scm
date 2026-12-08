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

(define (control-cps-call-cc application continuation)
  (if (not (= (count-up (cdr application) 0) 1))
      (fatal "call/cc needs one procedure"))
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
                      (cons (control-symbol segment-name) ()))))))))))))
