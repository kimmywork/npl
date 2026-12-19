(import (scheme base)
        (npl bitwise)
        (npl test))

(test-begin "npl-bitwise")

(test-group "bitwise-ops"
  (test-equal 8 (fxand 12 10))
  (test-equal 0 (fxand 0 -1))
  (test-equal -12 (fxand -4 -12))
  (test-equal 14 (fxior 12 10))
  (test-equal -1 (fxior 42 -1))
  (test-equal 6 (fxxor 12 10))
  (test-equal 0 (fxxor -7 -7))
  (test-equal -1 (fxnot 0))
  (test-equal 0 (fxnot -1))
  (test-equal -6 (fxnot 5))
  (test-equal 42 (fxnot -43)))

(test-group "arithmetic-shift"
  (test-equal 40 (fxarithmetic-shift 5 3))
  (test-equal 5 (fxarithmetic-shift 40 -3))
  (test-equal 42 (fxarithmetic-shift 42 0))
  (test-equal -40 (fxarithmetic-shift -5 3))
  (test-equal -3 (fxarithmetic-shift -5 -1))
  (test-equal -1 (fxarithmetic-shift -1 -10))
  (test-equal 1024 (fxarithmetic-shift 1 10))
  (test-equal 128 (fxarithmetic-shift 1024 -3)))

(test-end "npl-bitwise")
(finish-tests "npl-bitwise")
