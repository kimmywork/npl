;; Unit tests for (npl fiber) — one-shot stackful fibers and zero-trampoline call/cc.
(import (scheme base)
        (npl test)
        (npl fiber))

(test-begin "npl-fiber")

(test-equal "fiber-active-outside"
  #f
  (fiber-active?))

(test-equal "fiber-run-and-active"
  '(#t 42)
  (fiber-run
   (lambda ()
     (list (fiber-active?) (+ 20 22)))))

(test-equal "fiber-callcc-escape"
  100
  (fiber-run
   (lambda ()
     (+ 1 (fiber-call/cc (lambda (k) (k 99)))))))

(test-end "npl-fiber")
(finish-tests "npl-fiber")
