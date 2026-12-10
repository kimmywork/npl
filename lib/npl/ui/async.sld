; (npl ui async) — Virtual Thread + Wakeup Integration for (npl ui).
;
; Runs background work on NPL's virtual thread pool and wakes the UI main
; loop via ui-window-wake (PostMessage / eventfd / dispatch_async) when
; results are ready to update Signals.
(define-library (npl ui async)
  (export ui-current-window-handle ui-with-window-handle
          ui-spawn-async ui-create-async-resource
          ui-enqueue-main! ui-drain-main-queue!)
  (import (except (scheme base) make-parameter)
          (npl control parameters)
          (npl thread virtual)
          (npl ui native)
          (npl ui signal))
  (begin
    (define ui-current-window-handle (make-parameter #f))

    (define (ui-with-window-handle handle thunk)
      (parameterize ((ui-current-window-handle handle))
        (thunk)))

    ;; Pending main-thread callbacks pushed from worker virtual threads
    (define main-queue '())

    (define (ui-enqueue-main! thunk)
      (set! main-queue (append main-queue (list thunk)))
      (let ((h (ui-current-window-handle)))
        (if (and h (> h 0) (ui-native-available?))
            (ui-window-wake h))))

    (define (ui-drain-main-queue!)
      (let ((q main-queue))
        (if (not (null? q))
            (begin
              (set! main-queue '())
              (batch
                (lambda ()
                  (for-each (lambda (fn) (fn)) q)))))))

    ;; Spawn a virtual thread preserving the caller's SRFI 226 parameterization,
    ;; delivering its return value back to the UI main loop via on-done.
    (define (ui-spawn-async work-thunk on-done . opt-on-err)
      (let ((ctx (current-parameterization))
            (win (ui-current-window-handle))
            (on-err (if (null? opt-on-err) #f (car opt-on-err))))
        (let ((vt
               (make-virtual-thread
                 (lambda ()
                   (call-with-parameterization ctx
                     (lambda ()
                       (guard (err
                               (else
                                (if on-err
                                    (ui-enqueue-main!
                                      (lambda ()
                                        (ui-with-window-handle win
                                          (lambda () (on-err err))))))))
                         (let ((res (work-thunk)))
                           (if on-done
                               (ui-enqueue-main!
                                 (lambda ()
                                   (ui-with-window-handle win
                                     (lambda () (on-done res))))))))))))))
          (virtual-thread-start! vt)
          vt)))

    ;; Async Resource backed by a virtual thread fetcher
    (define (ui-create-async-resource fetch-thunk)
      (let ((res
             (make-resource
               (lambda (resolve reject)
                 (ui-spawn-async fetch-thunk resolve reject)))))
        (resource-refetch! res)
        res))))
