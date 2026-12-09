(import (scheme base))

(define helper 40)

(define-syntax swap-fixed!
  (syntax-rules ()
    ((swap-fixed! left right)
     (let ((temporary left))
       (set! left right)
       (set! right temporary)))))

(define-syntax add-helper
  (syntax-rules ()
    ((add-helper value) (+ helper value))))

(define-syntax literal-choice
  (syntax-rules (else)
    ((literal-choice else value) value)
    ((literal-choice other value) 0)))

(define-syntax choose
  (syntax-rules ()
    ((choose test consequent alternate)
     (if test consequent alternate))))

(define-syntax ordered
  (syntax-rules ()
    ((ordered 1) 11)
    ((ordered value) 22)))

(define-syntax ignore-first
  (syntax-rules ()
    ((ignore-first _ value) value)))

(define-syntax improper-tail
  (syntax-rules ()
    ((improper-tail first . rest) (quote rest))))

(define-syntax vector-sum
  (syntax-rules ()
    ((vector-sum #(left right)) (+ left right))))

(define-syntax string-pattern
  (syntax-rules ()
    ((string-pattern "ok") 42)
    ((string-pattern value) 0)))

(define (report name value)
  (display name)
  (display " ")
  (display value)
  (newline))

(define (swap-result)
  (let ((temporary 100)
        (left 20)
        (right 22))
    (swap-fixed! left right)
    (+ (+ left right) temporary)))

(report "swapFixed" (swap-result))
(report "addHelper" (let ((helper 1)) (add-helper 2)))
(report "chooseIf"
  (let ((if (lambda (value) (+ value 1))))
    (+ (if 40) (choose #t 1 0))))
(report "literalElse" (literal-choice else 9))
(report "literalShadow"
  (let ((else #t))
    (literal-choice else 9)))
(report "orderedSum" (+ (ordered 1) (ordered 7)))
(report "ignoreFirst" (ignore-first 9 42))
(report "improperTail" (car (improper-tail 1 42 3)))
(report "vectorSum" (vector-sum #(20 22)))
(report "stringOk" (string-pattern "ok"))
