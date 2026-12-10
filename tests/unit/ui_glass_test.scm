; B2 LiquidGlass: Kawase backdrop blur, edge refraction/rim and tint.
(import (scheme base)
        (scheme write)
        (npl ui native)
        (npl ui draw))

(define failures 0)
(define (check name cond)
  (if cond
      (begin (display "PASS: ") (display name) (newline))
      (begin
        (set! failures (+ failures 1))
        (display "FAIL: ") (display name) (newline))))

(define (px rgba w x y)
  (let ((p (* (+ (* y w) x) 4)))
    (list (bytevector-u8-ref rgba p)
          (bytevector-u8-ref rgba (+ p 1))
          (bytevector-u8-ref rgba (+ p 2))
          (bytevector-u8-ref rgba (+ p 3)))))

(define w 320)
(define h 240)
(define dl (make-draw-list 262144))
(define hnd (ui-headless-create w h))
(define rgba (make-bytevector (* w h 4) 0))

(draw-clear! dl 0.0 0.0 0.0 1.0)
(draw-quad! dl 0.0 0.0 160.0 240.0 #xEF1D48FF 0.0)
(draw-quad! dl 160.0 0.0 160.0 240.0 #x3B82F6FF 0.0)
(check "glass appends commands"
       (begin
         (draw-glass! dl 80.0 55.0 160.0 130.0 24.0
                      #xFFFFFF26 #xFFFFFFFF 26.0 1.0 0.5)
         (> (draw-list-length dl) 0)))

(check "glass frame submits"
       (= (ui-frame-submit hnd (draw-list-bytes dl) (draw-list-length dl)) 0))
(check "glass readback size" (= (ui-headless-readback hnd rgba) (* w h 4)))

(let* ((left-mix (px rgba w 150 120))
       (right-mix (px rgba w 170 120))
       (rim (px rgba w 160 58))
       (center (px rgba w 160 120))
       (outside-l (px rgba w 40 120))
       (outside-r (px rgba w 280 120)))
  (check "blur mixes red into the left side"
         (and (> (car left-mix) 40) (> (list-ref left-mix 2) 40)))
  (check "blur mixes blue into the right side"
         (and (> (car right-mix) 30) (> (list-ref right-mix 2) 40)))
  (check "rim highlight is brighter than the interior"
         (> (+ (car rim) (list-ref rim 1) (list-ref rim 2))
            (+ (car center) (list-ref center 1) (list-ref center 2))))
  (check "outside left stays red"
         (and (> (car outside-l) 180) (< (list-ref outside-l 2) 120)))
  (check "outside right stays blue"
         (and (< (car outside-r) 120) (> (list-ref outside-r 2) 180))))
(ui-window-destroy hnd)

(if (> failures 0)
    (error "ui_glass_test failed" failures))
(display "ALL UI GLASS TESTS PASSED")
(newline)
