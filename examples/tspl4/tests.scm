; Tests for the TSPL4 Chapter 12 ports in examples/tspl4/tspl/.
; Run from examples/tspl4: ../../build/bin/npli tests.scm
(import (scheme base)
        (scheme write)
        (scheme case-lambda)
        (scheme complex)
        (scheme cxr)
        (scheme inexact)
        (npl test)
        (rename (tspl printer)
                (write pr-write)
                (display pr-display)
                (put-datum pr-put-datum))
        (tspl matrix)
        (tspl sort)
        (tspl sets)
        (tspl formatted-output)
        (tspl interpreter)
        (tspl oop)
        (tspl fft)
        (tspl unification)
        (tspl engines))

(test-begin "tspl4-chapter12")

;;; 12.1 Matrix and vector multiplication
(test-equal "matrix scalar*scalar" 12 (mul 3 4))
(test-equal "matrix scalar*vector"
  '#(#(1/2 1 3/2))
  (mul 1/2 '#(#(1 2 3))))
(test-equal "matrix scalar*matrix"
  '#(#(-6 4 2) #(6 0 10) #(-14 2 2))
  (mul -2 '#(#(3 -2 -1) #(-3 0 -5) #(7 -1 -1))))
(test-equal "matrix vector*matrix"
  '#(#(20 26))
  (mul '#(#(1 2 3)) '#(#(2 3) #(3 4) #(4 5))))
(test-equal "matrix matrix*vector"
  '#(#(20) #(26))
  (mul '#(#(2 3 4) #(3 4 5)) '#(#(1) #(2) #(3))))
(test-equal "matrix matrix*matrix"
  '#(#(14 20 26 32) #(32 47 62 77))
  (mul '#(#(1 2 3) #(4 5 6))
       '#(#(1 2 3 4) #(2 3 4 5) #(3 4 5 6))))
(test-assert "matrix type error"
  (guard (condition (else #t))
    (mul 'not-a-matrix 2)
    #f))
(test-assert "matrix mismatch error"
  (guard (condition (else #t))
    (mul '#(#(1 2)) '#(#(1 2)))
    #f))

;;; 12.2 Sorting
(test-equal "sort ascending" '(1 2 2 3 4 5) (sort < '(3 4 2 1 2 5)))
(test-equal "sort stable inexact/exact" '(0.5 1/2) (sort > '(0.5 1/2)))
(test-equal "sort stable exact/inexact" '(1/2 0.5) (sort > '(1/2 0.5)))
(test-equal "sort string" "sonic"
  (list->string (sort char>? (string->list "coins"))))
(test-equal "merge chars"
  '(#\a #\b #\c #\c #\d)
  (merge char<? '(#\a #\c) '(#\b #\c #\d)))
(test-equal "merge numbers"
  '(1/2 0.5 0.6 2/3 0.7 3/4)
  (merge < '(1/2 2/3 3/4) '(0.5 0.6 0.7)))
(test-equal "merge string" "tooled"
  (list->string (merge char>? (string->list "old") (string->list "toe"))))

;;; 12.3 Set constructor
(test-equal "set-of basic" '(a b c) (set-of x (x in '(a b c))))
(test-equal "set-of filter"
  '(2 4)
  (set-of x (x in '(1 2 3 4)) (even? x)))
(test-equal "set-of is"
  '((1 . 1) (2 . 4) (3 . 9))
  (set-of (cons x y) (x in '(1 2 3)) (y is (* x x))))
(test-equal "set-of cross product"
  '((a . 1) (a . 2) (b . 1) (b . 2))
  (set-of (cons x y) (x in '(a b)) (y in '(1 2))))
(test-equal "set-of deduplicates"
  '(2 4)
  (set-of x (x in '(1 2 2 3 4 4)) (even? x)))

;;; 12.5 Scheme printer
(test-equal "printer pair/vector"
  "(1 \"a\" #(b) #u8(1 2) . end)"
  (let ((out (open-output-string)))
    (pr-write '(1 "a" #(b) #u8(1 2) . end) out)
    (get-output-string out)))
(test-equal "printer display"
  "hi a #(1 x)"
  (let ((out (open-output-string)))
    (pr-display "hi" out)
    (write-char #\space out)
    (pr-display #\a out)
    (write-char #\space out)
    (pr-display '#(1 "x") out)
    (get-output-string out)))
(test-equal "printer char names and escapes"
  "(#\\newline #\\space #\\esc #\\page #\\vtab \"a\\n\\\"b\")"
  (let ((out (open-output-string)))
    (pr-write (list #\newline #\space #\x1b #\xc #\xb "a\n\"b") out)
    (get-output-string out)))
(define-record-type unknown-thing
  (make-unknown-thing)
  unknown-thing?)

(test-equal "printer placeholders"
  "(#<eof> #<procedure> #<unknown>)"
  (let ((out (open-output-string)))
    (pr-write (list (eof-object) car (make-unknown-thing)) out)
    (get-output-string out)))

;;; 12.6 Formatted output
(test-equal "formatted-output printf"
  "The string \"~\" displays as ~.\n"
  (let ((out (open-output-string)))
    (fprintf out "The string ~s displays as ~~.~%" "~")
    (get-output-string out)))
(test-equal "formatted-output display and write"
  "x 3 \"s\"\n"
  (let ((out (open-output-string)))
    (fprintf out "~a ~s ~s~%" 'x 3 "s")
    (get-output-string out)))

;;; 12.7 Meta-circular interpreter
(test-equal "interpret number" 3 (interpret 3))
(test-equal "interpret cons" '(3 . 4) (interpret '(cons 3 4)))
(test-equal "interpret lambda rest"
  '(a (b c d))
  (interpret '((lambda (x . y) (list x y)) 'a 'b 'c 'd)))
(test-equal "interpret call/cc"
  "HEY!"
  (interpret '(((call/cc (lambda (k) k)) (lambda (x) x)) "HEY!")))
(test-equal "interpret recursion"
  '(a d e)
  (interpret
    '((lambda (memq)
        (memq memq 'a '(b c a d e)))
      (lambda (memq x ls)
        (if (null? ls)
            #f
            (if (eq? (car ls) x)
                ls
                (memq memq x (cdr ls))))))))
(test-equal "interpret set! internal recursion"
  '(e d c b a)
  (interpret
    '((lambda (reverse)
        (set! reverse
          (lambda (ls new)
            (if (null? ls)
                new
                (reverse (cdr ls) (cons (car ls) new)))))
        (reverse '(a b c d e) '()))
      #f)))

;;; 12.8 Abstract objects
(define-object (kons kar kdr)
  ((get-car (lambda () kar))
   (get-cdr (lambda () kdr))
   (set-car! (lambda (x) (set! kar x)))
   (set-cdr! (lambda (x) (set! kdr x)))))
(test-equal "oop kons"
  '(a c)
  (let ((p (kons 'a 'b)))
    (send-message p set-cdr! 'c)
    (list (send-message p get-car) (send-message p get-cdr))))

(define-object (kons-count kar kdr)
  ((count 0))
  ((get-car (lambda ()
              (set! count (+ count 1))
              kar))
   (get-cdr (lambda ()
              (set! count (+ count 1))
              kdr))
   (accesses (lambda () count))))
(test-equal "oop local let* state"
  '(a b 2 b 3)
  (let ((p (kons-count 'a 'b)))
    (list (send-message p get-car)
          (send-message p get-cdr)
          (send-message p accesses)
          (send-message p get-cdr)
          (send-message p accesses))))

;;; 12.9 Fast Fourier transform
(define near?
  (lambda (a b)
    (< (magnitude (- a b)) 1e-9)))
(test-assert "fft impulse"
  (let ((got (dft '(0.0 1.0 0.0 0.0))))
    (and (near? (car got) 1.0)
         (near? (cadr got) -1.0i)
         (near? (caddr got) -1.0)
         (near? (cadddr got) +1.0i))))
(test-assert "fft constant"
  (let ((got (dft '(1.0 1.0 1.0 1.0))))
    (and (near? (car got) 4.0)
         (near? (cadr got) 0.0)
         (near? (caddr got) 0.0)
         (near? (cadddr got) 0.0))))

;;; 12.10 Unification
(test-equal "unify variable" 'y (unify 'x 'y))
(test-equal "unify clash" "clash" (unify '(f x y) '(g x y)))
(test-equal "unify shared constant"
  '(f (h) (h))
  (unify '(f x (h)) '(f (h) y)))
(test-equal "unify occurs check" "cycle" (unify '(f (g x) y) '(f y x)))
(test-equal "unify applies substitution"
  '(f (g x) (g x))
  (unify '(f (g x) y) '(f y (g x))))
(test-equal "unify repeated variable"
  '(f (g x) (g x))
  (unify '(f (g x) y) '(f y z)))

;;; 12.11 Multitasking with engines
; TSPL4 notes that fuel amounts are illustrative. Using timed-lambda charges
; one tick per call, so the book's engine examples consume fuel as described.
(define fibonacci
  (timed-lambda (n)
    (if (< n 2)
        n
        (+ (fibonacci (- n 1)) (fibonacci (- n 2))))))

(test-equal "engine completes"
  '(9 3)
  (let ((eng (make-engine (timed-lambda () 3))))
    (eng 10 list (lambda (new-eng) new-eng))))

(define mileage
  (lambda (thunk)
    (let loop ((eng (make-engine thunk)) (total-ticks 0))
      (eng 50
        (lambda (ticks value)
          (+ total-ticks (- 50 ticks)))
        (lambda (new-eng)
          (loop new-eng (+ total-ticks 50)))))))

(test-assert "engine preemption and mileage"
  (> (mileage (lambda () (fibonacci 10))) 50))

(define round-robin
  (lambda (engs)
    (if (null? engs)
        '()
        ((car engs) 1
          (lambda (ticks value)
            (cons value (round-robin (cdr engs))))
          (lambda (eng)
            (round-robin (append (cdr engs) (list eng))))))))

(test-equal "engine round-robin"
  '(1 1 2 3 5 8 13 21)
  (round-robin
    (map (lambda (x)
           (make-engine (lambda () (fibonacci x))))
         '(4 5 2 8 3 7 6 2))))

(test-end "tspl4-chapter12")
(finish-tests "tspl4-chapter12")
