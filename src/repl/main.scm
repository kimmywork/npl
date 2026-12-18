; npli entry point: the REPL and program runner live in (npl repl main).
(import (only (scheme base) cdr)
        (scheme process-context)
        (npl repl main))
(exit (npli-main (cdr (command-line)) "lib"))
