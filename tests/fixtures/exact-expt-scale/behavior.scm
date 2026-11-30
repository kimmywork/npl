; A noninteger power of a huge (or tiny) exact rational must stay finite:
; converting the base straight to binary64 clamps to +inf.0 or 0.0.
(define (report name value) (write (list name value)) (newline))

(define huge (expt (expt 2 2000) 1/2))
(define tiny (expt (/ 1 (expt 2 2000)) 1/2))

(report 'huge (list (finite? huge) (< 0 huge)))
(report 'tiny (list (finite? tiny) (< 0 tiny)))
(report 'ordinary (= (expt 3 0.5) (sqrt 3.0)))
(report 'negative (> (imag-part (expt -2 0.5)) 0))
