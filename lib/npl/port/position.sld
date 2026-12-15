;; (npl port position) — SRFI 192 Port Positioning.
(define-library (npl port position)
  (export port-has-port-position?
          port-position
          port-has-set-port-position!?
          set-port-position!
          make-i/o-invalid-position-error
          i/o-invalid-position-error?)
  (import (scheme base)
          (npl ffi))
  (begin
    (define-c-primitive (%port-has-position? (port any)) any
      "npl_port_has_position_p")
    (define-c-primitive (%port-position (port any)) any
      "npl_port_position")
    (define-c-primitive (%port-has-set-position!? (port any)) any
      "npl_port_has_set_position_p")
    (define-c-primitive (%set-port-position! (port any) (pos any)) any
      "npl_set_port_position")

    (define-record-type <i/o-invalid-position-error>
      (%make-invalid-pos-error position)
      i/o-invalid-position-error?
      (position invalid-position-error-position))

    (define (make-i/o-invalid-position-error pos)
      (%make-invalid-pos-error pos))

    (define (port-has-port-position? port)
      (and (%port-has-position? port) #t))

    (define (port-position port)
      (%port-position port))

    (define (port-has-set-port-position!? port)
      (and (%port-has-set-position!? port) #t))

    (define (set-port-position! port pos)
      (let ((res (%set-port-position! port pos)))
        (when (eq? res #f)
          (raise (make-i/o-invalid-position-error pos)))))))
