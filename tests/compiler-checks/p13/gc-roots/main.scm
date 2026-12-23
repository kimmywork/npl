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
(display "GC-ROOT-MODULE-OK\n")
