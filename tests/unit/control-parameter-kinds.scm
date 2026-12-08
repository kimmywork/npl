; T4-D D1: ordinary shared cells, inheritable thread parameters, creation-time
; inheritance, source-thread termination and native/virtual migration.
; Native-only (the differential fixture is tests/fixtures/control-parameter-kinds).
(import (scheme base) (scheme write) (scheme process-context)
        (npl thread) (npl thread virtual)
        (rename (npl control parameters)
                (make-parameter make-ordinary-parameter)))

(define failures 0)
(define ordinary (make-ordinary-parameter 1))
(define thread-parameter (make-thread-parameter 10))
(define captured #f)

(define (check name expected actual)
  (if (equal? expected actual)
      (begin (display name) (display " PASS") (newline))
      (begin (display name) (display " FAIL expected ")
             (write expected) (display " got ") (write actual) (newline)
             (set! failures (+ failures 1)))))

(define (capture-worker)
  (parameterize ((ordinary 4) (thread-parameter 40))
    (let ((mark (call/cc (lambda (continuation)
                           (set! captured continuation)
                           'source))))
      (if (eq? mark 'foreign) (ordinary 5))
      (list (ordinary) (thread-parameter)))))

(define (run)
  (check "ordinary shared by creator/child"
         '(2 3)
         (parameterize ((ordinary 2))
           (let ((child (make-thread
                          (lambda ()
                            (let ((before (ordinary)))
                              (ordinary 3)
                              before)))))
             (thread-start! child)
             (let ((before (thread-join! child)))
               (list before (ordinary))))))
  (check "ordinary outside extent unchanged" 1 (ordinary))

  (check "thread parameter isolated"
         '((20 30) 20)
         (parameterize ((thread-parameter 20))
           (let ((child (make-thread
                          (lambda ()
                            (let ((before (thread-parameter)))
                              (thread-parameter 30)
                              (list before (thread-parameter)))))))
             (thread-start! child)
             (let ((child-value (thread-join! child)))
               (list child-value (thread-parameter))))))
  (check "thread parameter outside unchanged" 10 (thread-parameter))

  (let ((delayed
          (parameterize ((ordinary 7) (thread-parameter 70))
            (make-thread (lambda () (list (ordinary) (thread-parameter)))))))
    (ordinary 8)
    (thread-parameter 80)
    (thread-start! delayed)
    (check "creation-time inheritance, not start-time" '(7 70)
           (thread-join! delayed)))

  (let ((source (make-thread capture-worker)))
    (thread-start! source)
    (check "ordinary captured source result" '(4 40)
           (thread-join! source)))
  (let ((invoker
          (make-thread (lambda ()
                         (thread-parameter 44)
                         (captured 'foreign)))))
    (thread-start! invoker)
    (check "foreign continuation: shared ordinary, invoking thread cell"
           '(5 44) (thread-join! invoker)))
  (check "foreign continuation restored surrounding state"
         (list 8 80) (list (ordinary) (thread-parameter)))

)
(run)
(define root-ordinary (make-ordinary-parameter 1))
(root-ordinary 2)
(define root-child
  (make-thread
    (lambda ()
      (let ((before (root-ordinary)))
        (root-ordinary 4)
        before))))
(root-ordinary 3)
(thread-start! root-child)
(check "initial mapping shared at creation" 3 (thread-join! root-child))
(check "child initial mapping mutation visible" 4 (root-ordinary))

(if (= failures 0)
    (begin (display "control-parameter-kinds: PASS") (newline) (exit 0))
    (begin (display "control-parameter-kinds: FAIL") (newline) (exit 1)))
