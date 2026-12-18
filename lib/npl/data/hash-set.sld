;; (npl data hash-set) — Persistent Immutable Hash Set backed by 32-way HAMT.
;;
;; Immutable <hash-set> values support structural sharing and lock-free
;; concurrent read sharing across threads.
(define-library (npl data hash-set)
  (export hash-set hash-set?
          hash-set-contains? hash-set-adjoin hash-set-delete
          hash-set-union hash-set-intersection hash-set-difference
          hash-set-fold hash-set-size hash-set-empty?
          hash-set->list list->hash-set hash-set=?)
  (import (scheme base)
          (scheme case-lambda)
          (npl comparator)
          (npl data hash-map))
  (begin
    (define-record-type <hash-set>
      (%make-hash-set map cmp)
      hash-set?
      (map hs-map)
      (cmp hs-cmp))

    (define (check-hs s who)
      (unless (hash-set? s)
        (error (string-append who ": expected hash-set") s)))

    (define (empty-hash-set-with cmp)
      (%make-hash-set (if cmp (hash-map cmp) (hash-map)) cmp))

    (define (hash-set . args)
      (let-values (((cmp base elems)
                    (if (and (pair? args) (comparator? (car args)))
                        (values (car args) (hash-map (car args)) (cdr args))
                        (values #f (hash-map) args))))
        (let loop ((xs elems) (m base))
          (if (null? xs)
              (%make-hash-set m cmp)
              (loop (cdr xs) (hash-map-set m (car xs) #t))))))

    (define (hash-set-size s)
      (check-hs s "hash-set-size")
      (hash-map-size (hs-map s)))

    (define (hash-set-empty? s)
      (check-hs s "hash-set-empty?")
      (hash-map-empty? (hs-map s)))

    (define (hash-set-contains? s elem)
      (check-hs s "hash-set-contains?")
      (hash-map-contains? (hs-map s) elem))

    (define (hash-set-adjoin s . elems)
      (check-hs s "hash-set-adjoin")
      (let loop ((xs elems) (m (hs-map s)))
        (if (null? xs)
            (%make-hash-set m (hs-cmp s))
            (loop (cdr xs) (hash-map-set m (car xs) #t)))))

    (define (hash-set-delete s . elems)
      (check-hs s "hash-set-delete")
      (let loop ((xs elems) (m (hs-map s)))
        (if (null? xs)
            (%make-hash-set m (hs-cmp s))
            (loop (cdr xs) (hash-map-delete m (car xs))))))

    (define (hash-set-fold proc init s)
      (check-hs s "hash-set-fold")
      (hash-map-fold (lambda (k _v acc) (proc k acc)) init (hs-map s)))

    (define (hash-set->list s)
      (check-hs s "hash-set->list")
      (hash-map-keys (hs-map s)))

    (define list->hash-set
      (case-lambda
        ((xs) (list->hash-set xs #f))
        ((xs cmp)
         (let ((base (if cmp (hash-map cmp) (hash-map))))
           (let loop ((rest xs) (m base))
             (if (null? rest)
                 (%make-hash-set m cmp)
                 (loop (cdr rest) (hash-map-set m (car rest) #t))))))))

    (define (hash-set-union s1 s2)
      (check-hs s1 "hash-set-union")
      (check-hs s2 "hash-set-union")
      (%make-hash-set (hash-map-union (hs-map s1) (hs-map s2)) (hs-cmp s1)))

    (define (hash-set-intersection s1 s2)
      (check-hs s1 "hash-set-intersection")
      (check-hs s2 "hash-set-intersection")
      (let-values (((smaller larger)
                    (if (<= (hash-set-size s1) (hash-set-size s2))
                        (values s1 s2)
                        (values s2 s1))))
        (hash-set-fold
          (lambda (e acc)
            (if (hash-set-contains? larger e) (hash-set-adjoin acc e) acc))
          (empty-hash-set-with (hs-cmp s1))
          smaller)))

    (define (hash-set-difference s1 s2)
      (check-hs s1 "hash-set-difference")
      (check-hs s2 "hash-set-difference")
      (hash-set-fold
        (lambda (e acc) (hash-set-delete acc e))
        s1 s2))

    (define (hash-set=? s1 s2)
      (check-hs s1 "hash-set=?")
      (check-hs s2 "hash-set=?")
      (and (= (hash-set-size s1) (hash-set-size s2))
           (hash-set-fold (lambda (e acc) (and acc (hash-set-contains? s2 e)))
                          #t s1)
           (or (eq? (hs-cmp s1) (hs-cmp s2))
               (hash-set-fold (lambda (e acc) (and acc (hash-set-contains? s1 e)))
                              #t s2))))))
