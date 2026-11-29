(define (report name value) (write (list name value)) (newline))

;; (scheme base) keep its SRFI 18/SRFI 39 compatibility parameter kind.
(define legacy (make-parameter 1))
;; The SRFI 226 component creates an ordinary parameter with shared cells.
(define ordinary (make-ordinary-parameter 1))
;; A thread parameter selects the invoking logical thread's inheritable cell.
(define thread-parameter (make-thread-parameter 10))
(define captured #f)

(define (capture-worker)
  (parameterize ((ordinary 4) (thread-parameter 40))
    (call/cc (lambda (continuation) (set! captured continuation)))
    (list (ordinary) (thread-parameter))))

(define (run)
  (report 'initial (list (legacy) (ordinary) (thread-parameter)))

  ;; Ordinary cells are shared by a thread created inside an explicit
  ;; parameterization; the child's write is visible to the creator.
  (report 'ordinary-shared
          (parameterize ((ordinary 2))
            (let ((child (make-thread
                           (lambda ()
                             (let ((before (ordinary)))
                               (ordinary 3)
                               before)))))
              (thread-start! child)
              (let ((child-value (thread-join! child)))
                (list child-value (ordinary))))))
  (report 'ordinary-outside (ordinary))

  ;; A thread parameter is not shared: the child starts from the creator's
  ;; value at creation time and its set! is invisible to the parent.
  (report 'thread-isolated
          (parameterize ((thread-parameter 20))
            (let ((child (make-thread
                           (lambda ()
                             (let ((before (thread-parameter)))
                               (thread-parameter 30)
                               (list before (thread-parameter)))))))
              (thread-start! child)
              (let ((child-value (thread-join! child)))
                (list child-value (thread-parameter))))))
  (report 'thread-outside (thread-parameter))

  ;; make-thread snapshots at creation, not at start.
  (let ((delayed
          (parameterize ((ordinary 7) (thread-parameter 70))
            (make-thread (lambda () (list (ordinary) (thread-parameter)))))))
    (ordinary 8)
    (thread-parameter 80)
    (thread-start! delayed)
    (report 'creation-snapshot (thread-join! delayed)))

  ;; A continuation captured inside a parameterization and invoked after the
  ;; source thread ended shares the ordinary cell and selects the invoking
  ;; thread's thread-parameter cell.
  (let ((source (make-thread capture-worker)))
    (thread-start! source)
    (report 'source-result (thread-join! source)))
  (let ((invoker
          (make-thread (lambda () (thread-parameter 44) (captured 'foreign)))))
    (thread-start! invoker)
    (report 'foreign-invocation (thread-join! invoker)))
  (report 'after-foreign (list (ordinary) (thread-parameter))))

(run)
