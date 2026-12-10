; The frontend records source names for hygienically renamed locals.  A name
; that was never renamed falls through unchanged.
(import (scheme base)
        (npl test)
        (rename (npl internal frontend) (frontend-primitive-row primitive-row)))

(test-begin "frontend")
(test-equal "unchanged display name" (lambda () (display-name-of "plain")) "plain")
(test-assert "registered primitive"
             (equal? (primitive-row "npl_segment_mark")
                     '("npl_segment_mark" fixed "npl_segment_mark" 3 0)))
(test-identity "unknown procedure" (lambda () (primitive-row "user-procedure")) #f)
(test-assert "toggle strict r7rs mode"
             (begin (frontend-set-strict-r7rs! #t) (frontend-set-strict-r7rs! #f) #t))
(finish-tests "frontend")
