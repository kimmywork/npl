;; (npl control conditions) — SRFI 226 condition component.
(define-library (npl control conditions)
  (export &condition condition? simple-conditions
          &message make-message-condition message-condition? condition-message
          &irritants make-irritants-condition irritants-condition? condition-irritants
          &who make-who-condition who-condition? condition-who
          &serious make-serious-condition serious-condition?
          &violation make-violation violation?
          &assertion make-assertion-violation assertion-violation?
          &implementation-restriction make-implementation-restriction-violation
          implementation-restriction-violation?
          &non-continuable make-non-continuable-violation non-continuable-violation?
          condition)
  (import (scheme base))
  (begin
    (define &condition '&condition)
    (define &message '&message)
    (define &irritants '&irritants)
    (define &who '&who)
    (define &serious '&serious)
    (define &violation '&violation)
    (define &assertion '&assertion)
    (define &implementation-restriction '&implementation-restriction)
    (define &non-continuable '&non-continuable)

    (define-record-type compound-condition
      (%make-compound components)
      compound-condition?
      (components compound-components))

    (define-record-type message-cond
      (make-message-condition message)
      message-condition-record?
      (message message-cond-message))

    (define-record-type irritants-cond
      (make-irritants-condition irritants)
      irritants-condition-record?
      (irritants irritants-cond-irritants))

    (define-record-type who-cond
      (make-who-condition who)
      who-condition-record?
      (who who-cond-who))

    (define-record-type simple-tag-cond
      (%make-tag-cond kind)
      tag-cond?
      (kind tag-cond-kind))

    (define (make-serious-condition) (%make-tag-cond 'serious))
    (define (make-violation) (%make-tag-cond 'violation))
    (define (make-assertion-violation) (%make-tag-cond 'assertion))
    (define (make-implementation-restriction-violation)
      (%make-tag-cond 'implementation-restriction))
    (define (make-non-continuable-violation) (%make-tag-cond 'non-continuable))

    (define (simple-condition? obj)
      (or (message-condition-record? obj)
          (irritants-condition-record? obj)
          (who-condition-record? obj)
          (tag-cond? obj)
          (error-object? obj)))

    (define (condition? obj)
      (or (compound-condition? obj) (simple-condition? obj)))

    (define (simple-conditions obj)
      (cond
        ((compound-condition? obj) (compound-components obj))
        ((simple-condition? obj) (list obj))
        (else (error "simple-conditions: not a condition" obj))))

    (define (condition . conds)
      (let loop ((xs conds) (acc '()))
        (if (null? xs)
            (if (and (pair? acc) (null? (cdr acc)))
                (car acc)
                (%make-compound (reverse acc)))
            (let ((parts (simple-conditions (car xs))))
              (loop (cdr xs) (append (reverse parts) acc))))))

    (define (find-component pred obj)
      (let loop ((xs (if (condition? obj) (simple-conditions obj) '())))
        (cond
          ((null? xs) #f)
          ((pred (car xs)) (car xs))
          (else (loop (cdr xs))))))

    (define (has-tag? kind obj)
      (and (find-component (lambda (c) (and (tag-cond? c) (eq? (tag-cond-kind c) kind))) obj) #t))

    (define (message-condition? obj)
      (or (and (find-component message-condition-record? obj) #t)
          (error-object? obj)))

    (define (condition-message obj)
      (let ((c (find-component message-condition-record? obj)))
        (cond
          (c (message-cond-message c))
          ((error-object? obj) (error-object-message obj))
          (else (error "condition-message: not a message condition" obj)))))

    (define (irritants-condition? obj)
      (or (and (find-component irritants-condition-record? obj) #t)
          (error-object? obj)))

    (define (condition-irritants obj)
      (let ((c (find-component irritants-condition-record? obj)))
        (cond
          (c (irritants-cond-irritants c))
          ((error-object? obj) (error-object-irritants obj))
          (else (error "condition-irritants: not an irritants condition" obj)))))

    (define (who-condition? obj)
      (and (find-component who-condition-record? obj) #t))

    (define (condition-who obj)
      (let ((c (find-component who-condition-record? obj)))
        (if c
            (who-cond-who c)
            (error "condition-who: not a who condition" obj))))

    (define (serious-condition? obj)
      (or (has-tag? 'serious obj) (violation? obj) (error-object? obj)))
    (define (violation? obj)
      (or (has-tag? 'violation obj)
          (assertion-violation? obj)
          (implementation-restriction-violation? obj)
          (non-continuable-violation? obj)))
    (define (assertion-violation? obj) (has-tag? 'assertion obj))
    (define (implementation-restriction-violation? obj)
      (has-tag? 'implementation-restriction obj))
    (define (non-continuable-violation? obj) (has-tag? 'non-continuable obj))))
