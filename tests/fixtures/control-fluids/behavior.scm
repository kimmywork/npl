(define (report name value) (write (list name value)) (newline))
(define converter-count 0)
(define ordinary-variable 1)

(f:define-fluid x 1)
(f:define-fluid y 10 (lambda (value)
                       (f:set! converter-count (+ converter-count 1))
                       (* value 2)))
(f:define-thread-fluid t 5)
(f:define-fluidified z (f:fluid-parameter y))

(define (run)
  (report 'initial (list x y t (procedure? (f:fluid-parameter x))
                         (eq? (f:fluid-parameter z) (f:fluid-parameter y))))
  (report 'shadow (list (let ((x 99)) x) x))

  (f:set! x 2)
  (report 'fluid-set x)
  (f:set! ordinary-variable 9)
  (report 'ordinary-set ordinary-variable)

  (report 'fluid-let (f:fluid-let ((x 3) (y 4)) (list x y)))
  (report 'fluid-let-after (list x y))
  (report 'fluid-let* (f:fluid-let* ((x 7) (y (+ x 1))) (list x y)))
  (report 'fluid-let*-after (list x y))

  (report 'converter-count-before converter-count)
  (f:fluid-let ((y 1)) y)
  (report 'converter-count-after converter-count)

  (report 'raise-restores
          (list (guard (condition (#t 'caught))
                  (f:fluid-let ((x 9)) (raise 'boom)))
                x))

  (report 'escape-restores
          (list (call/cc (lambda (escape)
                           (f:fluid-let ((x 12)) (escape x))))
                x))

  ;; Thread fluids inherit at creation and then remain isolated.
  (report 'thread-fluid
          (f:fluid-let ((t 8))
            (let ((child (make-thread
                           (lambda ()
                             (let ((before t))
                               (f:set! t 9)
                               (list before t))))))
              (thread-start! child)
              (let ((child-value (thread-join! child)))
                (list child-value t)))))
  (report 'thread-fluid-after t))

(run)

(begin
  (define (read-forward) forward-fluid)
  (f:define-fluid forward-fluid 7)
  (report 'top-forward (read-forward)))
(report 'local-forward
  (let ((f 100))
    (let () (define (read-f) f) (f:define-fluid f 1) (read-f))))

(define-syntax hygienic-definitions
  (syntax-rules ()
    ((_ supplied)
     (let ()
       (define supplied 1)
       (f:define-fluid g 0)
       (define tmp 2)
       (list supplied tmp)))))
(report 'hygienic-definitions (hygienic-definitions tmp))
(define outer-x 100)
(report 'definition-site
  (let ()
    (f:define-fluid g 0)
    (define (read-x) (get-x))
    (define-syntax get-x (syntax-rules () ((_) outer-x)))
    (define outer-x 2)
    (read-x)))
