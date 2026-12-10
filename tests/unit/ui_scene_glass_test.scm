; Scene-integrated glass: node `glass #t` style emits CMD_GLASS through the
; C retained-scene painter and composites over the Kawase backdrop.
(import (scheme base)
        (scheme write)
        (npl ui))

(define w 240)
(define h 170)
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

(define (app)
  `(box (flex 1 width ,w height ,h bg #x101820FF)
     (box (position absolute x 0.0 y 0.0 width 120.0 height 170.0
            bg #xEF1D48FF))
     (box (position absolute x 120.0 y 0.0 width 120.0 height 170.0
            bg #x3B82F6FF))
     (box (position absolute x 60.0 y 35.0 width 120.0 height 100.0
            radius 22.0
            glass #t
            glass-strength 1.0
            glass-edge 24.0
            glass-dispersion 0.5
            glass-tint #xFFFFFF26
            glass-rim #xFFFFFFFF))))

(let* ((rgba (ui-run-headless-frame w h app))
       (left (px rgba 112 85))
       (right (px rgba 128 85))
       (rim (px rgba 120 38))
       (center (px rgba 120 85))
       (outside-l (px rgba 20 85))
       (outside-r (px rgba 220 85)))
  (check "scene glass blends both halves into the left side"
         (and (> (car left) 30) (> (list-ref left 2) 30)))
  (check "scene glass blends both halves into the right side"
         (and (> (car right) 30) (> (list-ref right 2) 30)))
  (check "scene glass rim is brighter than the center"
         (> (+ (car rim) (list-ref rim 1) (list-ref rim 2))
            (+ (car center) (list-ref center 1) (list-ref center 2))))
  (check "outside left stays red"
         (and (> (car outside-l) 180) (< (list-ref outside-l 2) 120)))
  (check "outside right stays blue"
         (and (< (car outside-r) 120) (> (list-ref outside-r 2) 180))))

(if (> failures 0)
    (error "ui_scene_glass_test failed" failures))
(display "ALL UI SCENE GLASS TESTS PASSED")
(newline)
