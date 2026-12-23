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
    (only (scheme base) char? equal? integer? length list member string string<? string->number)
    (only (npl cli args-fold) args-fold option)
    (only (npl thread) make-thread thread-start! thread-join!
                       make-mutex mutex-lock! mutex-unlock!)
    (scheme internal frontend)
    (npl compiler support)
    (npl compiler backend))
  (include "version.scm")
  (include "driver/shared.scm")
  (include "driver/deps.scm")
  (include "driver/module.scm")
  (include "driver/parallel.scm")
  (include "driver/link.scm")
  (include "driver/driver.scm"))
