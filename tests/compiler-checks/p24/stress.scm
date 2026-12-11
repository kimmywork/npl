(import (scheme base) (scheme write))

(define (cons-stress n acc)
  (if (= n 0)
      (length acc)
      (cons-stress (- n 1)
        (if (= (remainder n 100) 0)
            (cons n acc)
            (begin (cons n n) acc)))))

(define (float-stress n acc)
  (if (= n 0)
      acc
      (float-stress (- n 1) (+ acc 0.25))))

(define (closure-stress n acc)
  (if (= n 0)
      acc
      (let ((k (lambda (x) (+ x n))))
        (closure-stress (- n 1) (+ acc (k 1))))))

(define (cell-barrier-stress n)
  (let ((old-cell (cons '() '())))
    (let loop ((i 0))
      (if (= i n)
          (car old-cell)
          (begin
            (let ((captured 0))
              (let ((updater (lambda (v) (set! captured (cons v captured)) captured)))
                (updater i)
                (set-car! old-cell (cons i (car old-cell)))))
            (loop (+ i 1)))))))

(display (cons-stress 50000 '()))
(display "|")
(display (float-stress 20000 0.0))
(display "|")
(display (closure-stress 10000 0))
(display "|")
(display (length (cell-barrier-stress 5000)))
(newline)
