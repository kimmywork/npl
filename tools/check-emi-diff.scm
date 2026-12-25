;; Deterministic Random Scheme & EMI (Equivalence Modulo Inputs) Differential
;; Fuzzer (Wave 4 L3 Verification).
;;
;; Generates random programs covering arithmetic, bitwise, flonum trees,
;; vectors/bytevectors, local lambdas, call-with-values, and TMC loops, plus
;; EMI-mutated equivalents (dead-branch injection, redundant bindings, branch
;; inversions), and verifies:
;;   npli(orig) == nplc(orig) == npli(emi) == nplc(emi).

(import (scheme base)
        (scheme file)
        (scheme write)
        (scheme process-context)
        (npl process)
        (only (npl fs) make-directory* delete-directory* path-join)
        (only (npl test util) read-text-file write-text))

(define *rng-state* 2463534242)

(define (rng-next!)
  (set! *rng-state* (modulo (+ (* *rng-state* 1103515245) 12345) 2147483648))
  (quotient *rng-state* 65536))

(define (rng-int n)
  (modulo (rng-next!) n))

(define (rng-pick xs)
  (list-ref xs (rng-int (length xs))))

(define (gen-arith-expr depth vars)
  (if (<= depth 0)
      (if (and (pair? vars) (= (rng-int 2) 0))
          (rng-pick vars)
          (- (rng-int 21) 10))
      (let ((k (rng-int 6))
            (a (gen-arith-expr (- depth 1) vars))
            (b (gen-arith-expr (- depth 1) vars)))
        (cond
          ((= k 0) (list '+ a b))
          ((= k 1) (list '- a b))
          ((= k 2) (list '* a (+ 1 (rng-int 5))))
          ((= k 3) (list 'fxand a b))
          ((= k 4) (list 'fxior a b))
          (else (list 'fxxor a b))))))

(define (gen-float-expr depth vars)
  (if (<= depth 0)
      (if (and (pair? vars) (= (rng-int 2) 0))
          (rng-pick vars)
          (+ 0.5 (* 0.25 (rng-int 9))))
      (let ((op (rng-pick '(+ - *)))
            (a (gen-float-expr (- depth 1) vars))
            (b (gen-float-expr (- depth 1) vars)))
        (list op a b))))

(define (emi-wrap expr seed)
  (let ((k (modulo seed 3)))
    (cond
      ((= k 0)
       (list 'if (list '< 10 5)
             (list 'error "unreachable-emi-branch")
             expr))
      ((= k 1)
       (list 'if (list 'not #f)
             expr
             (list '+ 999999 1)))
      (else
       (list 'let (list (list '_emi_dead (list '+ seed 1)))
             (list 'if (list 'not (list '= seed (+ seed 1)))
                   expr
                   '_emi_dead))))))

(define (build-program seed emi?)
  (set! *rng-state* (+ 10007 (* seed 7919)))
  (let* ((a0 (+ 1 (rng-int 15)))
         (b0 (+ 1 (rng-int 15)))
         (e1 (gen-arith-expr 3 '(x y)))
         (e2 (gen-float-expr 2 '(u v)))
         (n (+ 4 (rng-int 12)))
         (body1 (if emi? (emi-wrap e1 seed) e1))
         (body2 (if emi? (emi-wrap e2 (+ seed 1)) e2))
         (cwv-body
           (list 'call-with-values
                 (list 'lambda '()
                       (list 'values (list '+ 'x 1) (list 'modulo 'y 5)))
                 (list 'lambda '(q r)
                       (if emi? (emi-wrap '(+ (* q 7) r) (+ seed 2)) '(+ (* q 7) r))))))
    (list
      '(import (scheme base) (scheme write) (npl bitwise))
      (list 'define (list 'f-arith 'x 'y) body1)
      (list 'define (list 'f-float 'u 'v) body2)
      (list 'define (list 'f-cwv 'x 'y) cwv-body)
      (list 'define (list 'f-vec 'n)
            (list 'let (list (list 'v (list 'make-vector 'n 0)))
                  (list 'let 'loop '((i 0) (acc 0))
                        (list 'if '(< i (vector-length v))
                              (list 'begin
                                    (list 'vector-set! 'v 'i (list '+ 'i seed))
                                    (list 'loop '(+ i 1) '(+ acc (vector-ref v i))))
                              'acc))))
      (list 'define (list 'f-tmc 'xs)
            (list 'if '(null? xs) ''()
                  (list 'cons (list '+ '(car xs) 3) (list 'f-tmc '(cdr xs)))))
      (list 'write
            (list 'list
                  (list 'f-arith a0 b0)
                  (list 'f-float (+ 1.25 a0) (+ 0.5 b0))
                  (list 'f-cwv a0 b0)
                  (list 'f-vec n)
                  (list 'f-tmc (list 'quote '(1 2 3 4 5)))))
      '(newline))))

(define (write-program path forms)
  (call-with-output-file path
    (lambda (port)
      (for-each (lambda (f) (write f port) (newline port)) forms))))

(define (run-capture args out-path)
  (let ((rc (run-process* args #f out-path #f)))
    (unless (zero? rc)
      (error "check-emi-diff: command failed" args rc))
    (read-text-file out-path)))

(define (main)
  (let* ((nplc (or (get-environment-variable "NPLC") "build/bin/nplc"))
         (npli (or (get-environment-variable "NPLI") "build/bin/npli"))
         (stdlib (or (get-environment-variable "NPL_STDLIB_ROOT") "lib"))
         (runtime (or (get-environment-variable "NPL_RUNTIME") "build/runtime/libnpl_runtime.a"))
         (qbe (or (get-environment-variable "NPL_QBE") "build/qbe/qbe"))
         (count (let ((s (get-environment-variable "NPL_EMI_CASES")))
                  (if (and s (> (string-length s) 0)) (string->number s) 12)))
         (work (make-temporary-directory)))
    (dynamic-wind
      (lambda () #f)
      (lambda ()
        (let loop ((i 1))
          (when (<= i count)
            (let* ((orig-scm (path-join work (string-append "case_" (number->string i) "_orig.scm")))
                   (emi-scm  (path-join work (string-append "case_" (number->string i) "_emi.scm")))
                   (orig-bin (path-join work (string-append "case_" (number->string i) "_orig")))
                   (emi-bin  (path-join work (string-append "case_" (number->string i) "_emi")))
                   (out1 (path-join work "o1.txt"))
                   (out2 (path-join work "o2.txt"))
                   (out3 (path-join work "o3.txt"))
                   (out4 (path-join work "o4.txt")))
              (write-program orig-scm (build-program i #f))
              (write-program emi-scm (build-program i #t))
              (run-capture (list nplc "--stdlib-root" stdlib "--runtime" runtime
                                 "--qbe" qbe "-o" orig-bin orig-scm) out1)
              (run-capture (list nplc "--stdlib-root" stdlib "--runtime" runtime
                                 "--qbe" qbe "-o" emi-bin emi-scm) out1)
              (let ((r-npli-orig (run-capture (list npli "--stdlib-root" stdlib orig-scm) out1))
                    (r-nplc-orig (run-capture (list orig-bin) out2))
                    (r-npli-emi  (run-capture (list npli "--stdlib-root" stdlib emi-scm) out3))
                    (r-nplc-emi  (run-capture (list emi-bin) out4)))
                (unless (and (string=? r-npli-orig r-nplc-orig)
                             (string=? r-npli-orig r-npli-emi)
                             (string=? r-npli-orig r-nplc-emi))
                  (error "check-emi-diff: mismatch"
                         i r-npli-orig r-nplc-orig r-npli-emi r-nplc-emi))))
            (loop (+ i 1))))
        (display "EMI_DIFF_PASS ")
        (display count)
        (display " cases\n"))
      (lambda ()
        (delete-directory* work)))))

(main)
