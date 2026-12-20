;; (npl bitwise) — Exact-integer bitwise operations (fixnum/bignum-safe, pure NPL).
(define-library (npl bitwise)
  (export fxand fxior fxxor fxnot fxarithmetic-shift)
  (import (scheme base))
  (begin
    (define (fxnot x)
      (unless (exact-integer? x)
        (error "fxnot: expected exact integer" x))
      (- -1 x))

    (define (fx-bit-op a b op)
      (unless (and (exact-integer? a) (exact-integer? b))
        (error "bitwise: expected exact integers" a b))
      (cond
        ((and (= op 0) (or (= a 0) (= b 0))) 0)
        ((and (= op 0) (= a -1)) b)
        ((and (= op 0) (= b -1)) a)
        ((and (= op 1) (or (= a -1) (= b -1))) -1)
        ((and (= op 1) (= a 0)) b)
        ((and (= op 1) (= b 0)) a)
        ((and (= op 2) (= a 0)) b)
        ((and (= op 2) (= b 0)) a)
        (else
         (let ((neg-a (< a 0))
               (neg-b (< b 0)))
           (let loop ((x (if neg-a (fxnot a) a))
                      (y (if neg-b (fxnot b) b))
                      (bit 1)
                      (acc 0))
             (if (and (= x 0) (= y 0))
                 (let ((res-neg
                         (cond
                           ((= op 0) (and neg-a neg-b))
                           ((= op 1) (or neg-a neg-b))
                           (else (not (eq? neg-a neg-b))))))
                   (if res-neg (fxnot acc) acc))
                 (let* ((bx (let ((r (remainder x 2))) (if neg-a (- 1 r) r)))
                        (by (let ((r (remainder y 2))) (if neg-b (- 1 r) r)))
                        (res-neg
                          (cond
                            ((= op 0) (and neg-a neg-b))
                            ((= op 1) (or neg-a neg-b))
                            (else (not (eq? neg-a neg-b)))))
                        (br (cond
                              ((= op 0) (if (and (= bx 1) (= by 1)) 1 0))
                              ((= op 1) (if (or (= bx 1) (= by 1)) 1 0))
                              (else (if (not (= bx by)) 1 0))))
                        (stored (if res-neg (- 1 br) br)))
                   (loop (quotient x 2)
                         (quotient y 2)
                         (* bit 2)
                         (if (= stored 1) (+ acc bit) acc)))))))))

    (define (fxand a b) (fx-bit-op a b 0))
    (define (fxior a b) (fx-bit-op a b 1))
    (define (fxxor a b) (fx-bit-op a b 2))

    (define (fxarithmetic-shift x k)
      (cond
        ((= k 0) x)
        ((> k 0) (* x (expt 2 k)))
        (else
         (let ((d (expt 2 (- 0 k))))
           (floor-quotient x d)))))))
