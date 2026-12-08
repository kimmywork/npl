; CPS lowering of exception handler installation and raise.
;
; Split from control.scm (which keeps the CPS expression walk) so the
; control module has one focus per file.  with-exception-handler and raise
; are control-transfer operators because a handler may escape or resume.

(define (control-cps-with-exception-handler application continuation)
  (if (not (= (count-up (cdr application) 0) 2))
      (fatal "with-exception-handler needs handler and thunk"))
  (control-evaluate-list
    (cdr application) ()
    (lambda (procedures)
      (let ((handler (control-procedure-value (car procedures))))
        (let ((thunk (control-thunk-value (car (cdr procedures)))))
          (let ((frame-name (control-fresh-name "_npl_handler_frame_")))
            (let ((body-name (control-fresh-name "_npl_handler_values_")))
              (let ((body-continuation
                      (control-raw-continuation
                        body-name
                        (cons 216
                          (cons
                            (cons (control-symbol "npl_handler_pop")
                              (cons (control-symbol frame-name) ()))
                            (cons
                              (control-send
                                continuation (control-symbol body-name))
                              ()))))))
                (core-single-let
                  (cons (control-symbol frame-name)
                    (cons (control-symbol "npl_handler_push")
                      (cons handler ())))
                  (cons thunk
                        (cons (control-segment body-continuation)
                              ())))))))))))

(define (control-cps-raise application continuation continuable)
  (if (not (= (count-up (cdr application) 0) 1))
      (fatal "raise needs one object"))
  (control-evaluate-list
    (cdr application) ()
    (lambda (values)
      (cons
        (control-symbol
          (if continuable
              "_npl_raise_continuable"
              "_npl_raise"))
        (cons (car values) (cons continuation ()))))))

(define (control-with-handler-name? head)
  (if (sym-atom? head)
      (string=? (cdr head) "with-exception-handler")
      #f))

(define (control-raise-name? head name)
  (if (sym-atom? head)
      (string=? (cdr head) name)
      #f))
