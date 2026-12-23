(import (scheme base) (scheme write) (npl internal primitive)
        (relocation state))

(define-c-primitive (%make-pair) any "npl_separate_gc_make_pair")
(define-c-primitive (%moved? (value any)) any "npl_separate_gc_moved")
(define-c-primitive (%collect) any "npl_separate_gc_collect")
(define-c-primitive (%root-count) any "npl_separate_gc_root_count")

(define (read-after-collection)
  (%collect)
  saved)

(define (check)
  (let ((before (%root-count)))
    (store-pair! (%make-pair))
    (let ((value (read-after-collection)))
      (unless (and (%moved? value) (equal? value '((701 . 702) . 703))
                   (= before (%root-count)))
        (error "separately compiled root was not forwarded" value before (%root-count))))))

(check)

(define (check-unwind)
  (let ((before (%root-count))
        (condition (list 'module-unwind)))
    (unless (eq? condition
                 (guard (caught (else caught))
                   (raise-after-store! (%make-pair) condition)
                   #f))
      (error "wrong exception crossing module boundary"))
    (unless (= before (%root-count))
      (error "roots leaked across module unwind" before (%root-count)))
    (let ((value (read-after-collection)))
      (unless (and (%moved? value) (equal? value '((701 . 702) . 703))
                   (= before (%root-count)))
        (error "separately compiled root was not forwarded after unwind" value)))))

(check-unwind)
(display "GC-ROOT-MODULE-OK\n")
