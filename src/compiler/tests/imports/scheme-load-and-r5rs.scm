; Import regression for (scheme load): load-in-environment uses `not`,
; and (scheme r5rs) re-exports load.  Both libraries must resolve without an
; unbound identifier, even when the importing program has no other imports.
(import (scheme load) (scheme r5rs))
(display "ok")
