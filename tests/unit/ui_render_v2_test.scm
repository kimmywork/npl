; B1 render checks: ordered batching, rounded corners, SDF icons, mono text.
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

(define (lit-in-cell rgba w x0 y0 x1 y1)
  (let loop ((y y0) (n 0))
    (if (>= y y1)
        n
        (loop (+ y 1)
              (let loop2 ((x x0) (m n))
                (if (>= x x1)
                    m
                    (let ((p (* (+ (* y w) x) 4)))
                      (loop2 (+ x 1)
                             (if (> (bytevector-u8-ref rgba p) 20)
                                 (+ m 1) m)))))))))

;; 1. Order preservation: blue quad drawn after the text must win.
(let* ((w 120) (h 100)
       (dl (make-draw-list 65536))
       (hnd (ui-headless-create w h))
       (rgba (make-bytevector (* w h 4) 0)))
  (draw-clear! dl 0.0 0.0 0.0 1.0)
  (draw-quad! dl 10.0 10.0 90.0 80.0 #xFF0000FF 0.0)
  (draw-text! dl "ORDER" 20.0 40.0 18.0 700 #xFFFFFFFF 0.0)
  (draw-quad! dl 40.0 40.0 50.0 30.0 #x0000FFFF 0.0)
  (check "ordered frame submits" (= (ui-frame-submit hnd (draw-list-bytes dl) (draw-list-length dl)) 0))
  (check "readback size" (= (ui-headless-readback hnd rgba) (* w h 4)))
  (let ((c (px rgba w 50 50)))
    (check "later quad occludes text"
           (and (< (car c) 10) (< (cadr c) 10) (> (list-ref c 2) 200))))
  (ui-window-destroy hnd))

;; 2. Rounded corners are transparent outside the radius.
(let* ((w 120) (h 100)
       (dl (make-draw-list 65536))
       (hnd (ui-headless-create w h))
       (rgba (make-bytevector (* w h 4) 0)))
  (draw-clear! dl 0.0 0.0 0.0 1.0)
  (draw-quad! dl 20.0 20.0 60.0 60.0 #x22C55EFF 24.0)
  (ui-frame-submit hnd (draw-list-bytes dl) (draw-list-length dl))
  (ui-headless-readback hnd rgba)
  (let ((corner (px rgba w 21 21))
        (center (px rgba w 50 50)))
    (check "rounded corner is background"
           (< (+ (car corner) (cadr corner) (list-ref corner 2)) 20))
    (check "rounded center is filled" (> (cadr center) 150)))
  (ui-window-destroy hnd))

;; 3. Vector icons produce antialiased non-empty marks.
(let* ((w 200) (h 80)
       (dl (make-draw-list 65536))
       (hnd (ui-headless-create w h))
       (rgba (make-bytevector (* w h 4) 0)))
  (draw-clear! dl 0.0 0.0 0.0 1.0)
  (draw-icon! dl 10.0 10.0 48.0 48.0 #xFFFFFFFF 5 2.0)   ; check
  (draw-icon! dl 70.0 10.0 48.0 48.0 #xFFFFFFFF 1 2.0)   ; chevron-right
  (draw-icon! dl 130.0 10.0 48.0 48.0 #xFFFFFFFF 8 2.0)  ; x-close
  (ui-frame-submit hnd (draw-list-bytes dl) (draw-list-length dl))
  (ui-headless-readback hnd rgba)
  (check "check icon visible" (> (lit-in-cell rgba w 10 10 58 58) 40))
  (check "chevron icon visible" (> (lit-in-cell rgba w 70 10 118 58) 40))
  (check "x-close icon visible" (> (lit-in-cell rgba w 130 10 178 58) 40))
  (ui-window-destroy hnd))

;; 4. Mono advances are identical for narrow and wide glyphs.
(let-values (((s1 h1 a1 d1) (ui-text-measure "iiiiiiii" 14.0 400 0.0 0))
             ((s2 h2 a2 d2) (ui-text-measure "WWWWWWWW" 14.0 400 0.0 0))
             ((m1 h3 a3 d3) (ui-text-measure "iiiiiiii" 14.0 400 0.0 1))
             ((m2 h4 a4 d4) (ui-text-measure "WWWWWWWW" 14.0 400 0.0 1)))
  (check "sans has different advances" (> (abs (- s1 s2)) 1.0))
  (check "mono advances match" (< (abs (- m1 m2)) 0.01)))

(if (> failures 0)
    (error "ui_render_v2_test failed" failures))
(display "ALL UI RENDER V2 TESTS PASSED")
(newline)
