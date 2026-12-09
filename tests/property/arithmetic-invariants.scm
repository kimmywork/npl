;; Property tests solidifying historical compiler/runtime fixes:
;;   - 1d74bea / cd2ebd8: 62-bit fixnum + / - / * overflow transitions to exact bignums
;;   - b6cb8fd: quoted literal immutability across pairs, vectors, strings, bytevectors
;;   - 5ef6367: nested guard + dynamic-wind + parameterize unwind ordering
;;   - 017d811: first-class primitives invoked via apply with variable arity
(import (scheme base)
        (npl test)
        (npl test property))

(test-begin "pbt-arithmetic-and-historical-fixes")

;; 1. 62-bit fixnum boundary arithmetic & exact bignum overflow transitions
(define fixnum-boundaries
  (list -2305843009213693952 -2305843009213693951
        -4294967296 -1073741824 -536870913 -536870912 -1 0 1
        536870911 536870912 1073741824 4294967296
        2305843009213693950 2305843009213693951))

;; Regression: 64-bit range check in inline * must compare full 64-bit ov != 0
(let ((a 1073741824)
      (b 4294967296))
  (test-equal 4611686018427387904 (* a b)))

(for-each
  (lambda (a)
    (for-each
      (lambda (b)
        ;; Commutativity across fixnum/bignum boundary
        (test-equal (* a b) (* b a))
        (test-equal (+ a b) (+ b a))
        ;; Inverse cancellation
        (test-equal (- (+ a b) b) a)
        (test-equal (+ (- a b) b) a)
        ;; Distributivity over +1
        (test-equal (* a (+ b 1)) (+ (* a b) a))
        ;; Negation identity
        (test-equal (* (- a) b) (- (* a b))))
      fixnum-boundaries))
  fixnum-boundaries)

;; 2. Random algebraic laws for inline * / + / -
(test-property
  (lambda (a b c)
    (let ((ba (* a 1000000))
          (bb (* b 1000000)))
      (and (= (* a b) (* b a))
           (= (* a (+ b c)) (+ (* a b) (* a c)))
           (= (* ba bb) (* bb ba))
           (= (- (+ ba bb) bb) ba))))
  (list (exact-integer-generator)
        (exact-integer-generator)
        (exact-integer-generator))
  200)

;; 3. Quoted literal immutability (b6cb8fd)
(define (must-raise thunk)
  (guard (e (#t #t))
    (thunk)
    #f))

(let ((qpair '(1 . 2))
      (qvec  '#(10 20 30))
      (qstr  "immutable")
      (qbv   #u8(1 2 3)))
  (test-assert (must-raise (lambda () (set-car! qpair 9))))
  (test-assert (must-raise (lambda () (set-cdr! qpair 9))))
  (test-assert (must-raise (lambda () (vector-set! qvec 0 9))))
  (test-assert (must-raise (lambda () (string-set! qstr 0 #\X))))
  (test-assert (must-raise (lambda () (bytevector-u8-set! qbv 0 9))))
  (test-equal (car qpair) 1)
  (test-equal (vector-ref qvec 0) 10)
  (test-equal (string-ref qstr 0) #\i)
  (test-equal (bytevector-u8-ref qbv 0) 1))

;; 4. Nested guard + dynamic-wind + parameterize unwind ordering (5ef6367)
(define p (make-parameter 0))
(test-property
  (lambda (x y)
    (let ((log '()))
      (let ((res
              (guard (outer ((integer? outer) (list 'outer outer (p))))
                (parameterize ((p x))
                  (dynamic-wind
                    (lambda () (set! log (cons 'enter log)))
                    (lambda ()
                      (guard (inner ((string? inner) 'wrong))
                        (parameterize ((p y))
                          (raise (+ x y)))))
                    (lambda () (set! log (cons 'exit log))))))))
        (and (equal? res (list 'outer (+ x y) 0))
             (equal? (reverse log) '(enter exit))
             (= (p) 0)))))
  (list (exact-integer-generator) (exact-integer-generator))
  80)

;; 5. First-class primitives via apply with variable arity (017d811)
(test-property
  (lambda (a b c d)
    (let ((xs (list a b c d)))
      (and (= (apply + xs) (+ a b c d))
           (= (apply * xs) (* a b c d))
           (= (apply - xs) (- (- (- a b) c) d))
           (equal? (apply list xs) xs))))
  (list (exact-integer-generator)
        (exact-integer-generator)
        (exact-integer-generator)
        (exact-integer-generator))
  100)

(finish-tests "pbt-arithmetic-and-historical-fixes")
