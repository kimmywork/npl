; Continuous (squircle) corner style: per-node `corner-style` prop and the
; scene-global default both switch the quad SDF from a circular arc to an n=4
; superellipse.  The 45-degree corner pixel is the discriminator: a circle of
; radius 50 on a 100px box lies outside the squircle region there.
(import (scheme base)
        (scheme write)
        (npl ui))

(define w 140)
(define h 140)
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

(define (bright? c) (> (+ (car c) (list-ref c 1) (list-ref c 2)) 300))

(define (scene-frame style)
  (ui-run-headless-frame
    w h
    (lambda ()
      (scene-corner-style! style)
      `(box (flex 1 width ,w height ,h bg #x101820FF)
         (box (position absolute x 20.0 y 20.0 width 100.0 height 100.0
                radius 50.0 bg #xFFFFFFFF))))))

(define circle-frame (scene-frame 'circular))
(define squircle-global (scene-frame 'continuous))

(define squircle-prop
  (ui-run-headless-frame
    w h
    (lambda ()
      `(box (flex 1 width ,w height ,h bg #x101820FF)
         (box (position absolute x 20.0 y 20.0 width 100.0 height 100.0
                radius 50.0 bg #xFFFFFFFF corner-style continuous))))))

; Near the 45-degree diagonal the circle boundary is 35.4px from the centre
; while the squircle reaches ~42px, so screen (30,30) is outside a circle but
; inside a squircle.
(check "circular corner rejects the diagonal pixel"
       (not (bright? (px circle-frame 30 30))))
(check "continuous corner fills the diagonal pixel"
       (bright? (px squircle-global 30 30)))
(check "per-node corner-style overrides the circular default"
       (bright? (px squircle-prop 30 30)))
(check "both styles agree at the box centre"
       (and (bright? (px circle-frame 70 70))
            (bright? (px squircle-global 70 70))))

(if (> failures 0)
    (error "ui_corner_style_test failed" failures))
(display "ALL UI CORNER STYLE TESTS PASSED")
(newline)
