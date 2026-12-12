(define-library (review inline)
  (export inline-value)
  (import (scheme base))
  (include "inline-body.scm"))

(import (review inline) (scheme write))
(display inline-value)
