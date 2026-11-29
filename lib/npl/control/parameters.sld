;; (npl control parameters) — SRFI 226 ordinary and thread parameters.
;;
;; This component is the SRFI 226 parameter API.  Its `make-parameter`
;; creates an ordinary parameter whose cells are shared by a parameterization
;; (including across threads and foreign continuations); `make-thread-parameter`
;; creates an inheritable thread-local parameter.  The `(scheme base)`
;; make-parameter is unchanged and keeps the SRFI 18/SRFI 39 per-thread
;; copy-on-write compatibility semantics.
;;
;; `parameterize` is re-exported from (scheme base): its expansion is shared
;; syntax, and the runtime selects the representation by parameter kind.
(define-library (npl control parameters)
  (export make-parameter make-thread-parameter parameterize parameter?
          current-parameterization parameterization?
          call-with-parameterization temporarily)
  (import (except (scheme base) make-parameter))
  (begin
    (define-c-primitive (%make-parameter-kind (kind any) (converter any)
                                               (value any))
      any "npl_make_parameter_kind")
    (define-c-primitive (%parameter? (value any)) any "npl_parameter_p")
    (define-c-primitive (%parameterization-capture) any
      "npl_parameterization_capture")
    (define-c-primitive (%parameterization? (value any)) any
      "npl_parameterization_p")
    (define-c-primitive (%parameterization-enter (value any)) any
      "npl_parameterization_enter")
    (define-c-primitive (%parameterization-leave (value any)) any
      "npl_parameterization_leave")

    ;; SRFI 226: the converter is applied at creation time in the dynamic
    ;; environment of the make-parameter call.  These are procedures (not
    ;; syntax): the SRFI signature is an ordinary optional second argument,
    ;; and a value export also avoids a syntax re-export collision in the
    ;; evaluator's shared derived-macro environment.
    (define (make-parameter value . maybe-converter)
      (if (null? maybe-converter)
          (%make-parameter-kind 1 (quote ()) value)
          (let ((converter (car maybe-converter)))
            (call-with-values
              (lambda () (converter value))
              (lambda (converted)
                (%make-parameter-kind 1 converter converted))))))

    (define (make-thread-parameter value . maybe-converter)
      (if (null? maybe-converter)
          (%make-parameter-kind 2 (quote ()) value)
          (let ((converter (car maybe-converter)))
            (call-with-values
              (lambda () (converter value))
              (lambda (converted)
                (%make-parameter-kind 2 converter converted))))))

    (define (parameter? object)
      (%parameter? object))

    (define (current-parameterization)
      (%parameterization-capture))

    (define (parameterization? object)
      (%parameterization? object))

    ;; Installing a snapshot shares its mapping: ordinary cells keep their
    ;; identity, a parameter first observed through this snapshot gets a new
    ;; default cell in the snapshot, and the exact caller state is restored on
    ;; every exit (including a raised exception or continuation escape).
    (define (call-with-parameterization parameterization thunk)
      (let ((saved (%parameterization-enter parameterization)))
        (dynamic-wind
          (lambda () (values))
          thunk
          (lambda () (%parameterization-leave saved)))))

    ;; temporarily works with any parameter-like procedure.  Each entry and
    ;; exit exchanges the pending values with the current values, as required
    ;; by SRFI 226; a converter runs again when a value is installed.
    (define-syntax temporarily
      (syntax-rules ()
        ((_ ((parameter-expression value-expression) ...) body ...)
         (let ((parameters (list parameter-expression ...))
               (pending-values (list value-expression ...)))
           (dynamic-wind
             (lambda ()
               (let ((current-values
                      (map (lambda (parameter) (parameter))
                           parameters)))
                 (for-each (lambda (parameter value) (parameter value))
                           parameters pending-values)
                 (set! pending-values current-values)))
             (lambda () body ...)
             (lambda ()
               (let ((current-values
                      (map (lambda (parameter) (parameter))
                           parameters)))
                 (for-each (lambda (parameter value) (parameter value))
                           parameters pending-values)
                 (set! pending-values current-values))))))))))
