(import (scheme base)
        (scheme write)
        (scheme process-context)
        (npl data stream)
        (prefix (srfi 41) s41:))

(include "framework.scm")

(define-stream (nats n)
  (stream-cons n (nats (+ n 1))))

(define (main)
  (test-equal "stream"
             (lambda () (stream->list (stream 1 2 3)))
             '(1 2 3))
  (test-equal "stream-map"
             (lambda ()
               (stream->list (stream-map (lambda (x) (* x x))
                                         (stream-range 0 5))))
             '(0 1 4 9 16))
  (test-equal "stream-filter"
             (lambda () (stream->list (stream-filter even? (stream-range 0 8))))
             '(0 2 4 6))
  (test-equal "stream-take"
             (lambda () (stream->list (stream-take 4 (stream-from 10 2))))
             '(10 12 14 16))
  (test-equal "stream-take-while"
             (lambda ()
               (stream->list (stream-take-while (lambda (x) (< x 3))
                                                (stream-from 0))))
             '(0 1 2))
  (test-equal "stream-length"
              (lambda () (stream-length (stream 1 2 3)))
              3)
  (test-equal "stream-ref"
              (lambda () (stream-ref (stream-from 1) 5))
              6)
  (test-equal "stream-append"
             (lambda () (stream->list (stream-append (stream 1 2) (stream 3))))
             '(1 2 3))
  (test-equal "stream-concat"
             (lambda ()
               (stream->list (stream-concat (stream (stream 1 2) (stream 3)))))
             '(1 2 3))
  (test-equal "stream-reverse"
             (lambda () (stream->list (stream-reverse (stream 1 2 3))))
             '(3 2 1))
  (test-equal "stream-scan"
             (lambda () (stream->list (stream-scan + 0 (stream 1 2 3))))
             '(0 1 3 6))
  (test-equal "stream-iterate"
             (lambda ()
               (stream->list 4 (stream-iterate (lambda (x) (+ x 1)) 0)))
             '(0 1 2 3))
  (test-equal "stream-unfold"
             (lambda ()
               (stream->list
                (stream-unfold (lambda (x) (* x x))
                               (lambda (x) (< x 5))
                               (lambda (x) (+ x 1))
                               0)))
             '(0 1 4 9 16))
  (test-identity "stream-match"
                 (lambda ()
                   (stream-match (stream 1 2 3)
                                 (() 'empty)
                                 ((x . rest) x)
                                 (_ 'other)))
                 1)
  (test-equal "stream-of"
             (lambda ()
               (stream->list (stream-of (* x x) (x in (stream 1 2 3)))))
             '(1 4 9))
  (test-equal "stream-zip"
             (lambda ()
               (stream->list (stream-zip (stream 1 2) (stream 'a 'b))))
             '((1 a) (2 b)))
  (test-equal "stream-unfolds"
             (lambda ()
               (call-with-values
                (lambda ()
                  (stream-unfolds
                   (lambda (n)
                     (values (+ n 1)
                             (if (> n 2) '() (list n))
                             (if (> n 3) '() (list n))))
                   0))
                (lambda (a b) (list (stream->list a) (stream->list b)))))
             '((0 1 2) (0 1 2 3)))
  (test-identity "stream? rejects lists"
                 (lambda () (stream? '(1 2)))
                 #f)
  (test-identity "stream-null? rejects lists"
                 (lambda () (stream-null? '()))
                 #f)
  (test-identity "stream-cons does not force the head"
                 (lambda () (stream? (stream-cons (/ 1 0) stream-null)))
                 #t)
  (test-equal "stream-car does not force the tail"
              (lambda () (stream-car (stream-cons 1 (/ 1 0))))
              1)
  (test-identity "stream-filter is suspended"
                 (lambda ()
                   (stream? (stream-filter (lambda (x) #f)
                                           (stream-from 0))))
                 #t)
  (test-equal "stream-map uses the shortest input"
             (lambda ()
               (stream->list (stream-map + (stream 1 2) (stream 10))))
             '(11))
  (test-identity "port->stream does not read at construction"
                 (lambda ()
                   (let* ((port (open-input-string "ab"))
                          (stream (port->stream port)))
                     (char=? (read-char port) #\a)))
                 #t)
  (test-identity "stream-unfolds skips without blocking"
                 (lambda ()
                   (call-with-values
                    (lambda ()
                      (stream-unfolds
                       (lambda (n) (values (+ n 1) (list n) #f))
                       0))
                    (lambda (values other)
                      (= (stream-ref (stream-take 1 values) 0) 0))))
                 #t)
  (test-equal "stream-of with a filter"
             (lambda ()
               (stream->list
                (stream-of (* x x) (x in (stream 1 2 3 4)) (even? x))))
             '(4 16))
  (test-equal "stream-of with is"
             (lambda ()
               (stream->list (stream-of (list a b) (a in (stream 1 2))
                                        (b is 9))))
             '((1 9) (2 9)))
  (test-identity "stream-match nested pattern"
                 (lambda ()
                   (stream-match (stream 1 2)
                                 (() 'empty)
                                 ((x y) (+ x y))
                                 (_ 'other)))
                 3)
  (test-identity "stream-match fender falls through"
                 (lambda ()
                   (stream-match (stream 1)
                                 ((x) #f 'no)
                                 ((x) 'yes)
                                 (_ 'other)))
                 'yes)
  (test-identity "stream-reverse does not force elements"
                 (lambda ()
                   (let ((reversed
                          (stream-reverse (stream 1 (/ 1 0) 3))))
                     (and (= (stream-ref reversed 0) 3)
                          (= (stream-ref reversed 2) 1))))
                 #t)
  (test-identity "define-stream recursion"
                 (lambda ()
                   (equal? (stream->list (stream-take 3 (nats 0))) '(0 1 2)))
                 #t)
  (test-equal "srfi 41 alias"
             (lambda () (s41:stream->list (s41:stream 1 2)))
             '(1 2))
  (finish-tests "srfi-41"))
(main)
