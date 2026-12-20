; Cross-file export-origin report for everything under lib/.
;   npli tools/export-origins.scm
; Prints every external name whose import paths reach
; different final definitions and checks them against the reviewed
; exceptions in tools/libraries/export-origin-exceptions.scm (exit 0 when
; nothing new, changed, or stale).
(import (scheme base)
        (scheme process-context)
        (tools libraries))

(unless (null? (cdr (command-line)))
  (error "usage: npli tools/export-origins.scm"))
(exit (if (check-export-origins ".") 0 1))
