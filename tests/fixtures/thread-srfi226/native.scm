(import (except (scheme base) delay delay-force force make-promise promise?)
        (scheme write)
        (npl atomic)
        (only (npl thread)
              make-mutex mutex-lock! mutex-unlock!
              make-condition-variable
              thread-specific thread-specific-set!)
        (npl control threads)
        (prefix (npl control promises) p:)
        (npl control time))
(include "behavior.scm")
