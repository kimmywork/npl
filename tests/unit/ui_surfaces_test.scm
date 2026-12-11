; Glass/material convenience surfaces + tw glass tokens.
(import (scheme base)
        (scheme write)
        (npl ui)
        (npl ui components)
        (npl ui sxml))

(define failures 0)
(define (check name cond)
  (if cond
      (begin (display "PASS: ") (display name) (newline))
      (begin
        (set! failures (+ failures 1))
        (display "FAIL: ") (display name) (newline))))

(define glass-props (tw 'glass))
(check "tw glass enables glass"
       (and (memq 'glass glass-props) (eq? (cadr (memq 'glass glass-props)) #t)))
(check "tw glass sets strength"
       (= (cadr (memq 'glass-strength glass-props)) 1.0))
(check "tw glass-strong is stronger"
       (> (cadr (memq 'glass-strength (tw 'glass-strong))) 1.0))

(define gp (glass-panel `(text (font-size 12.0 color #xFFFFFFFF) "glass")))
(define gp-props (vnode-props gp))
(check "glass-panel emits glass #t"
       (eq? (cdr (assq 'glass gp-props)) #t))
(check "glass-panel has rim"
       (= (cdr (assq 'glass-edge gp-props)) 26.0))

(define sp (surface-panel `(text (font-size 12.0 color #xFFFFFFFF) "panel")))
(define sp-props (vnode-props sp))
(check "surface-panel is theme-aware (glass is a thunk)"
       (procedure? (cdr (assq 'glass sp-props))))
(check "surface-panel provides a surface bg"
       (procedure? (cdr (assq 'bg sp-props))))

(if (> failures 0)
    (error "ui_surfaces_test failed" failures))
(display "ALL UI SURFACES TESTS PASSED")
(newline)
