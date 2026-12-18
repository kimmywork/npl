; Unit tests for (npl compiler driver): SRFI 37 args-fold CLI option parsing,
; output path derivation, module/object file detection, and driver-run.
(import (scheme base)
        (scheme file)
        (scheme write)
        (npl test)
        (npl compiler driver))

(test-begin "compiler-driver")

(test-assert "npl-version-nonempty"
  (and (string? NPL-VERSION) (> (string-length NPL-VERSION) 0)))
(test-assert "compiler-main-is-procedure" (procedure? compiler-main))

;; Object file predicates
(test-assert "object-file-o" (driver-object-file? "foo.o"))
(test-assert "object-file-a" (driver-object-file? "libbar.a"))
(test-assert "object-file-obj" (driver-object-file? "baz.obj"))
(test-assert "object-file-scm-false" (not (driver-object-file? "main.scm")))

;; args-fold option parsing: short, long, attached, =value, flags, operands
(let ((cfg (driver-parse! (driver-config)
             '("--emit=ssa"
               "-o" "out.ssa"
               "--stdlib-root" "/tmp/lib"
               "--keep-temps"
               "--strict-r7rs"
               "--native=shared"
               "-lm"
               "-L" "/usr/local/lib"
               "hello.scm"))))
  (test-equal "parse-kind-ssa" "ssa" (vector-ref cfg DRIVER-KIND))
  (test-equal "parse-output" "out.ssa" (vector-ref cfg DRIVER-OUTPUT))
  (test-equal "parse-stdlib" "/tmp/lib" (vector-ref cfg DRIVER-STDLIB))
  (test-assert "parse-keep-temps" (vector-ref cfg DRIVER-KEEP))
  (test-assert "parse-strict-r7rs" (vector-ref cfg DRIVER-STRICT-R7RS))
  (test-equal "parse-native-shared" "shared" (vector-ref cfg DRIVER-NATIVE))
  (test-equal "parse-source" "hello.scm" (vector-ref cfg DRIVER-SOURCE))
  (test-equal "parse-link-args" '("-L/usr/local/lib" "-lm") (vector-ref cfg DRIVER-LINK)))

;; Short -S / -c flags and derived output naming
(let ((cfg-asm (driver-parse! (driver-config) '("-S" "dir/prog.scm")))
      (cfg-obj (driver-parse! (driver-config) '("-c" "dir/mod.sld"))))
  (test-equal "parse-S-kind" "asm" (vector-ref cfg-asm DRIVER-KIND))
  (test-equal "derive-asm-output" "prog.s" (driver-output cfg-asm))
  (test-equal "parse-c-kind" "obj" (vector-ref cfg-obj DRIVER-KIND))
  (test-equal "derive-obj-output" "mod.o" (driver-output cfg-obj))
  (test-assert "sld-with-c-is-module-mode" (driver-module-mode? cfg-obj))
  (test-assert "scm-with-S-not-module-mode" (not (driver-module-mode? cfg-asm))))

;; End-to-end driver-run with --emit=mir to a temporary file
(let ((src "/tmp/npl-test-driver-src.scm")
      (mir "/tmp/npl-test-driver-out.mir"))
  (for-each (lambda (p) (when (file-exists? p) (delete-file p))) (list src mir))
  (call-with-output-file src
    (lambda (p) (write-string "(define x 7)\n(+ x 1)\n" p)))
  (let* ((cfg (driver-parse! (driver-config) (list "--emit=mir" "-o" mir src)))
         (status (driver-run cfg)))
    (test-equal "driver-run-mir-status-0" 0 status)
    (test-assert "driver-run-mir-file-exists" (file-exists? mir)))
  (for-each (lambda (p) (when (file-exists? p) (delete-file p))) (list src mir)))

(test-end "compiler-driver")
(finish-tests "compiler-driver")
