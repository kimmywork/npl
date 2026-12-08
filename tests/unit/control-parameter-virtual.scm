; T4-D D1: ordinary shared cells and thread parameters across virtual-thread
; migration.  Run with NPL_VTHREAD_CARRIERS=1 and 4 by the full gate.
(import (scheme base) (scheme write) (scheme process-context)
        (npl thread virtual)
        (rename (npl control parameters)
                (make-parameter make-ordinary-parameter)))

(define failures 0)
(define (check name expected actual)
  (if (equal? expected actual)
      (begin (display name) (display " PASS") (newline))
      (begin (display name) (display " FAIL expected ")
             (write expected) (display " got ") (write actual) (newline)
             (set! failures (+ failures 1)))))

(define ordinary (make-ordinary-parameter 1))
(define thread-parameter (make-thread-parameter 10))

;; Ordinary cells are shared; the thread cell table is fixed at make time and
;; follows the logical thread across carrier migration.
(define virtual
  (parameterize ((ordinary 21) (thread-parameter 210))
    (let ((thread
            (make-virtual-thread
              (lambda ()
                (virtual-thread-yield!)
                (virtual-thread-yield!)
                (let ((ordinary-before (ordinary))
                      (thread-before (thread-parameter)))
                  (ordinary 22)
                  (thread-parameter 211)
                  (list ordinary-before thread-before
                        (ordinary) (thread-parameter)))))))
      (ordinary 23)
      (thread-parameter 230)
      thread)))
(virtual-thread-start! virtual)
(check "virtual ordinary shared, thread cells created at make"
       '(23 210 22 211)
       (virtual-thread-join! virtual))

;; A virtual thread created under a parameterization inherits its ordinary
;; cell and sees its own thread-parameter value.
(define inherited
  (parameterize ((ordinary 31) (thread-parameter 310))
    (make-virtual-thread (lambda () (virtual-thread-yield!)
                            (list (ordinary) (thread-parameter))))))
(virtual-thread-start! inherited)
(check "virtual creation-time inheritance"
       '(31 310) (virtual-thread-join! inherited))

(define legacy (make-parameter 0))
(check "migration preserves foreign legacy ownership"
       10
       (parameterize ((legacy 10))
         (let* ((snapshot (current-parameterization))
                (worker (make-virtual-thread
                          (lambda ()
                            (call-with-parameterization snapshot
                              (lambda ()
                                (virtual-thread-yield!)
                                (legacy 20)))))))
           (virtual-thread-start! worker)
           (virtual-thread-join! worker)
           (legacy))))

(define root-ordinary (make-ordinary-parameter 1))
(root-ordinary 2)
(define root-child
  (make-virtual-thread
    (lambda ()
      (let ((before (root-ordinary)))
        (root-ordinary 4)
        before))))
(root-ordinary 3)
(virtual-thread-start! root-child)
(check "initial mapping shared at creation" 3 (virtual-thread-join! root-child))
(check "child initial mapping mutation visible" 4 (root-ordinary))

(if (= failures 0)
    (begin (display "control-parameter-virtual: PASS") (newline) (exit 0))
    (begin (display "control-parameter-virtual: FAIL") (newline) (exit 1)))
