; Prompt D static visual lint: no hand-drawn ASCII icon glyphs and no
; hard-coded 1280x800 portal geometry in the component library.
(import (scheme base)
        (scheme file)
        (scheme write))

(define failures 0)
(define (check name cond)
  (if cond
      (begin (display "PASS: ") (display name) (newline))
      (begin
        (set! failures (+ failures 1))
        (display "FAIL: ") (display name) (newline))))

(define (read-file path)
  (call-with-input-file path
    (lambda (port)
      (let loop ((chars '()))
        (let ((ch (read-char port)))
          (if (eof-object? ch)
              (list->string (reverse chars))
              (loop (cons ch chars))))))))

(define text (read-file "lib/npl/ui/components.sld"))

(define (contains? needle)
  (let ((n (string-length needle))
        (h (string-length text)))
    (let loop ((i 0))
      (cond
        ((> (+ i n) h) #f)
        ((string=? (substring text i (+ i n)) needle) #t)
        (else (loop (+ i 1)))))))

(check "component library uses ui-icon" (contains? "ui-icon"))
(check "no checkmark ASCII glyph" (not (contains? "✓")))
(check "no cross ASCII glyph" (not (contains? "✕")))
(check "no triangle markers" (not (contains? "▾")))
(check "no triangle markers (play)" (not (contains? "▶")))
(check "no triangle markers (down)" (not (contains? "▼")))
(check "no 1280 hard-coded width" (not (contains? "1280")))
(check "no 800 hard-coded height" (not (contains? "800")))

(if (> failures 0)
    (error "ui_visual_lint_test failed" failures))
(display "ALL UI VISUAL LINT TESTS PASSED")
(newline)
