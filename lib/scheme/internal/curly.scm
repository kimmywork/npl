; Shared SRFI 105 mapping of a list already read from braces. PAIR-DATUM?
; distinguishes ordinary pairs from the source reader's tagged atomic datums.
(define (curly-proper? items pair-datum?)
  (let loop ((slow items) (fast items))
    (cond
      ((null? fast) #t)
      ((not (pair-datum? fast)) #f)
      (else
       (let ((next (cdr fast)))
         (cond
           ((null? next) #t)
           ((not (pair-datum? next)) #f)
           (else
            (let ((slow (cdr slow)) (fast (cdr next)))
              (if (eq? slow fast)
                  (null? fast)
                  (loop slow fast))))))))))

(define (curly-map-list items mixed-tag)
  (cond
    ((null? items) items)
    ((null? (cdr items)) (car items))
    ((null? (cdr (cdr items))) items)
    (else
     (let ((operator (car (cdr items))))
       (let loop ((rest (cdr items)) (args (cons (car items) ())))
         (cond
           ((null? rest) (cons operator (reverse args)))
           ((null? (cdr rest)) (cons mixed-tag items))
           ((equal? operator (car rest))
            (loop (cdr (cdr rest)) (cons (car (cdr rest)) args)))
           (else (cons mixed-tag items))))))))
