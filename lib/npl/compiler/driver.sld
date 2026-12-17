; Compiler CLI driver: SRFI 37 args-fold option parsing, dependency listing,
; separate module compilation, shared-library linking, and stage pipeline.
(define-library (npl compiler driver)
  (export
    NPL-VERSION
    DRIVER-KIND
    DRIVER-OUTPUT
    DRIVER-SOURCE
    DRIVER-STDLIB
    DRIVER-KEEP
    DRIVER-LINK
    DRIVER-NATIVE
    DRIVER-STRICT-R7RS
    driver-config
    driver-parse!
    driver-output
    driver-module-mode?
    driver-object-file?
    driver-run
    compiler-main)
  (import
    (npl internal primitive)
    (only (scheme base) char? length list string)
    (only (npl cli args-fold) args-fold option)
    (scheme internal frontend)
    (npl compiler support)
    (npl compiler backend))
  (include "../../../src/compiler/common/version.scm")
  (include "../../../src/compiler/driver-shared.scm")
  (include "../../../src/compiler/driver-deps.scm")
  (include "../../../src/compiler/driver-module.scm")
  (include "../../../src/compiler/driver.scm"))
