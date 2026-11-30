;; (npl control thread-locals) — SRFI 226 thread locals.
;;
;; A thread local is an opaque key for a per-logical-thread cell.  An
;; inheritable local also seeds a newly created thread's cell from its
;; creator's current value; a non-inheritable local starts every thread from
;; the initial value given to make-thread-local.  Thread parameters use the
;; same cell table with inheritable semantics.
(define-library (npl control thread-locals)
  (export make-thread-local thread-local? tlref tlset!)
  (import (scheme base))
  (begin
    (define-c-primitive (%make-thread-local (value any) (inheritable any))
      any "npl_make_thread_local")
    (define-c-primitive (%thread-local? (value any)) any "npl_thread_local_p")
    (define-c-primitive (%tlref (value any)) any "npl_thread_local_ref")
    (define-c-primitive (%tlset! (value any) (object any)) any
      "npl_thread_local_set")

    (define (make-thread-local value . maybe-inheritable)
      (%make-thread-local
        value
        (if (null? maybe-inheritable)
            #f
            (car maybe-inheritable))))

    (define (thread-local? object)
      (%thread-local? object))

    (define (tlref local)
      (%tlref local))

    (define (tlset! local object)
      (%tlset! local object))))
