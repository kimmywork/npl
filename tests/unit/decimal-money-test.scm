(import (scheme base)
        (npl decimal)
        (npl money)
        (npl test))

(test-begin "npl-decimal-money")

(test-group "decimal-parse-format-and-exactness"
  ;; Exactness: 0.1 + 0.2 == 0.3
  (let ((a (string->decimal "0.1"))
        (b (string->decimal "0.2"))
        (c (string->decimal "0.3")))
    (test-assert (decimal=? (decimal-add a b) c))
    (test-equal "0.3" (decimal->string (decimal-add a b))))
  ;; Scientific notation expanded exactly
  (test-equal "12300" (decimal->string (string->decimal "1.23e4")))
  (test-equal "0.000123" (decimal->string (string->decimal "1.23E-4")))
  ;; Scale preservation vs value equality
  (let ((d1 (string->decimal "1.5"))
        (d2 (string->decimal "1.500")))
    (test-equal 1 (decimal-scale d1))
    (test-equal 3 (decimal-scale d2))
    (test-assert (decimal=? d1 d2))
    (test-equal "1.500" (decimal->string d2)))
  ;; High precision (18 decimal places)
  (let ((wei (string->decimal "12345678901234567890.123456789012345678")))
    (test-equal "12345678901234567890.123456789012345678" (decimal->string wei)))
  ;; Reject inexact, NaN/Inf, crazy exponent, bad syntax
  (test-error (make-decimal 1.5 2))
  (test-error (integer->decimal 1.0))
  (test-error (rational->decimal 0.5 2))
  (test-error (string->decimal "NaN"))
  (test-error (string->decimal "1e999999"))
  (test-error (string->decimal "12.34abc")))

(test-group "decimal-rounding-modes"
  ;; Halfway positive & negative cases across all 7 modes
  (let ((p25 (string->decimal "2.5"))
        (p35 (string->decimal "3.5"))
        (n25 (string->decimal "-2.5"))
        (n35 (string->decimal "-3.5")))
    (test-equal "2"  (decimal->string (decimal-quantize p25 0 'half-even)))
    (test-equal "4"  (decimal->string (decimal-quantize p35 0 'half-even)))
    (test-equal "-2" (decimal->string (decimal-quantize n25 0 'half-even)))
    (test-equal "-4" (decimal->string (decimal-quantize n35 0 'half-even)))
    (test-equal "3"  (decimal->string (decimal-quantize p25 0 'half-up)))
    (test-equal "-3" (decimal->string (decimal-quantize n25 0 'half-up)))
    (test-equal "2"  (decimal->string (decimal-quantize p25 0 'half-down)))
    (test-equal "-2" (decimal->string (decimal-quantize n25 0 'half-down)))
    (test-equal "2"  (decimal->string (decimal-quantize p25 0 'floor)))
    (test-equal "-3" (decimal->string (decimal-quantize n25 0 'floor)))
    (test-equal "3"  (decimal->string (decimal-quantize p25 0 'ceiling)))
    (test-equal "-2" (decimal->string (decimal-quantize n25 0 'ceiling)))
    (test-equal "2"  (decimal->string (decimal-quantize p25 0 'truncate)))
    (test-equal "-2" (decimal->string (decimal-quantize n25 0 'truncate)))
    (test-error (decimal-quantize p25 0 'unnecessary))
    (test-equal 2 (decimal->exact-integer (string->decimal "2.00") 'unnecessary)))
  ;; Division & rational roundtrip
  (test-equal "0.3333" (decimal->string (decimal-divide (integer->decimal 1) (integer->decimal 3) 4 'half-even)))
  (test-equal 3/4 (decimal->exact-rational (string->decimal "0.75")))
  (test-equal "0.75" (decimal->string (rational->decimal 3/4 2 'unnecessary))))

(test-group "money-currencies-and-arithmetic"
  ;; Built-in ISO 4217 currencies (case-insensitive)
  (let ((usd (currency-by-code "usd"))
        (jpy (currency-by-code "JPY"))
        (bhd (currency-by-code "BHD"))
        (clf (currency-by-code "CLF")))
    (test-assert (currency? usd))
    (test-equal 2 (currency-exponent usd))
    (test-equal 0 (currency-exponent jpy))
    (test-equal 3 (currency-exponent bhd))
    (test-equal 4 (currency-exponent clf))
    ;; Cannot overwrite built-in ISO 4217 currency
    (test-error (register-currency! (make-currency "USD" 4 'custom "Fake"))))
  ;; Custom crypto asset registration
  (let ((btc (register-currency! (make-currency "BTC" 8 'crypto "Bitcoin"))))
    (test-equal 8 (currency-exponent (currency-by-code "btc")))
    (let ((m (money-parse btc "0.00123456")))
      (test-equal 123456 (money-amount-minor m))
      (test-equal "BTC 0.00123456" (money->string m #t))))
  ;; Arithmetic & cross-currency rejection
  (let ((a (money-parse "USD" "USD 1,234.56"))
        (b (money-parse "USD" "0.44"))
        (e (money-parse "EUR" "10.00")))
    (test-equal "1235.00" (money->string (money-add a b)))
    (test-equal "USD 1,235.00" (money->string (money-add a b) #t #t))
    (let ((mismatch #f))
      (guard (ex ((money-error? ex) (set! mismatch (money-error-kind ex))))
        (money-add a e))
      (test-equal 'currency-mismatch mismatch))
    ;; Multiplication & percentage
    (test-equal "123.46" (money->string (money-percent a 10 'half-even)))
    (test-equal "2469.12" (money->string (money-mul a 2 'unnecessary)))))

(test-group "money-allocate-and-split-conservation"
  ;; Split $1.00 across 3 -> 34, 33, 33 cents (strict conservation)
  (let* ((m (make-money 100 "USD"))
         (parts (money-split m 3)))
    (test-equal '(34 33 33) (map money-amount-minor parts))
    (test-assert (money=? m (money-sum parts))))
  ;; Weighted allocation with zero weight and exact conservation
  (let* ((m (make-money 1000000001 "USD"))
         (parts (money-allocate m '(1 2 0 7))))
    (test-equal 0 (money-amount-minor (list-ref parts 2)))
    (test-assert (money=? m (money-sum parts))))
  ;; Negative amount conservation
  (let* ((m (make-money -100 "USD"))
         (parts (money-split m 3)))
    (test-equal '(-34 -33 -33) (map money-amount-minor parts))
    (test-assert (money=? m (money-sum parts))))
  ;; Invalid weights rejected
  (test-error (money-allocate (make-money 100 "USD") '(0 0)))
  (test-error (money-allocate (make-money 100 "USD") '(-1 2))))

(test-end "npl-decimal-money")
(finish-tests "npl-decimal-money")
