; Native cursor protocol: symbol mapping, headless rejection, invalid tokens.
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

(check "cursor symbols are accepted"
       (guard (e (else #f))
         (and (= (ui-window-set-cursor 1 'default) -1)
              (= (ui-window-set-cursor 1 'pointer) -1)
              (= (ui-window-set-cursor 1 'text) -1)
              (= (ui-window-set-cursor 1 'ew-resize) -1)
              (= (ui-window-set-cursor 1 'ns-resize) -1)
              (= (ui-window-set-cursor 1 'crosshair) -1))))

(check "unknown cursor symbol raises"
       (guard (e (else #t))
         (ui-window-set-cursor 1 'sparkles)
         #f))

(check "headless window has no native cursor"
       (= (ui-window-set-cursor 0 'pointer) -1))

(if (> failures 0)
    (error "ui_cursor_test failed" failures))
(display "ALL UI CURSOR TESTS PASSED")
(newline)
