; B2 path pipeline: star fill, cubic stroke, arc, and feather coverage.
(import (scheme base)
        (scheme write)
        (npl ui native)
        (npl ui draw)
        (npl ui path))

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

(define (star-path)
  (let ((p (make-path)))
    (path-move-to! p 100 30)
    (path-line-to! p 116.5 77.4)
    (path-line-to! p 166.6 78.4)
    (path-line-to! p 126.6 108.7)
    (path-line-to! p 141.1 156.6)
    (path-line-to! p 100 128)
    (path-line-to! p 58.9 156.6)
    (path-line-to! p 73.4 108.7)
    (path-line-to! p 33.4 78.4)
    (path-line-to! p 83.5 77.4)
    (path-close! p)
    p))

;; 1. Filled star covers its interior and leaves the corners clear.
(let* ((w 220) (h 180)
       (dl (make-draw-list 262144))
       (hnd (ui-headless-create w h))
       (rgba (make-bytevector (* w h 4) 0))
       (star (star-path)))
  (draw-clear! dl 0.0 0.0 0.0 1.0)
  (check "star path appends commands"
         (begin (draw-path! dl (path-bytes star) #x22C55EFF 0.0 #t)
                (> (draw-list-length dl) 0)))
  (check "star frame submits"
         (= (ui-frame-submit hnd (draw-list-bytes dl) (draw-list-length dl)) 0))
  (ui-headless-readback hnd rgba)
  (let ((c (px rgba w 100 100))
        (out (px rgba w 5 5)))
    (check "star interior is green"
           (and (> (list-ref c 1) 150) (< (list-ref c 0) 80)))
    (check "star exterior is clear" (< (+ (car out) (list-ref out 1)) 10)))
  (ui-window-destroy hnd))

;; 2. Cubic stroke paints pixels along the curve and is hollow in between.
(let* ((w 220) (h 120)
       (dl (make-draw-list 262144))
       (hnd (ui-headless-create w h))
       (rgba (make-bytevector (* w h 4) 0))
       (curve (make-path)))
  (path-move-to! curve 20 100)
  (path-cubic-to! curve 40 20 180 180 200 100)
  (draw-clear! dl 0.0 0.0 0.0 1.0)
  (draw-path! dl (path-bytes curve) #xFFFFFFFF 4.0 #f)
  (ui-frame-submit hnd (draw-list-bytes dl) (draw-list-length dl))
  (ui-headless-readback hnd rgba)
  (check "cubic stroke left endpoint is lit"
         (> (car (px rgba w 20 100)) 200))
  (check "cubic stroke center is lit"
         (> (car (px rgba w 110 100)) 200))
  (check "cubic stroke above the curve stays dark"
         (< (car (px rgba w 110 20)) 20))
  (ui-window-destroy hnd))

;; 3. Arc stroke forms a half circle.
(let* ((w 220) (h 120)
       (dl (make-draw-list 262144))
       (hnd (ui-headless-create w h))
       (rgba (make-bytevector (* w h 4) 0))
       (arc (make-path)))
  (path-arc! arc 110 60 40 0.0 3.141592653589793)
  (draw-clear! dl 0.0 0.0 0.0 1.0)
  (draw-path! dl (path-bytes arc) #x22C55EFF 4.0 #f)
  (ui-frame-submit hnd (draw-list-bytes dl) (draw-list-length dl))
  (ui-headless-readback hnd rgba)
  (check "arc bottom is lit" (> (list-ref (px rgba w 110 100) 1) 150))
  (check "arc starts at right" (> (list-ref (px rgba w 150 60) 1) 150))
  (check "arc ends at left" (> (list-ref (px rgba w 70 60) 1) 150))
  (ui-window-destroy hnd))

;; 4. Fill feather produces partial coverage on a subpixel edge.
(let* ((w 120) (h 120)
       (dl (make-draw-list 262144))
       (hnd (ui-headless-create w h))
       (rgba (make-bytevector (* w h 4) 0))
       (sq (make-path)))
  (path-move-to! sq 40.7 40.7)
  (path-line-to! sq 80.7 40.7)
  (path-line-to! sq 80.7 80.7)
  (path-line-to! sq 40.7 80.7)
  (path-close! sq)
  (draw-clear! dl 0.0 0.0 0.0 0.0)
  (draw-path! dl (path-bytes sq) #xFFFFFFFF 0.0 #t)
  (ui-frame-submit hnd (draw-list-bytes dl) (draw-list-length dl))
  (ui-headless-readback hnd rgba)
  (let ((feather (px rgba w 40 60))
        (inside (px rgba w 60 60)))
    (check "subpixel edge has partial alpha"
           (and (> (list-ref feather 3) 0) (< (list-ref feather 3) 255)))
    (check "path interior is opaque" (= (list-ref inside 3) 255)))
  (ui-window-destroy hnd))

;; 5. Builder primitives: each command changes the encoded path and the
;;    resulting geometry tessellates.
(let ((p (make-path))
      (scratch (make-bytevector (* 8192 16) 0)))
  (check "make-path builds an empty path" (path? (make-path)))
  (check "move adds a command"
         (begin (path-move-to! p 10 10) (> (path-length p) 0)))
  (check "line adds a command"
         (begin (path-line-to! p 60 10) (> (path-length p) 12)))
  (check "quad adds a command"
         (begin (path-quad-to! p 80 40 60 60) (> (path-length p) 24)))
  (check "cubic adds a command"
         (begin (path-cubic-to! p 40 80 20 40 10 10)
                (> (path-length p) 48)))
  (check "close adds a command"
         (begin (path-close! p) (> (path-length p) 72)))
  (check "path-bytes exposes the command buffer"
         (bytevector? (path-bytes p)))
  (check "filled path tessellates"
         (> (ui-path-tessellate (path-bytes p) #xFFFFFFFF 0.0 #t scratch) 0))
  (check "arc adds a command"
         (begin (path-reset! p)
                (path-arc! p 30 30 20 0.0 1.5)
                (> (path-length p) 0)))
  (check "arc tessellates"
         (> (ui-path-tessellate (path-bytes p) #xFFFFFFFF 2.0 #f scratch) 0))
  (check "reset clears commands"
         (begin (path-reset! p) (= (path-length p) 0))))
(if (> failures 0)
    (error "ui_path_test failed" failures))
(display "ALL UI PATH TESTS PASSED")
(newline)
