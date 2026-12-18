(define (main)
  (let-syntax ((left
                 (syntax-rules ()
                   ((left) (right))))
               (right
                 (syntax-rules ()
                   ((right) 42))))
    (left)))
(main)
