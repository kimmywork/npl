;; Property-based tests for Wave 4 libraries:
;;   (npl alloc arena), (npl dbi) + (npl dbi sqlite3), and (npl log).
(import (scheme base)
        (npl test)
        (npl test property)
        (npl alloc arena)
        (npl dbi)
        (npl dbi sqlite3)
        (npl log)
        (npl json))

(test-begin "pbt-wave4-stdlib")

;; ---- 1. (npl alloc arena): alignment, zero-init, and bytevector roundtrip ----

(test-property
  (lambda (align-exp bv)
    (let* ((al (expt 2 (modulo (abs align-exp) 13))) ; 1 .. 4096
           (len (bytevector-length bv)))
      (with-arena 64
        (lambda (a)
          ;; Allocate a small unaligned prefix to stress alignment padding
          (arena-alloc a (+ 1 (modulo (abs align-exp) 15)) 1)
          (let ((s (arena-alloc a len al)))
            (and (arena-slice? s)
                 (= len (arena-slice-size s))
                 (= 0 (modulo (arena-slice-address s) al))
                 (equal? (make-bytevector len 0) (arena-copy-out s 0 len))
                 (= len (arena-copy-in! s 0 bv))
                 (equal? bv (arena-copy-out s 0 len))))))))
  (list (exact-integer-generator) (bytevector-generator))
  120)

;; ---- 2. (npl alloc arena): mark/rewind restores exact used & capacity ----

(test-property
  (lambda (n1 n2 n3)
    (let ((s1 (+ 1 (modulo (abs n1) 48)))
          (s2 (+ 1 (modulo (abs n2) 160))) ; may trigger chunk growth
          (s3 (+ 1 (modulo (abs n3) 160))))
      (with-arena 64
        (lambda (a)
          (arena-alloc a s1 8)
          (let ((m (arena-mark a))
                (used0 (arena-used a))
                (cap0 (arena-capacity a)))
            (let ((sl2 (arena-alloc a s2 16)))
              (arena-u8-set! sl2 0 42)
              (arena-alloc a s3 32)
              (arena-rewind! a m)
              (and (= used0 (arena-used a))
                   (= cap0 (arena-capacity a))
                   (test-raises? (lambda () (arena-u8-ref sl2 0))))))))))
  (list (exact-integer-generator) (exact-integer-generator) (exact-integer-generator))
  100)

;; ---- 3. (npl alloc arena): slab pool stateful model-checking ----

(define (all-distinct? xs)
  (let loop ((rest xs))
    (cond ((null? rest) #t)
          ((member (car rest) (cdr rest)) #f)
          (else (loop (cdr rest))))))

(test-property
  (lambda (seed-ops)
    (let ((cap 12))
      (with-pool 16 cap
        (lambda (p)
          (let loop ((i 0) (state (abs seed-ops)) (live '()))
            (if (= i 24)
                (= (length live) (pool-used p))
                (let* ((op (modulo state 3))
                       (next-state (quotient (+ (* state 1103515245) 12345) 65536)))
                  (if (or (= op 0) (null? live))
                      ;; Allocate
                      (let ((s (pool-alloc p)))
                        (if (= (length live) cap)
                            (and (not s) (= cap (pool-used p))
                                 (loop (+ i 1) next-state live))
                            (and (arena-slice? s)
                                 (= 0 (arena-u8-ref s 0))
                                 (begin (arena-u8-set! s 0 99) #t)
                                 (let ((live2 (cons s live)))
                                   (and (= (length live2) (pool-used p))
                                        (all-distinct? (map arena-slice-address live2))
                                        (loop (+ i 1) next-state live2))))))
                      ;; Free an existing live slot
                      (let* ((victim (car live))
                             (rest (cdr live)))
                        (pool-free! p victim)
                        (and (= (length rest) (pool-used p))
                             (test-raises? (lambda () (arena-u8-ref victim 0)))
                             (test-raises? (lambda () (pool-free! p victim)))
                             (loop (+ i 1) next-state rest)))))))))))
  (list (exact-integer-generator))
  80)

;; ---- 4. (npl dbi) + (npl dbi sqlite3): parameterized SQL roundtrip ----

(dbi-with-connection 'sqlite3 ":memory:"
  (lambda (conn)
    (dbi-exec conn "CREATE TABLE pbt (i INTEGER, s TEXT, b BLOB)")
    (let ((ins (dbi-prepare conn "INSERT INTO pbt (i, s, b) VALUES (?, ?, ?)"))
          (sel (dbi-prepare conn "SELECT i, s, b FROM pbt WHERE rowid = ?")))
      (test-property
        (lambda (n s bv)
          (dbi-bind! ins (list n s bv))
          (dbi-step ins)
          (let ((rid (dbi-last-insert-id conn)))
            (dbi-bind! sel (list rid))
            (let ((row (dbi-step sel)))
              (and (vector? row)
                   (= n (vector-ref row 0))
                   (string=? s (vector-ref row 1))
                   (equal? bv (vector-ref row 2))))))
        (list (exact-integer-generator) (string-generator) (bytevector-generator))
        120)
      (dbi-finalize sel)
      (dbi-finalize ins))))

;; ---- 5. (npl log): log-format-json always emits valid JSON with exact fields ----

(test-property
  (lambda (lgr-name msg n flag rat)
    (let* ((out (open-output-string))
           (lgr (make-logger lgr-name 'info
                             (list (make-port-log-handler out log-format-json)))))
      (logger-log lgr 'info msg 'num n 'flag flag 'rat rat 'txt msg)
      (let* ((raw (get-output-string out))
             (parsed (string->json raw))
             (get (lambda (k) (cdr (assq k parsed)))))
        (and (list? parsed)
             (string=? "info" (get 'level))
             (string=? lgr-name (get 'logger))
             (string=? msg (get 'msg))
             (= n (get 'num))
             (eq? flag (get 'flag))
             (let ((got (get 'rat)))
               (and (real? got)
                    (< (abs (- got (inexact rat))) 1e-9)))
             (string=? msg (get 'txt))))))
  (list (string-generator)
        (string-generator)
        (exact-integer-generator)
        (boolean-generator)
        (exact-real-generator))
  120)

(test-end "pbt-wave4-stdlib")
(finish-tests "pbt-wave4-stdlib")
