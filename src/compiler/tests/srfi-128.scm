(import (scheme base)
        (scheme char)
        (scheme write)
        (scheme process-context)
        (npl comparator)
        (prefix (srfi 128) s:))

(include "framework.scm")

(define-record-type tag
  (make-tag value)
  tag?
  (value tag-value))

(define-record-type plain
  (make-plain value)
  plain?
  (value plain-value))

(define (main)
  (define real (make-comparator real? = < number-hash))
  (test-identity "comparator?" (lambda () (comparator? real)) #t)
  (test-identity "ordered?" (lambda () (comparator-ordered? real)) #t)
  (test-identity "hashable?" (lambda () (comparator-hashable? real)) #t)
  (test-identity "test type" (lambda () (comparator-test-type real 1)) #t)
  (test-identity "check type failure"
                 (lambda ()
                   (guard (e (#t #t))
                     (comparator-check-type real 'x)
                     #f))
                 #t)
  (test-identity "=? " (lambda () (=? real 1 1)) #t)
  (test-identity "<? " (lambda () (<? real 1 2)) #t)
  (test-identity ">? " (lambda () (>? real 2 1)) #t)
  (test-identity "<=?" (lambda () (<=? real 2 2)) #t)
  (test-identity ">=?" (lambda () (>=? real 2 1)) #t)
  (test-identity "variadic comparisons"
                 (lambda ()
                   (and (=? real 1 1 1)
                        (<? real 1 2 3)
                        (<=? real 1 1 2)
                        (>=? real 3 2 1)))
                 #t)
  (test-identity "number hash exactness"
                 (lambda ()
                   (= (comparator-hash real 1)
                      (comparator-hash real 1.0)))
                 #t)
  (test-identity "single-argument hash function"
                 (lambda ()
                   (= 7 (comparator-hash
                         (make-comparator integer? = < (lambda (value) 7))
                         3)))
                 #t)
  (test-identity "number-hash infinity"
                 (lambda () (exact-integer? (number-hash +inf.0)))
                 #t)
  (test-equal "comparator-max"
              (lambda () (comparator-max real 1 3 2))
              3)
  (test-equal "comparator-min"
              (lambda () (comparator-min real 1 3 2))
              1)
  (test-equal "comparator-max-in-list"
              (lambda () (comparator-max-in-list real '(1 5 2)))
              5)
  (test-identity "comparator-if<=>"
                 (lambda ()
                   (comparator-if<=> real 1 2 'less 'equal 'greater))
                 'less)
  (test-identity "comparator-if<=> default comparator"
                 (lambda () (comparator-if<=> 1 2 'less 'equal 'greater))
                 'less)
  (test-identity "default comparator ordering"
                 (lambda () (<? (make-default-comparator) 1 2))
                 #t)
  (test-identity "default comparator number equality"
                 (lambda () (=? (make-default-comparator) 1 1.0))
                 #t)
  (test-identity "list comparator"
                 (lambda ()
                   (=? list-comparator '(1 2) '(1 2)))
                 #t)
  (test-identity "list comparator ordering"
                 (lambda () (<? list-comparator '(1 2) '(1 3)))
                 #t)
  (test-identity "vector comparator"
                 (lambda ()
                   (=? vector-comparator '#(1 2) '#(1 2)))
                 #t)
  (test-identity "vector comparator ordering"
                 (lambda () (<? vector-comparator '#(1) '#(1 2)))
                 #t)
  (test-identity "pair comparator ordering"
                 (lambda ()
                   (<? (make-pair-comparator real real) '(1 . 2) '(1 . 3)))
                 #t)
  (test-identity "pair comparator type test"
                 (lambda ()
                   (not (comparator-test-type
                         (make-pair-comparator real real) '(1 . x))))
                 #t)
  (test-identity "string comparator"
                 (lambda () (=? string-comparator "ab" "ab"))
                 #t)
  (test-identity "default comparator"
                 (lambda () (=? default-comparator '(1 2) '(1 2)))
                 #t)
  (test-identity "registered default comparator"
                 (lambda ()
                   (comparator-register-default!
                    (make-comparator
                     tag?
                     (lambda (left right)
                       (= (tag-value left) (tag-value right)))
                     (lambda (left right)
                       (< (tag-value left) (tag-value right)))
                     (lambda (value) 5)))
                   (and (=? default-comparator (make-tag 1) (make-tag 1))
                        (<? default-comparator (make-tag 1) (make-tag 2))))
                 #t)
  (test-identity "registered comparator without hash stays consistent"
                 (lambda ()
                   (comparator-register-default!
                    (make-comparator
                     plain?
                     (lambda (left right)
                       (= (plain-value left) (plain-value right)))
                     (lambda (left right)
                       (< (plain-value left) (plain-value right)))
                     #f))
                   (= (comparator-hash default-comparator (make-plain 1))
                      (comparator-hash default-comparator (make-plain 1))))
                 #t)
  (test-equal "comparator-if<=> evaluates operands once"
              (lambda ()
                (let ((count 0))
                  (comparator-if<=>
                   real
                   (begin (set! count (+ count 1)) 1)
                   (begin (set! count (+ count 1)) 2)
                   'less 'equal 'greater)
                  count))
              2)
  (test-identity "standard hash predicates"
                 (lambda ()
                   (and (exact-integer? (boolean-hash #t))
                        (exact-integer? (char-hash #\a))
                        (exact-integer? (char-ci-hash #\A))
                        (exact-integer? (string-hash "a"))
                        (exact-integer? (string-ci-hash "A"))
                        (exact-integer? (symbol-hash 'a))
                        (exact-integer? (default-hash '(1 "a" #\b)))
                        (exact-integer? (hash-bound))
                        (exact-integer? (hash-salt))))
                 #t)
  (test-identity "standard comparators"
                 (lambda ()
                   (and (=? boolean-comparator #f #f)
                        (=? char-comparator #\a #\a)
                        (=? char-ci-comparator #\A #\a)
                        (=? string-ci-comparator "A" "a")
                        (=? real-comparator 1 1.0)
                        (=? eq-comparator 'a 'a)
                        (=? eqv-comparator 1 1)
                        (=? equal-comparator '(1) '(1))
                        (=? (make-eq-comparator) 'a 'a)
                        (=? (make-eqv-comparator) 1 1)
                        (=? (make-equal-comparator) '(1) '(1))))
                 #t)
  (test-identity "comparator accessors"
                 (lambda ()
                   (and ((comparator-type-test-predicate real) 1)
                        ((comparator-equality-predicate real) 1 1)
                        ((comparator-ordering-predicate real) 1 2)
                        (exact-integer? ((comparator-hash-function real) 1))))
                 #t)
  (test-identity "explicit composite constructors"
                 (lambda ()
                   (and (=? (make-list-comparator real list? null? car cdr)
                            '(1 2) '(1 2))
                        (=? (make-vector-comparator real vector? vector-length
                                                    vector-ref)
                            '#(1 2) '#(1 2))))
                 #t)
  (test-equal "comparator-min-in-list"
              (lambda () (comparator-min-in-list real '(3 1 2)))
              1)
  (test-identity "srfi 128 alias"
                 (lambda () (s:comparator? s:default-comparator))
                 #t)
  (finish-tests "srfi-128"))
(main)
