(import (scheme base) (npl-pkg-demo answer))

(unless (= (answer) 42)
  (error "expected 42" (answer)))
