(import (scheme base)
        (scheme write)
        (scheme process-context)
        (npl data generator)
        (npl list)
        (prefix (srfi 158) s158:))

(include "framework.scm")

(define (main)
  (test-equal "generator"
             (lambda () (generator->list (generator 1 2 3)))
             '(1 2 3))
  (test-equal "make-iota-generator"
             (lambda () (generator->list (make-iota-generator 4 10 2)))
             '(10 12 14 16))
  (test-equal "make-range-generator"
             (lambda () (generator->list (make-range-generator 0 5)))
             '(0 1 2 3 4))
  (test-equal "unbounded make-range-generator"
             (lambda () (generator->list (make-range-generator 3) 3))
             '(3 4 5))
  (test-identity "coroutine stays exhausted"
                 (lambda ()
                   (let ((gen (make-coroutine-generator
                               (lambda (yield) (yield 1)))))
                     (gen)
                     (and (eof-object? (gen)) (eof-object? (gen)))))
                 #t)
  (test-equal "list->generator"
             (lambda () (generator->list (list->generator '(1 2 3))))
             '(1 2 3))
  (test-equal "vector->generator"
             (lambda () (generator->list (vector->generator '#(1 2 3))))
             '(1 2 3))
  (test-equal "reverse-vector->generator"
             (lambda ()
               (generator->list (reverse-vector->generator '#(1 2 3))))
             '(3 2 1))
  (test-equal "string->generator"
             (lambda () (generator->list (string->generator "abc")))
             '(#\a #\b #\c))
  (test-equal "bytevector->generator"
             (lambda () (generator->list (bytevector->generator #u8(1 2 3))))
             '(1 2 3))
  (test-equal "make-unfold-generator"
             (lambda ()
               (generator->list
                (make-unfold-generator (lambda (n) (= n 3))
                                       (lambda (n) (* n n))
                                       (lambda (n) (+ n 1))
                                       0)))
             '(0 1 4))
  (test-equal "make-coroutine-generator"
             (lambda ()
               (generator->list
                (make-coroutine-generator
                 (lambda (yield) (yield 1) (yield 2)))))
             '(1 2))
  (test-equal "gcons*"
             (lambda ()
               (generator->list (gcons* 'a 'b (list->generator '(1 2)))))
             '(a b 1 2))
  (test-equal "gappend"
             (lambda ()
               (generator->list
                (gappend (list->generator '(1)) (list->generator '(2 3)))))
             '(1 2 3))
  (test-equal "gmap"
             (lambda ()
               (generator->list
                (gmap + (list->generator '(1 2)) (list->generator '(10 20)))))
             '(11 22))
  (test-equal "gfilter"
             (lambda ()
               (generator->list
                (gfilter even? (list->generator '(1 2 3 4)))))
             '(2 4))
  (test-equal "gremove"
             (lambda ()
               (generator->list
                (gremove even? (list->generator '(1 2 3 4)))))
             '(1 3))
  (test-equal "gtake"
             (lambda ()
               (generator->list (gtake (list->generator '(1 2 3)) 2)))
             '(1 2))
  (test-equal "gdrop"
             (lambda ()
               (generator->list (gdrop (list->generator '(1 2 3)) 1)))
             '(2 3))
  (test-equal "gdrop-while"
             (lambda ()
               (generator->list
                (gdrop-while (lambda (x) (< x 3))
                             (list->generator '(1 2 3 1)))))
             '(3 1))
  (test-equal "gflatten"
             (lambda ()
               (generator->list
                (gflatten (list->generator '((1 2) (3))))))
             '(1 2 3))
  (test-equal "ggroup"
             (lambda ()
               (generator->list
                (ggroup (list->generator '(1 2 3 4 5)) 2)))
             '((1 2) (3 4) (5)))
  (test-identity "gmerge is lazy at construction"
                 (lambda ()
                   (let ((calls 0))
                     (gmerge <
                             (lambda () (set! calls (+ calls 1)) (eof-object))
                             (lambda () (set! calls (+ calls 1)) (eof-object)))
                     (= calls 0)))
                 #t)
  (test-equal "gmerge"
             (lambda ()
               (generator->list
                (gmerge < (list->generator '(1 4)) (list->generator '(2 3)))))
             '(1 2 3 4))
  (test-equal "gdelete"
             (lambda ()
               (generator->list (gdelete 'a (list->generator '(a b a)))))
             '(b))
  (test-equal "gdelete-neighbor-dups"
             (lambda ()
               (generator->list
                (gdelete-neighbor-dups (list->generator '(a a b)))))
             '(a b))
  (test-equal "gindex"
             (lambda ()
               (generator->list
                (gindex (list->generator '(a b c d))
                        (list->generator '(0 2)))))
             '(a c))
  (test-equal "gselect"
             (lambda ()
               (generator->list
                (gselect (list->generator '(a b c))
                         (list->generator '(#t #f #t)))))
             '(a c))
  (test-equal "generator->reverse-list"
             (lambda ()
               (generator->reverse-list (list->generator '(1 2 3))))
             '(3 2 1))
  (test-equal "generator-count"
              (lambda ()
                (generator-count even? (list->generator '(1 2 3 4))))
              2)
  (test-identity "generator-any"
                 (lambda ()
                   (generator-any even? (list->generator '(1 3 4))))
                 #t)
  (test-identity "generator-every"
                 (lambda ()
                   (generator-every positive? (list->generator '(1 2))))
                 #t)
  (test-equal "generator-find"
              (lambda ()
                (generator-find even? (list->generator '(1 2 3))))
              2)
  (test-equal "generator-map->list"
             (lambda ()
               (generator-map->list (lambda (x) (* x x))
                                    (list->generator '(1 2 3))))
             '(1 4 9))
  (test-equal "generator-unfold"
             (lambda ()
               (generator-unfold (list->generator '(1 2 3)) unfold))
             '(1 2 3))
  (test-equal "list-accumulator"
             (lambda ()
               (let ((accumulate (list-accumulator)))
                 (accumulate 1)
                 (accumulate 2)
                 (accumulate (eof-object))))
             '(1 2))
  (test-equal "sum-accumulator"
              (lambda ()
                (let ((accumulate (sum-accumulator)))
                  (accumulate 1)
                  (accumulate 2)
                  (accumulate (eof-object))))
              3)
  (test-equal "srfi 158 alias"
             (lambda ()
               (s158:generator->list (s158:generator 1 2)))
             '(1 2))
  (finish-tests "srfi-158"))
(main)
