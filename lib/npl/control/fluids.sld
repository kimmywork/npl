;; (npl control fluids) — SRFI 226 fluids.
;;
;; A fluid is an identifier associated with a parameter object.  Reading a
;; fluid and assigning it go through the shared hygienic binding/assignment
;; expansion: a bare reference reads the parameter cell, set! invokes the
;; parameter setter, and fluid-let/fluid-let* expand to parameterize with the
;; associated parameter objects.  `define-fluid` creates an ordinary SRFI 226
;; parameter (shared cells); `define-thread-fluid` creates an inheritable
;; thread-local parameter.  Renamed/prefixed imports and lexical shadowing
;; use the ordinary expander binding lookup, not an evaluator name search.
;;
;; Import this library together with (except (scheme base) set!)
;; (and (except (scheme base) make-parameter) for the SRFI 226
;; make-parameter) because it exports the fluid-aware set! syntax.
(define-library (npl control fluids)
  (export set! define-fluid define-thread-fluid define-fluidified
          fluid-let fluid-let* fluid-parameter)
  (import (except (scheme base) set! make-parameter)
          (only (npl control parameters)
                make-parameter make-thread-parameter))
  (begin
    ;; The core %set! resolves the target through the shared value
    ;; environment, so a fluid is assigned through its parameter object and
    ;; every other variable keeps ordinary set! semantics.
    (define-syntax set!
      (syntax-rules ()
        ((_ target value) (%set! target value))))

    (define-syntax define-fluid
      (syntax-rules ()
        ((_ fluid value)
         (begin
           (define fluid-parameter-value (make-parameter value))
           (%fluid-bind fluid fluid-parameter-value)))
        ((_ fluid value converter)
         (begin
           (define fluid-parameter-value
             (make-parameter value converter))
           (%fluid-bind fluid fluid-parameter-value)))))

    (define-syntax define-thread-fluid
      (syntax-rules ()
        ((_ fluid value)
         (begin
           (define fluid-parameter-value (make-thread-parameter value))
           (%fluid-bind fluid fluid-parameter-value)))
        ((_ fluid value converter)
         (begin
           (define fluid-parameter-value
             (make-thread-parameter value converter))
           (%fluid-bind fluid fluid-parameter-value)))))

    (define-syntax define-fluidified
      (syntax-rules ()
        ((_ fluid parameter)
         (begin
           (define fluid-parameter-value parameter)
           (%fluid-bind fluid fluid-parameter-value)))))

    (define-syntax fluid-parameter
      (syntax-rules ()
        ((_ fluid) (%fluid-parameter fluid))))

    (define-syntax fluid-let
      (syntax-rules ()
        ((_ () body ...) (let () body ...))
        ((_ ((fluid expression) ...) body ...)
         (parameterize (((%fluid-parameter fluid) expression) ...)
           body ...))))

    (define-syntax fluid-let*
      (syntax-rules ()
        ((_ () body ...) (let () body ...))
        ((_ ((fluid expression) rest ...) body ...)
         (parameterize (((%fluid-parameter fluid) expression))
           (fluid-let* (rest ...) body ...)))))))
