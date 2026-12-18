;; (npl data pvector) — 32-way Bit-Partitioned Trie + Tail Persistent Vector.
;;
;; O(log32 n) persistent random-access ref/set, O(1) amortized push/pop,
;; full structural sharing across versions, lock-free concurrent read safety.
(define-library (npl data pvector)
  (export pvector pvector? pvector-length pvector-empty?
          pvector-ref pvector-set
          pvector-push pvector-pop pvector-conj pvector-append
          pvector->vector vector->pvector
          pvector-fold pvector-map pvector-for-each pvector=?)
  (import (scheme base))
  (begin
    (define PV-RADIX
      (vector 1 32 1024 32768 1048576 33554432 1073741824))

    (define-record-type <pvector>
      (%make-pvec cnt shift root tail)
      pvector?
      (cnt pvector-length)
      (shift pvec-shift)
      (root pvec-root)
      (tail pvec-tail))

    (define EMPTY-PVEC (%make-pvec 0 1 '#() '#()))

    (define (check-pv pv who)
      (unless (pvector? pv)
        (error (string-append who ": expected pvector") pv)))

    (define (tail-offset cnt)
      (if (< cnt 32)
          0
          (* (quotient (- cnt 1) 32) 32)))

    (define (vec-with v idx val)
      (let ((copy (vector-copy v)))
        (vector-set! copy idx val)
        copy))

    (define (vec-push v val)
      (let* ((n (vector-length v))
             (out (make-vector (+ n 1))))
        (do ((i 0 (+ i 1))) ((= i n))
          (vector-set! out i (vector-ref v i)))
        (vector-set! out n val)
        out))

    (define (new-path level node)
      (if (= level 0)
          node
          (vector (new-path (- level 1) node))))

    (define (push-tail cnt level parent tail-node)
      (let* ((subidx (remainder (quotient (- cnt 1) (vector-ref PV-RADIX level)) 32))
             (n (vector-length parent)))
        (if (= level 1)
            (if (< subidx n)
                (vec-with parent subidx tail-node)
                (vec-push parent tail-node))
            (if (< subidx n)
                (vec-with parent subidx
                          (push-tail cnt (- level 1) (vector-ref parent subidx) tail-node))
                (vec-push parent (new-path (- level 1) tail-node))))))

    (define (pvector-push pv val)
      (check-pv pv "pvector-push")
      (let* ((cnt (pvector-length pv))
             (shift (pvec-shift pv))
             (root (pvec-root pv))
             (tail (pvec-tail pv))
             (tlen (vector-length tail)))
        (if (< tlen 32)
            (%make-pvec (+ cnt 1) shift root (vec-push tail val))
            ;; Tail is full (32 elements): push tail into trie
            (if (> (quotient cnt 32) (vector-ref PV-RADIX shift))
                ;; Root overflow: increase trie height by 1
                (%make-pvec (+ cnt 1) (+ shift 1)
                            (vector root (new-path shift tail))
                            (vector val))
                (%make-pvec (+ cnt 1) shift
                            (push-tail cnt shift root tail)
                            (vector val))))))

    (define (pvector-conj pv . vals)
      (check-pv pv "pvector-conj")
      (let loop ((xs vals) (cur pv))
        (if (null? xs) cur (loop (cdr xs) (pvector-push cur (car xs))))))

    (define (pvector . elems)
      (let loop ((xs elems) (pv EMPTY-PVEC))
        (if (null? xs) pv (loop (cdr xs) (pvector-push pv (car xs))))))

    (define (pvector-empty? pv)
      (check-pv pv "pvector-empty?")
      (= (pvector-length pv) 0))

    (define (array-for pv idx)
      (let ((cnt (pvector-length pv)))
        (unless (and (exact-integer? idx) (>= idx 0) (< idx cnt))
          (error "pvector-ref: index out of bounds" idx cnt))
        (if (>= idx (tail-offset cnt))
            (pvec-tail pv)
            (let loop ((node (pvec-root pv)) (level (pvec-shift pv)))
              (if (= level 0)
                  node
                  (loop (vector-ref node (remainder (quotient idx (vector-ref PV-RADIX level)) 32))
                        (- level 1)))))))

    (define (pvector-ref pv idx)
      (check-pv pv "pvector-ref")
      (vector-ref (array-for pv idx) (remainder idx 32)))

    (define (do-assoc level node idx val)
      (if (= level 0)
          (vec-with node (remainder idx 32) val)
          (let ((subidx (remainder (quotient idx (vector-ref PV-RADIX level)) 32)))
            (vec-with node subidx
                      (do-assoc (- level 1) (vector-ref node subidx) idx val)))))

    (define (pvector-set pv idx val)
      (check-pv pv "pvector-set")
      (let ((cnt (pvector-length pv)))
        (unless (and (exact-integer? idx) (>= idx 0) (< idx cnt))
          (error "pvector-set: index out of bounds" idx cnt))
        (if (>= idx (tail-offset cnt))
            (%make-pvec cnt (pvec-shift pv) (pvec-root pv)
                        (vec-with (pvec-tail pv) (remainder idx 32) val))
            (%make-pvec cnt (pvec-shift pv)
                        (do-assoc (pvec-shift pv) (pvec-root pv) idx val)
                        (pvec-tail pv)))))

    (define (pop-tail cnt level node)
      (let ((subidx (remainder (quotient (- cnt 2) (vector-ref PV-RADIX level)) 32)))
        (cond
          ((> level 1)
           (let ((new-child (pop-tail cnt (- level 1) (vector-ref node subidx))))
             (if (and (not new-child) (= subidx 0))
                 #f
                 (if (not new-child)
                     (vector-copy node 0 subidx)
                     (vec-with node subidx new-child)))))
          ((= subidx 0) #f)
          (else (vector-copy node 0 subidx)))))

    (define (pvector-pop pv)
      (check-pv pv "pvector-pop")
      (let ((cnt (pvector-length pv)))
        (when (= cnt 0)
          (error "pvector-pop: cannot pop empty pvector"))
        (cond
          ((= cnt 1) EMPTY-PVEC)
          ((> (vector-length (pvec-tail pv)) 1)
           (%make-pvec (- cnt 1) (pvec-shift pv) (pvec-root pv)
                       (vector-copy (pvec-tail pv) 0 (- (vector-length (pvec-tail pv)) 1))))
          (else
           (let* ((new-tail (array-for pv (- cnt 2)))
                  (new-root (or (pop-tail cnt (pvec-shift pv) (pvec-root pv)) '#()))
                  (shift (pvec-shift pv)))
             (if (and (> shift 1) (= (vector-length new-root) 1))
                 (%make-pvec (- cnt 1) (- shift 1) (vector-ref new-root 0) new-tail)
                 (%make-pvec (- cnt 1) shift new-root new-tail)))))))

    (define (pvector-fold proc init pv)
      (check-pv pv "pvector-fold")
      (let ((n (pvector-length pv)))
        (let loop ((i 0) (acc init))
          (if (= i n) acc (loop (+ i 1) (proc (pvector-ref pv i) acc))))))

    (define (pvector-for-each proc pv)
      (check-pv pv "pvector-for-each")
      (let ((n (pvector-length pv)))
        (do ((i 0 (+ i 1))) ((= i n))
          (proc (pvector-ref pv i)))))

    (define (pvector-map proc pv)
      (check-pv pv "pvector-map")
      (let ((n (pvector-length pv)))
        (let loop ((i 0) (out EMPTY-PVEC))
          (if (= i n) out (loop (+ i 1) (pvector-push out (proc (pvector-ref pv i))))))))

    (define (pvector->vector pv)
      (check-pv pv "pvector->vector")
      (let* ((n (pvector-length pv))
             (out (make-vector n)))
        (do ((i 0 (+ i 1))) ((= i n) out)
          (vector-set! out i (pvector-ref pv i)))))

    (define (vector->pvector v)
      (unless (vector? v) (error "vector->pvector: expected vector" v))
      (let ((n (vector-length v)))
        (let loop ((i 0) (pv EMPTY-PVEC))
          (if (= i n) pv (loop (+ i 1) (pvector-push pv (vector-ref v i)))))))

    (define (pvector-append . pvs)
      (let loop ((xs pvs) (acc EMPTY-PVEC))
        (if (null? xs)
            acc
            (let ((cur (car xs)))
              (check-pv cur "pvector-append")
              (loop (cdr xs)
                    (pvector-fold (lambda (e a) (pvector-push a e)) acc cur))))))

    (define (pvector=? a b)
      (check-pv a "pvector=?")
      (check-pv b "pvector=?")
      (let ((n (pvector-length a)))
        (and (= n (pvector-length b))
             (let loop ((i 0))
               (cond
                 ((= i n) #t)
                 ((equal? (pvector-ref a i) (pvector-ref b i)) (loop (+ i 1)))
                 (else #f))))))))
