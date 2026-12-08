;; (npl thread virtual) — M:N virtual threads multiplexed over carrier pthreads.
(define-library (npl thread virtual)
  (export virtual-thread? make-virtual-thread virtual-thread-start!
          virtual-thread-yield! virtual-thread-join! current-virtual-thread
          virtual-thread-block! virtual-thread-sleep!)
  (import (scheme base)
          (scheme case-lambda)
          (only (npl internal primitive)
                virtual-thread-yield! virtual-thread-block!)
          (only (npl thread) thread-sleep!))
  (begin
    (define-c-primitive (%vthread-make (thunk any) (name any) (params any)) any
      "npl_vthread_make")
    (define-c-primitive (virtual-thread? (value any)) any "npl_vthread_p")
    (define-c-primitive (%vthread-start (value any)) any "npl_vthread_start")
    (define-c-primitive (%vthread-join (value any)) any "npl_vthread_join")
    (define-c-primitive (%vthread-try-join (value any) (sentinel any)) any
      "npl_vthread_try_join")
    (define-c-primitive (%vthread-arm-join (target any)) any
      "npl_vthread_arm_join")
    (define-c-primitive (%vthread-arm-sleep (timeout any)) any
      "npl_vthread_arm_sleep")
    (define-c-primitive (current-virtual-thread) any "npl_vthread_current")
    (define-c-primitive (%vthread-current-parameters) any
      "npl_vthread_current_parameters")

    (define join-pending-sentinel (list 'join-pending))

    (define make-virtual-thread
      (case-lambda
        ((thunk)
         (%vthread-make thunk (if #f #f) (%vthread-current-parameters)))
        ((thunk name)
         (%vthread-make thunk name (%vthread-current-parameters)))))

    (define (virtual-thread-start! thread)
      (%vthread-start thread))

    ;; Virtual-to-virtual join parks directly on the target's waiter list
    ;; with zero helper pthreads, eliminating nested-join deadlock.
    (define (virtual-thread-join! thread)
      (if (current-virtual-thread)
          (let wait ()
            (let ((res (%vthread-try-join thread join-pending-sentinel)))
              (if (eq? res join-pending-sentinel)
                  (begin
                    (%vthread-arm-join thread)
                    (virtual-thread-yield!)
                    (wait))
                  res)))
          (%vthread-join thread)))

    ;; Virtual sleep parks directly on the scheduler's timer queue (1
    ;; dedicated timer thread) instead of consuming a helper pthread per sleep.
    (define (virtual-thread-sleep! timeout)
      (if (current-virtual-thread)
          (begin
            (%vthread-arm-sleep timeout)
            (virtual-thread-yield!))
          (thread-sleep! timeout)))))
