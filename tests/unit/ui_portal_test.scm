; Portal overlay pass: portal nodes are skipped by the normal tree paint and
; must be painted explicitly by the overlay pass.  Before the fix the portal
; subtree was never emitted, so this pixel stayed at the root background.
(import (scheme base)
        (scheme write)
        (npl ui)
        (npl ui primitives))

(define w 200)
(define h 120)
(define failures 0)

(define (check name cond)
  (if cond
      (begin (display "PASS: ") (display name) (newline))
      (begin
        (set! failures (+ failures 1))
        (display "FAIL: ") (display name) (newline))))

(define (px rgba x y)
  (let ((p (* (+ (* y w) x) 4)))
    (list (bytevector-u8-ref rgba p)
          (bytevector-u8-ref rgba (+ p 1))
          (bytevector-u8-ref rgba (+ p 2))
          (bytevector-u8-ref rgba (+ p 3)))))

(define rgba
  (ui-run-headless-frame
    w h
    (lambda ()
      `(box (flex 1 width ,w height ,h bg #x101820FF)
         (box (width 20 height 20 bg #x22C55EFF))
         ,(portal 60.0 40.0 100 46
            `(box (direction row align center gap 8 padding 8
                   bg #x303040FF)
               (box (width 4 height 24 bg #x22C55EFF))
               (text (font-size 13.0 color #xFFFFFFFF) "portal")))))))

(check "normal content still paints"
       (let ((c (px rgba 10 10)))
         (and (> (list-ref c 1) 150) (< (car c) 100))))
(check "portal background paints above the root"
       (let ((c (px rgba 100 60)))
         (and (> (car c) 30) (> (list-ref c 2) 40))))
(check "portal child content paints"
       (let ((c (px rgba 70 60)))
         (> (list-ref c 1) 150)))

(if (> failures 0)
    (error "ui_portal_test failed" failures))
(display "ALL UI PORTAL TESTS PASSED")
(newline)
