(import (scheme base)
        (scheme write)
        (scheme process-context)
        (prefix (npl data collection) c:)
        (prefix (srfi 44) s44:))

(include "framework.scm")

(define (main)
  (test-identity "collection?"
                 (lambda ()
                   (and (c:collection? '(1 2))
                        (c:collection? '#(1 2))
                        (c:collection? "ab")
                        (not (c:collection? 42))))
                 #t)
  (test-equal "collection-name"
             (lambda ()
               (list (c:collection-name '(1)) (c:collection-name '#(1))
                     (c:collection-name "a")))
             '(list vector string))
  (test-equal "collection-size"
              (lambda ()
                (+ (c:collection-size '(1 2))
                   (c:collection-size '#(1 2))
                   (c:collection-size "ab")))
              6)
  (test-identity "collection-empty?"
                 (lambda ()
                   (and (c:collection-empty? '())
                        (c:collection-empty? '#())
                        (c:collection-empty? "")))
                 #t)
  (test-equal "collection-count"
              (lambda ()
                (+ (c:collection-count '(1 2 1) 1)
                   (c:collection-count '#(1 2 1) 1)
                   (c:collection-count "aba" #\a)))
              6)
  (test-identity "collection equivalence is eqv?"
                 (lambda ()
                   (and (zero? (c:collection-count '(1.0) 1))
                        (not (c:list-contains? '(1.0) 1))))
                 #t)
  (test-equal "collection-get-any"
             (lambda ()
               (list (c:collection-get-any '(1 2))
                     (c:collection-get-any '() (lambda () 'none))))
             '(1 none))
  (test-equal "collection->list"
             (lambda ()
               (list (c:collection->list '(1)) (c:collection->list '#(1))
                     (c:collection->list "a")))
             '((1) (1) (#\a)))
  (test-identity "collection->list copies the spine"
                 (lambda ()
                   (let* ((value (list 1 2))
                          (copy (c:collection->list value)))
                     (set-car! copy 9)
                     (equal? value '(1 2))))
                 #t)
  (test-equal "collection-copy"
             (lambda ()
               (list (c:collection-copy '(1)) (c:collection-copy '#(1))
                     (c:collection-copy "a")))
             '((1) #(1) "a"))
  (test-equal "collection-clear"
             (lambda ()
               (list (c:collection-clear '(1)) (c:collection-clear '#(1))
                     (c:collection-clear "a")))
             '(() #() ""))
  (test-equal "collection-fold-left"
              (lambda ()
                (call-with-values
                  (lambda ()
                    (c:collection-fold-left
                     '(1 2 3)
                     (lambda (value total) (values #t (+ value total)))
                     0))
                  (lambda (total) total)))
              6)
  (test-equal "collection-fold-right"
              (lambda ()
                (call-with-values
                  (lambda ()
                    (c:collection-fold-right
                     '#(1 2 3)
                     (lambda (value total) (values #t (+ (* value 10) total)))
                     0))
                  (lambda (total) total)))
              60)
  (test-equal "collection-fold-keys-left"
             (lambda ()
               (call-with-values
                 (lambda ()
                   (c:collection-fold-keys-left
                    "ab"
                    (lambda (index value keys)
                      (values #t (cons (cons index value) keys)))
                    '()))
                 (lambda (keys) (reverse keys))))
             '((0 . #\a) (1 . #\b)))
  (test-equal "collection-fold-keys-right"
             (lambda ()
               (call-with-values
                 (lambda ()
                   (c:collection-fold-keys-right
                    '#(10 20)
                    (lambda (index value keys)
                      (values #t (cons (cons index value) keys)))
                    '()))
                 (lambda (keys) keys)))
             '((0 . 10) (1 . 20)))
  (test-identity "collection classifications"
                 (lambda ()
                   (and (not (c:ordered-collection? '(1)))
                        (c:directional-collection? '#(1))
                        (c:bag? "a")
                        (not (c:limited-collection? '(1)))
                        (c:limited-collection? '#(1))
                        (c:purely-mutable-collection? "a")
                        (not (c:purely-mutable-collection? '(1)))
                        (c:flexible-sequence? '(1))
                        (not (c:flexible-sequence? '#(1)))))
                 #t)
  (test-equal "make-list without arguments"
              (lambda () (c:list-size (c:make-list)))
              0)
  (test-equal "list-size and access"
             (lambda ()
               (list (c:list-size '(1 2)) (c:list-empty? '())
                     (c:list-contains? '(1 2) 2) (c:list-ref '(1 2 3) 1)
                     (c:list-get-any '(1 2)) (c:list-get-left '(1 2))
                     (c:list-get-right '(1 2))))
             '(2 #t #t 2 1 1 2))
  (test-identity "list-ref absence thunk"
                 (lambda ()
                   (equal? (c:list-ref '() 0 (lambda () 'missing)) 'missing))
                 #t)
  (test-equal "list-copy range"
             (lambda () (c:list-copy '(10 20 30) 1 3))
             '(20 30))
  (test-equal "list-count"
              (lambda () (c:list-count '(1 2 1) 1))
              2)
  (test-identity "list="
                 (lambda () (c:list= = '(1 2) '(1 2) '(1 2)))
                 #t)
  (test-equal "list-add and set"
             (lambda ()
               (list (c:list-add '(1) 2) (c:list-add! '(1) 2)
                     (c:list-set '(1 2) 1 9)))
             '((1 2) (1 2) (1 9)))
  (test-equal "list-set! returns the list"
             (lambda ()
               (let ((value (list 1 2)))
                 (c:list-set! value 0 9)
                 value))
             '(9 2))
  (test-equal "list insertion"
             (lambda ()
               (list (c:list-insert-left '(1) 0)
                     (c:list-insert-right '(1) 2)
                     (c:list-insert '(1 3) 1 2)))
             '((0 1) (1 2) (1 2 3)))
  (test-equal "list deletion"
             (lambda ()
               (list (c:list-delete '(1 2 1) 1)
                     (c:list-delete-all '(1 2 1) 1)
                     (c:list-delete-at '(1 2) 0)))
             '((2 1) (2) (2)))
  (test-equal "list-delete-left returns two values"
             (lambda ()
               (call-with-values (lambda () (c:list-delete-left '(1 2)))
                 list))
             '((2) 1))
  (test-equal "list-delete-right returns two values"
             (lambda ()
               (call-with-values (lambda () (c:list-delete-right '(1 2)))
                 list))
             '((1) 2))
  (test-equal "list-replace-from"
             (lambda () (c:list-replace-from '(1 2 3) 1 '(8 9)))
             '(1 8 9))
  (test-equal "vector access"
             (lambda ()
               (list (c:vector-size '#(1 2)) (c:vector-empty? '#())
                     (c:vector-contains? '#(1 2) 2)
                     (c:vector-count '#(1 2 1) 1)
                     (c:vector-ref '#(1 2) 1)
                     (c:vector-get-left '#(1 2))
                     (c:vector-get-right '#(1 2))))
             '(2 #t #t 2 2 1 2))
  (test-identity "vector-ref absence thunk"
                 (lambda ()
                   (equal? (c:vector-ref '#() 0 (lambda () 'missing))
                           'missing))
                 #t)
  (test-equal "vector-set and replace"
             (lambda ()
               (list (c:vector-set '#(1 2) 0 9)
                     (c:vector-replace-from '#(1 2 3) 1 '#(8 9))))
             '(#(9 2) #(1 8 9)))
  (test-equal "vector-set! returns the vector"
             (lambda ()
               (let ((value (vector 1 2)))
                 (c:vector-set! value 0 9)
                 value))
             '#(9 2))
  (test-equal "vector-replace-from! returns and snapshots"
             (lambda ()
               (let ((value (vector 'a 'b 'c)))
                 (c:vector-replace-from! value 1 value 0 2)
                 value))
             '#(a a b))
  (test-identity "vector="
                 (lambda () (c:vector= = '#(1 2) '#(1 2)))
                 #t)
  (test-equal "string access"
             (lambda ()
               (list (c:string-size "ab") (c:string-empty? "")
                     (c:string-contains? "ab" #\a)
                     (c:string-count "aba" #\a)
                     (c:string-ref "ab" 1)
                     (c:string-get-left "ab")
                     (c:string-get-right "ab")))
             '(2 #t #t 2 #\b #\a #\b))
  (test-identity "string-ref absence thunk"
                 (lambda ()
                   (equal? (c:string-ref "" 0 (lambda () 'missing)) 'missing))
                 #t)
  (test-equal "string-set and replace"
             (lambda ()
               (list (c:string-set "ab" 0 #\z)
                     (c:string-replace-from "abc" 1 "89")))
             '("zb" "a89"))
  (test-equal "string-set! returns the string"
             (lambda ()
               (let ((value (string-copy "ab")))
                 (c:string-set! value 0 #\z)
                 value))
             "zb")
  (test-equal "string-replace-from! returns and snapshots"
             (lambda ()
               (let ((value (string-copy "abc")))
                 (c:string-replace-from! value 1 value 0 2)
                 value))
             "aab")
  (test-identity "string="
                 (lambda () (c:string= char=? "ab" "ab"))
                 #t)
  (test-equal "generic sequence access"
             (lambda ()
               (list (c:sequence-size '(1)) (c:sequence-ref '#(1 2) 1)
                     (c:sequence-get-left "ab")
                     (c:sequence-get-right '(1 2))))
             '(1 2 #\a 2))
  (test-equal "srfi 44 alias"
              (lambda () (s44:collection-size '(1 2 3)))
              3)
  (finish-tests "srfi-44"))
(main)
