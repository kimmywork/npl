; Font coverage: shipped UI strings must not fall back to tofu across the
; Latin / CJK / symbol subsets used by the examples.
(import (scheme base)
        (scheme write)
        (npl ui native))

(define failures 0)
(define (check name cond)
  (if cond
      (begin (display "PASS: ") (display name) (newline))
      (begin
        (set! failures (+ failures 1))
        (display "FAIL: ") (display name) (newline))))

(define (missing text family)
  (ui-text-missing-glyphs (string->utf8 text) family))

(check "latin sans" (= (missing "NPL Studio 120Hz" 0) 0))
(check "latin mono" (= (missing "(define (compose f g))" 1) 0))
(check "CJK sans" (= (missing "你好世界" 0) 0))
(check "CJK mono" (= (missing "你好" 1) 0))
(check "UI symbols" (= (missing "· — … ✓" 0) 0))
(check "missing glyph is detected"
       (> (missing "𝔘𝔫𝔦𝔠𝔬𝔡𝔢" 0) 0))

(if (> failures 0)
    (error "ui_font_coverage_test failed" failures))
(display "ALL UI FONT COVERAGE TESTS PASSED")
(newline)
