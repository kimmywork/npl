(import (scheme base)
        (scheme write))

(include "differential-fixture.scm")

(define (main)
  (write (differential-results))
  (newline)
  0)
(main)
