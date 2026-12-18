;; (npl data hash-map) — 32-way HAMT Persistent Immutable Hash Map.
;;
;; Non-destructive updates with structural sharing (O(log32 n) expected
;; lookup/insert/delete). Immutable <hash-map> values are safe to share
;; concurrently across threads without locking.
;;
;; Custom comparators: the equality predicate and hash function must be
;; consistent (if (eq? a b) is true, (hash a) must equal (hash b)).
(define-library (npl data hash-map)
  (export hash-map hash-map?
          hash-map-ref hash-map-ref/default hash-map-contains?
          hash-map-set hash-map-delete hash-map-update
          hash-map-fold hash-map-keys hash-map-values hash-map-entries
          hash-map-size hash-map-empty?
          hash-map-union hash-map->alist alist->hash-map hash-map=?
          hash-map-builder hash-map-builder-set! hash-map-builder-finish)
  (import (scheme base)
          (scheme case-lambda)
          (npl hash)
          (npl comparator))
  (begin
    ;; ---- 32-way HAMT bit math (pure R7RS exact integer, bignum-safe) ----
    (define POW2
      (let ((v (make-vector 33 1)))
        (do ((i 1 (+ i 1))) ((= i 33) v)
          (vector-set! v i (* (vector-ref v (- i 1)) 2)))))

    (define HM-RADIX
      (vector 1 32 1024 32768 1048576 33554432 1073741824))

    (define POPCOUNT8
      (let ((v (make-vector 256 0)))
        (do ((i 1 (+ i 1))) ((= i 256) v)
          (vector-set! v i (+ (vector-ref v (quotient i 2)) (remainder i 2))))))

    (define (popcount32 bm)
      (+ (vector-ref POPCOUNT8 (remainder bm 256))
         (vector-ref POPCOUNT8 (remainder (quotient bm 256) 256))
         (vector-ref POPCOUNT8 (remainder (quotient bm 65536) 256))
         (vector-ref POPCOUNT8 (remainder (quotient bm 16777216) 256))))

    (define (bit-set? bm pos)
      (odd? (quotient bm (vector-ref POW2 pos))))

    (define (bit-index bm pos)
      (popcount32 (remainder bm (vector-ref POW2 pos))))

    (define (bit-add bm pos)
      (+ bm (vector-ref POW2 pos)))

    (define (bit-remove bm pos)
      (- bm (vector-ref POW2 pos)))

    (define (hash-chunk h level)
      (remainder (quotient h (vector-ref HM-RADIX level)) 32))

    (define (normalize-hash hfn key)
      (let ((h (hfn key)))
        (modulo (if (< h 0) (- h) h) 1073741824))) ;; 30-bit non-negative (6 levels * 5 bits)

    ;; ---- HAMT Nodes ----
    ;; Leaf:      (%leaf hash key val)
    ;; Collision: (%coll hash alist)
    ;; Branch:    (%branch bitmap children-vector)
    (define-record-type <hamt-leaf>
      (%leaf hash key val)
      hamt-leaf?
      (hash leaf-hash)
      (key leaf-key)
      (val leaf-val))

    (define-record-type <hamt-coll>
      (%coll hash entries)
      hamt-coll?
      (hash coll-hash)
      (entries coll-entries))

    (define-record-type <hamt-branch>
      (%branch bitmap children)
      hamt-branch?
      (bitmap branch-bitmap)
      (children branch-children))

    (define-record-type <hash-map>
      (%make-hash-map root size eq-fn hash-fn)
      hash-map?
      (root hm-root)
      (size hash-map-size)
      (eq-fn hm-eq)
      (hash-fn hm-hash))

    (define NOT-FOUND (list 'not-found))

    (define (vec-insert v idx item)
      (let* ((n (vector-length v))
             (out (make-vector (+ n 1))))
        (do ((i 0 (+ i 1))) ((= i idx))
          (vector-set! out i (vector-ref v i)))
        (vector-set! out idx item)
        (do ((i idx (+ i 1))) ((= i n) out)
          (vector-set! out (+ i 1) (vector-ref v i)))))

    (define (vec-replace v idx item)
      (let* ((n (vector-length v))
             (out (vector-copy v)))
        (vector-set! out idx item)
        out))

    (define (vec-remove v idx)
      (let* ((n (vector-length v))
             (out (make-vector (- n 1))))
        (do ((i 0 (+ i 1))) ((= i idx))
          (vector-set! out i (vector-ref v i)))
        (do ((i (+ idx 1) (+ i 1))) ((= i n) out)
          (vector-set! out (- i 1) (vector-ref v i)))))

    ;; ---- HAMT Lookup ----
    (define (node-ref node h key eq-fn level)
      (cond
        ((not node) NOT-FOUND)
        ((hamt-leaf? node)
         (if (and (= (leaf-hash node) h) (eq-fn (leaf-key node) key))
             (leaf-val node)
             NOT-FOUND))
        ((hamt-coll? node)
         (if (= (coll-hash node) h)
             (let loop ((es (coll-entries node)))
               (cond
                 ((null? es) NOT-FOUND)
                 ((eq-fn (caar es) key) (cdar es))
                 (else (loop (cdr es)))))
             NOT-FOUND))
        (else
         (let ((bm (branch-bitmap node))
               (pos (hash-chunk h level)))
           (if (bit-set? bm pos)
               (node-ref (vector-ref (branch-children node) (bit-index bm pos))
                         h key eq-fn (+ level 1))
               NOT-FOUND)))))

    ;; ---- HAMT Insert (returns (values new-node added?)) ----
    (define (merge-two-nodes n1 h1 n2 h2 level)
      (if (>= level 6)
          ;; Full 30-bit hash collision
          (let ((e1 (if (hamt-leaf? n1) (list (cons (leaf-key n1) (leaf-val n1))) (coll-entries n1)))
                (e2 (if (hamt-leaf? n2) (list (cons (leaf-key n2) (leaf-val n2))) (coll-entries n2))))
            (%coll h1 (append e1 e2)))
          (let ((p1 (hash-chunk h1 level))
                (p2 (hash-chunk h2 level)))
            (if (= p1 p2)
                (%branch (vector-ref POW2 p1)
                         (vector (merge-two-nodes n1 h1 n2 h2 (+ level 1))))
                (let ((bm (+ (vector-ref POW2 p1) (vector-ref POW2 p2))))
                  (%branch bm (if (< p1 p2) (vector n1 n2) (vector n2 n1))))))))

    (define (coll-set entries key val eq-fn)
      (let loop ((es entries) (acc '()))
        (cond
          ((null? es) (values (cons (cons key val) entries) #t))
          ((eq-fn (caar es) key)
           (values (append (reverse acc) (cons (cons key val) (cdr es))) #f))
          (else (loop (cdr es) (cons (car es) acc))))))

    (define (node-set node h key val eq-fn level)
      (cond
        ((not node)
         (values (%leaf h key val) #t))
        ((hamt-leaf? node)
         (let ((lh (leaf-hash node)))
           (cond
             ((and (= lh h) (eq-fn (leaf-key node) key))
              (values (%leaf h key val) #f))
             ((= lh h)
              (values (%coll h (list (cons key val) (cons (leaf-key node) (leaf-val node)))) #t))
             (else
              (values (merge-two-nodes node lh (%leaf h key val) h level) #t)))))
        ((hamt-coll? node)
         (let ((ch (coll-hash node)))
           (if (= ch h)
               (let-values (((new-es added?) (coll-set (coll-entries node) key val eq-fn)))
                 (values (%coll h new-es) added?))
               (values (merge-two-nodes node ch (%leaf h key val) h level) #t))))
        (else
         (let ((bm (branch-bitmap node))
               (ch (branch-children node))
               (pos (hash-chunk h level)))
           (if (bit-set? bm pos)
               (let ((idx (bit-index bm pos)))
                 (let-values (((new-child added?)
                               (node-set (vector-ref ch idx) h key val eq-fn (+ level 1))))
                   (values (%branch bm (vec-replace ch idx new-child)) added?)))
               (let ((idx (bit-index bm pos)))
                 (values (%branch (bit-add bm pos) (vec-insert ch idx (%leaf h key val))) #t)))))))

    ;; ---- HAMT Delete (returns (values new-node removed?)) ----
    (define (node-delete node h key eq-fn level)
      (cond
        ((not node) (values #f #f))
        ((hamt-leaf? node)
         (if (and (= (leaf-hash node) h) (eq-fn (leaf-key node) key))
             (values #f #t)
             (values node #f)))
        ((hamt-coll? node)
         (if (not (= (coll-hash node) h))
             (values node #f)
             (let loop ((es (coll-entries node)) (acc '()))
               (cond
                 ((null? es) (values node #f))
                 ((eq-fn (caar es) key)
                  (let ((rem (append (reverse acc) (cdr es))))
                    (cond
                      ((null? rem) (values #f #t))
                      ((null? (cdr rem))
                       (values (%leaf h (caar rem) (cdar rem)) #t))
                      (else (values (%coll h rem) #t)))))
                 (else (loop (cdr es) (cons (car es) acc)))))))
        (else
         (let ((bm (branch-bitmap node))
               (ch (branch-children node))
               (pos (hash-chunk h level)))
           (if (not (bit-set? bm pos))
               (values node #f)
               (let ((idx (bit-index bm pos)))
                 (let-values (((new-child removed?)
                               (node-delete (vector-ref ch idx) h key eq-fn (+ level 1))))
                   (cond
                     ((not removed?) (values node #f))
                     ((not new-child)
                      (let ((nbm (bit-remove bm pos))
                            (nch (vec-remove ch idx)))
                        (cond
                          ((= (vector-length nch) 0) (values #f #t))
                          ((and (= (vector-length nch) 1)
                                (or (hamt-leaf? (vector-ref nch 0))
                                    (hamt-coll? (vector-ref nch 0))))
                           (values (vector-ref nch 0) #t))
                          (else (values (%branch nbm nch) #t)))))
                     (else
                      (values (%branch bm (vec-replace ch idx new-child)) #t))))))))))

    ;; ---- HAMT Fold ----
    (define (node-fold node proc acc)
      (cond
        ((not node) acc)
        ((hamt-leaf? node) (proc (leaf-key node) (leaf-val node) acc))
        ((hamt-coll? node)
         (let loop ((es (coll-entries node)) (a acc))
           (if (null? es) a (loop (cdr es) (proc (caar es) (cdar es) a)))))
        (else
         (let* ((ch (branch-children node))
                (n (vector-length ch)))
           (let loop ((i 0) (a acc))
             (if (= i n) a (loop (+ i 1) (node-fold (vector-ref ch i) proc a))))))))

    ;; ---- Public API ----
    (define (check-hm m who)
      (unless (hash-map? m)
        (error (string-append who ": expected hash-map") m)))

    (define (empty-map-from-args args)
      (cond
        ((null? args) (values (%make-hash-map #f 0 equal? hash) '()))
        ((comparator? (car args))
         (let ((c (car args)))
           (values (%make-hash-map #f 0
                                   (comparator-equality-predicate c)
                                   (comparator-hash-function c))
                   (cdr args))))
        (else (values (%make-hash-map #f 0 equal? hash) args))))

    ;; (hash-map [comparator] k1 v1 k2 v2 ...)
    (define (hash-map . args)
      (let-values (((base rest) (empty-map-from-args args)))
        (let loop ((xs rest) (m base))
          (cond
            ((null? xs) m)
            ((null? (cdr xs))
             (error "hash-map: odd number of key/value arguments" rest))
            (else
             (loop (cddr xs) (hash-map-set m (car xs) (cadr xs))))))))

    (define (hash-map-empty? m)
      (check-hm m "hash-map-empty?")
      (= (hash-map-size m) 0))

    (define (hash-map-ref/default m key default)
      (check-hm m "hash-map-ref/default")
      (let* ((h (normalize-hash (hm-hash m) key))
             (res (node-ref (hm-root m) h key (hm-eq m) 0)))
        (if (eq? res NOT-FOUND) default res)))

    (define hash-map-ref
      (case-lambda
        ((m key)
         (check-hm m "hash-map-ref")
         (let ((res (hash-map-ref/default m key NOT-FOUND)))
           (if (eq? res NOT-FOUND)
               (error "hash-map-ref: key not found" key)
               res)))
        ((m key failure)
         (check-hm m "hash-map-ref")
         (let ((res (hash-map-ref/default m key NOT-FOUND)))
           (if (eq? res NOT-FOUND) (failure) res)))
        ((m key failure success)
         (check-hm m "hash-map-ref")
         (let ((res (hash-map-ref/default m key NOT-FOUND)))
           (if (eq? res NOT-FOUND) (failure) (success res))))))

    (define (hash-map-contains? m key)
      (check-hm m "hash-map-contains?")
      (not (eq? (hash-map-ref/default m key NOT-FOUND) NOT-FOUND)))

    (define (hash-map-set m key val)
      (check-hm m "hash-map-set")
      (let ((h (normalize-hash (hm-hash m) key)))
        (let-values (((new-root added?)
                      (node-set (hm-root m) h key val (hm-eq m) 0)))
          (%make-hash-map new-root
                          (if added? (+ (hash-map-size m) 1) (hash-map-size m))
                          (hm-eq m) (hm-hash m)))))

    (define (hash-map-delete m key)
      (check-hm m "hash-map-delete")
      (let ((h (normalize-hash (hm-hash m) key)))
        (let-values (((new-root removed?)
                      (node-delete (hm-root m) h key (hm-eq m) 0)))
          (if removed?
              (%make-hash-map new-root (- (hash-map-size m) 1) (hm-eq m) (hm-hash m))
              m))))

    (define hash-map-update
      (case-lambda
        ((m key updater)
         (hash-map-set m key (updater (hash-map-ref m key))))
        ((m key updater default)
         (hash-map-set m key (updater (hash-map-ref/default m key default))))))

    (define (hash-map-fold proc init m)
      (check-hm m "hash-map-fold")
      (node-fold (hm-root m) proc init))

    (define (hash-map-keys m)
      (hash-map-fold (lambda (k v acc) (cons k acc)) '() m))

    (define (hash-map-values m)
      (hash-map-fold (lambda (k v acc) (cons v acc)) '() m))

    (define (hash-map-entries m)
      (hash-map-fold (lambda (k v acc) (cons (cons k v) acc)) '() m))

    (define (hash-map->alist m)
      (hash-map-entries m))

    (define alist->hash-map
      (case-lambda
        ((alist) (alist->hash-map alist #f))
        ((alist cmp)
         (let ((base (if cmp (hash-map cmp) (hash-map))))
           (let loop ((xs alist) (m base))
             (if (null? xs)
                 m
                 (loop (cdr xs) (hash-map-set m (caar xs) (cdar xs)))))))))

    ;; Right-biased union (keys in m2 overwrite m1) or custom combine proc
    (define hash-map-union
      (case-lambda
        ((m1 m2)
         (check-hm m1 "hash-map-union")
         (check-hm m2 "hash-map-union")
         (hash-map-fold (lambda (k v acc) (hash-map-set acc k v)) m1 m2))
        ((m1 m2 combine)
         (check-hm m1 "hash-map-union")
         (check-hm m2 "hash-map-union")
         (hash-map-fold
           (lambda (k v2 acc)
             (let ((v1 (hash-map-ref/default acc k NOT-FOUND)))
               (if (eq? v1 NOT-FOUND)
                   (hash-map-set acc k v2)
                   (hash-map-set acc k (combine k v1 v2)))))
           m1 m2))))

    (define (hash-map-subset? m1 m2)
      (hash-map-fold
        (lambda (k v acc)
          (and acc
               (let ((v2 (hash-map-ref/default m2 k NOT-FOUND)))
                 (and (not (eq? v2 NOT-FOUND)) (equal? v v2)))))
        #t m1))

    (define (hash-map=? m1 m2)
      (check-hm m1 "hash-map=?")
      (check-hm m2 "hash-map=?")
      (and (= (hash-map-size m1) (hash-map-size m2))
           (hash-map-subset? m1 m2)
           (or (eq? (hm-eq m1) (hm-eq m2))
               (hash-map-subset? m2 m1))))

    ;; ---- Transient Builder ----
    (define-record-type <hash-map-builder>
      (%make-hm-builder current finished?)
      hash-map-builder?
      (current bld-cur bld-cur-set!)
      (finished? bld-fin? bld-fin-set!))

    (define hash-map-builder
      (case-lambda
        (() (%make-hm-builder (hash-map) #f))
        ((cmp-or-map)
         (cond
           ((hash-map? cmp-or-map) (%make-hm-builder cmp-or-map #f))
           ((comparator? cmp-or-map) (%make-hm-builder (hash-map cmp-or-map) #f))
           (else (error "hash-map-builder: expected hash-map or comparator" cmp-or-map))))))

    (define (hash-map-builder-set! b key val)
      (unless (hash-map-builder? b) (error "hash-map-builder-set!: expected builder" b))
      (when (bld-fin? b) (error "hash-map-builder-set!: builder already finished"))
      (bld-cur-set! b (hash-map-set (bld-cur b) key val))
      b)

    (define (hash-map-builder-finish b)
      (unless (hash-map-builder? b) (error "hash-map-builder-finish: expected builder" b))
      (bld-fin-set! b #t)
      (bld-cur b))))
