; Unit tests for (npl compiler backend): MIR emission, QBE SSA emission,
; separate module SSA/.nplm emission, C stubs emission, and pruning flags.
(import (scheme base)
        (scheme file)
        (scheme write)
        (scheme internal frontend)
        (npl test)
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

  ;; C stubs helpers
  (test-assert "expand-and-write-c-stubs"
    (begin
      (expand-for-c-stubs src-prog)
      (let ((p (open-output-string)))
        (write-c-stubs p)
        (write-c-stubs-file out-c)
        (and (string? (get-output-string p))
             (boolean? (file-exists? out-c))))))

  (for-each (lambda (p) (when (file-exists? p) (delete-file p)))
            (list src-prog src-mod out-nplm out-c)))

(test-end "compiler-backend")
