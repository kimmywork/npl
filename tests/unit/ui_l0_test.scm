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

(check "ui-native-available?" (ui-native-available?))

;; 1. Headless GPU SDF Quad + Clip + Text Render + Readback
(let ((h (ui-headless-create 128 128)))
  (check "headless-create returns positive handle" (> h 0))
  (let ((dl (make-draw-list 4096))
        (rgba (make-bytevector (* 128 128 4) 0)))
    (draw-clear! dl 0.0 0.0 0.0 1.0)
    ;; Solid red rounded quad at (10, 10, 40, 40)
    (draw-quad! dl 10.0 10.0 40.0 40.0 #xFF0000FF 4.0)
    ;; Green quad clipped to x in [60, 80]
    (draw-push-clip! dl 60.0 10.0 20.0 40.0)
    (draw-quad! dl 60.0 10.0 50.0 40.0 #x00FF00FF 0.0)
    (draw-pop-clip! dl)
    ;; Text rendering (ASCII + CJK)
    (draw-text! dl "Hi你好" 10.0 70.0 16.0 400 #xFFFFFFFF 0.0)

    (check "frame-submit succeeds"
           (= (ui-frame-submit h (draw-list-bytes dl) (draw-list-length dl)) 0))
    (let ((n (ui-headless-readback h rgba)))
      (check "headless-readback returns full RGBA buffer" (= n (* 128 128 4)))
      ;; Pixel (2, 2) should be black background (0, 0, 0, 255)
      (let ((p0 (* (+ (* 2 128) 2) 4)))
        (check "background pixel is black"
               (and (< (bytevector-u8-ref rgba p0) 5)
                    (< (bytevector-u8-ref rgba (+ p0 1)) 5)
                    (< (bytevector-u8-ref rgba (+ p0 2)) 5)
                    (> (bytevector-u8-ref rgba (+ p0 3)) 250))))
      ;; Pixel (30, 30) inside red quad should be red (255, 0, 0, 255)
      (let ((p1 (* (+ (* 30 128) 30) 4)))
        (check "quad center pixel is red"
               (and (> (bytevector-u8-ref rgba p1) 250)
                    (< (bytevector-u8-ref rgba (+ p1 1)) 5)
                    (< (bytevector-u8-ref rgba (+ p1 2)) 5))))
      ;; Pixel (70, 30) inside clip should be green
      (let ((p2 (* (+ (* 30 128) 70) 4)))
        (check "clipped-in pixel is green"
               (and (< (bytevector-u8-ref rgba p2) 5)
                    (> (bytevector-u8-ref rgba (+ p2 1)) 250)
                    (< (bytevector-u8-ref rgba (+ p2 2)) 5))))
      ;; Pixel (95, 30) outside clip should remain black
      (let ((p3 (* (+ (* 30 128) 95) 4)))
        (check "clipped-out pixel is black"
               (and (< (bytevector-u8-ref rgba p3) 5)
                    (< (bytevector-u8-ref rgba (+ p3 1)) 5)
                    (< (bytevector-u8-ref rgba (+ p3 2)) 5))))))

  ;; 2. 10,000-quad SDF stress batch
  (let ((dl (make-draw-list (* 10005 68))))
    (draw-clear! dl 0.1 0.1 0.15 1.0)
    (let loop ((i 0))
      (if (< i 10000)
          (begin
            (draw-quad! dl
                        (inexact (modulo (* i 7) 120))
                        (inexact (modulo (* i 11) 120))
                        6.0 6.0 #x3B82F6CC 2.0)
            (loop (+ i 1)))))
    (check "10,000-quad SDF batch submits cleanly"
           (= (ui-frame-submit h (draw-list-bytes dl) (draw-list-length dl)) 0)))

  (check "window-destroy returns 0" (= (ui-window-destroy h) 0))
  (check "stale handle rejected after destroy" (= (ui-window-destroy h) -1)))

;; 3. C99 Flexbox Layout Engine Test
(let ((nodes (make-bytevector (* 3 100) 0))
      (rects (make-bytevector (* 3 16) 0)))
  (define (set-node! idx parent flags w h grow gap)
    (let ((o (* idx 100)))
      (bv-set-i32-le! nodes (+ o 0) parent)
      (bv-set-u32-le! nodes (+ o 4) flags)
      (bv-set-i32-le! nodes (+ o 8) 0)
      (bv-set-f32-le! nodes (+ o 12) w)
      (bv-set-f32-le! nodes (+ o 16) h)
      (bv-set-f32-le! nodes (+ o 20) -1.0)
      (bv-set-f32-le! nodes (+ o 24) -1.0)
      (bv-set-f32-le! nodes (+ o 28) -1.0)
      (bv-set-f32-le! nodes (+ o 32) -1.0)
      (bv-set-f32-le! nodes (+ o 36) grow)
      (bv-set-f32-le! nodes (+ o 40) 1.0)
      (bv-set-f32-le! nodes (+ o 44) -1.0)
      (bv-set-f32-le! nodes (+ o 48) gap)))
  ;; Root row container: 400x100, gap=20
  (set-node! 0 -1 0 400.0 100.0 0.0 20.0)
  ;; Child 1: fixed 100x40
  (set-node! 1 0 0 100.0 40.0 0.0 0.0)
  ;; Child 2: flex-grow=1, height=40 -> should get 400 - 100 - 20 = 280
  (set-node! 2 0 0 0.0 40.0 1.0 0.0)
  (check "layout-compute returns 3"
         (= (ui-layout-compute nodes 3 400.0 100.0 rects) 3))
  (check "child 1 x=0, w=100"
         (and (< (abs (- (bv-ref-f32-le rects 16) 0.0)) 0.5)
              (< (abs (- (bv-ref-f32-le rects 24) 100.0)) 0.5)))
  (check "child 2 x=120, w=280"
         (and (< (abs (- (bv-ref-f32-le rects 32) 120.0)) 0.5)
              (< (abs (- (bv-ref-f32-le rects 40) 280.0)) 0.5))))

;; 4. Text Measure Test (ASCII + CJK)
(let-values (((w h asc desc) (ui-text-measure "Hello 世界" 16.0 400 0.0)))
  (check "text-measure positive width and height" (and (> w 20.0) (> h 10.0))))

(if (> failures 0)
    (error "ui_l0_test failed" failures)
    (begin (display "ALL L0 TESTS PASSED") (newline)))
