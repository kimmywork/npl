;; (npl control promises) — SRFI 226 promise component.
;;
;; Captures the dynamic parameterization at `delay`, forces inside a
;; continuation barrier with that parameterization, and commits zero or more
;; values or a raised exception atomically via (npl atomic) without holding
;; any lock across user code.
(define-library (npl control promises)
  (export delay delay-force force make-promise promise?)
  (import (except (scheme base)
                  delay delay-force force make-promise promise?)
          (npl atomic)
          (only (npl control) call-with-continuation-barrier)
          (only (npl control parameters)
                current-parameterization call-with-parameterization))
  (begin
    ;; State stored in the atomic box:
    ;;   (done . values-list)           — forced to zero or more values
    ;;   (raised . exception-object)    — forced to a raised exception
    ;;   (lazy thunk . parameterization) — unevaluated body
    ;;   (forward . target-promise)     — tail-forcing chain
    (define-record-type srfi226-promise
      (%make-promise box)
      promise?
      (box promise-box))

    (define (make-promise . vals)
      (if (and (= (length vals) 1) (promise? (car vals)))
          (car vals)
          (%make-promise (make-atomic-box (cons 'done vals)))))

    (define (%delay-thunk thunk)
      (%make-promise
        (make-atomic-box
          (cons 'lazy (cons thunk (current-parameterization))))))

    (define (%delay-force-thunk thunk)
      (%make-promise
        (make-atomic-box
          (cons 'lazy-force (cons thunk (current-parameterization))))))

    (define-syntax delay
      (syntax-rules ()
        ((delay expr)
         (%delay-thunk (lambda () expr)))))

    (define-syntax delay-force
      (syntax-rules ()
        ((delay-force expr)
         (%delay-force-thunk (lambda () expr)))))

    (define (deliver-state state)
      (if (eq? (car state) 'done)
          (apply values (cdr state))
          (raise (cdr state))))

    (define (eval-thunk-in-boundary thunk paramz)
      (call-with-continuation-barrier
        (lambda ()
          (guard (exn (else (cons 'raised exn)))
            (call-with-parameterization
              paramz
              (lambda ()
                (call-with-values thunk
                  (lambda vals (cons 'done vals)))))))))

    (define (force p)
      (if (not (promise? p))
          p
          (let loop ((cur p))
            (let* ((box (promise-box cur))
                   (state (atomic-box-ref box (memory-order acquire))))
              (cond
                ((or (eq? (car state) 'done) (eq? (car state) 'raised))
                 (deliver-state state))
                ((eq? (car state) 'forward)
                 (loop (cdr state)))
                ((eq? (car state) 'lazy)
                 (let* ((thunk (cadr state))
                        (paramz (cddr state))
                        (result (eval-thunk-in-boundary thunk paramz))
                        (observed (atomic-box-compare-and-swap!
                                    box state result
                                    (memory-order acquire-release))))
                   (if (eq? observed state)
                       (deliver-state result)
                       (loop cur))))
                ((eq? (car state) 'lazy-force)
                 (let* ((thunk (cadr state))
                        (paramz (cddr state))
                        (result (eval-thunk-in-boundary thunk paramz)))
                   (cond
                     ((eq? (car result) 'raised)
                      (let ((observed (atomic-box-compare-and-swap!
                                        box state result
                                        (memory-order acquire-release))))
                        (if (eq? observed state)
                            (deliver-state result)
                            (loop cur))))
                     ((and (= (length (cdr result)) 1)
                           (promise? (cadr result)))
                      (let* ((next (cadr result))
                             (fwd (cons 'forward next))
                             (observed (atomic-box-compare-and-swap!
                                         box state fwd
                                         (memory-order acquire-release))))
                        (if (eq? observed state)
                            (loop next)
                            (loop cur))))
                     (else
                      (let ((observed (atomic-box-compare-and-swap!
                                        box state result
                                        (memory-order acquire-release))))
                        (if (eq? observed state)
                            (deliver-state result)
                            (loop cur)))))))
                (else
                 (error "force: invalid promise state" state)))))))))
