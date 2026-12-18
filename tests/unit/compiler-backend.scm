; Unit tests for (npl compiler backend): MIR emission, QBE SSA emission,
; separate module SSA/.nplm emission, C stubs emission, and pruning flags.
(import (scheme base)
        (scheme file)
        (scheme write)
        (scheme internal frontend)
        (npl test)
        (only (npl string) string-contains)
        (npl compiler backend))

(test-begin "compiler-backend")

(test-assert "omit-descriptors-cell" (pair? OMIT-DESCRIPTORS))
(test-assert "prune-functions-cell" (pair? PRUNE-FUNCTIONS))

(let ((src-prog "/tmp/npl-test-backend-prog.scm")
      (src-mod  "/tmp/npl-test-backend-mod.sld")
      (out-nplm "/tmp/npl-test-backend-mod.nplm")
      (out-c    "/tmp/npl-test-backend-stubs.c"))
  (for-each (lambda (p) (when (file-exists? p) (delete-file p)))
            (list src-prog src-mod out-nplm out-c))
  (call-with-output-file src-prog
    (lambda (p)
      (write-string "(define (sq x) (* x x))\n(display (sq 6))\n" p)))
  (call-with-output-file src-mod
    (lambda (p)
      (write-string
        "(define-library (demo backendmod)\n  (export double)\n  (import (npl internal primitive))\n  (begin (define (double x) (+ x x))))\n"
        p)))

  ;; MIR emission to string port
  (test-assert "emit-mir-output"
    (let ((p (open-output-string)))
      (emit-mir src-prog p)
      (> (string-length (get-output-string p)) 0)))

  ;; Full program QBE SSA emission to string port
  (test-assert "emit-program-has-main"
    (let ((ssa (parameterize ((current-output-port (open-output-string)))
                 (emit-program src-prog)
                 (get-output-string (current-output-port)))))
      (> (string-length ssa) 100)))

  ;; Separate module expansion, SSA emission, and .nplm-only emission
  (test-assert "expand-module-unit-pair" (pair? (expand-module-unit src-mod)))
  (test-assert "emit-module-ssa-nonempty"
    (let ((mod-ssa (parameterize ((current-output-port (open-output-string)))
                     (emit-module-ssa src-mod out-nplm)
                     (get-output-string (current-output-port)))))
      (and (> (string-length mod-ssa) 50)
           (file-exists? out-nplm))))
  (test-assert "emit-nplm-only-nonempty"
    (let ((p (open-output-string)))
      (emit-nplm-only src-mod p)
      (> (string-length (get-output-string p)) 0)))

  ;; C stubs helpers: declaration-free source emits nothing; define-c-function emits C stub
  (let ((src-ffi "/tmp/npl-test-backend-ffi.scm")
        (out-c-empty "/tmp/npl-test-backend-empty-stubs.c"))
    (for-each (lambda (p) (when (file-exists? p) (delete-file p)))
              (list src-ffi out-c-empty))
    (call-with-output-file src-ffi
      (lambda (p)
        (display "(import (scheme base) (scheme write))\n(define-c-function c-abs \"abs\" (int) -> int)\n(display (c-abs -3))\n" p)))
    (test-assert "expand-and-write-c-stubs-empty"
      (begin
        (expand-for-c-stubs src-prog)
        (let ((p (open-output-string)))
          (write-c-stubs p)
          (write-c-stubs-file out-c-empty)
          (and (string=? (get-output-string p) "")
               (not (file-exists? out-c-empty))))))
    (test-assert "expand-and-write-c-stubs-generated"
      (begin
        (expand-for-c-stubs src-ffi)
        (let ((p (open-output-string)))
          (write-c-stubs p)
          (write-c-stubs-file out-c)
          (let ((text (get-output-string p)))
            (and (string-contains text "npl_cfn_")
                 (file-exists? out-c)
                 (call-with-input-file out-c
                   (lambda (in)
                     (let loop ((lines '()))
                       (let ((line (read-line in)))
                         (if (eof-object? line)
                             (string-contains (apply string-append (reverse lines)) "npl_cfn_")
                             (loop (cons line lines))))))))))))
    (for-each (lambda (p) (when (file-exists? p) (delete-file p)))
              (list src-prog src-mod src-ffi out-nplm out-c out-c-empty))))

(test-end "compiler-backend")
(finish-tests "compiler-backend")
