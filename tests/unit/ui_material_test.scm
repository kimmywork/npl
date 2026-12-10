; B2 dynamic WGSL materials: compile, render, reload, diagnostics, fallback.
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

(define (render! w h draw)
  (let* ((dl (make-draw-list 262144))
         (hnd (ui-headless-create w h))
         (rgba (make-bytevector (* w h 4) 0)))
    (draw dl)
    (ui-frame-submit hnd (draw-list-bytes dl) (draw-list-length dl))
    (ui-headless-readback hnd rgba)
    (ui-window-destroy hnd)
    rgba))

(define (emit-material! dl id p0)
  (draw-material! dl 60.0 40.0 80.0 60.0 id
                  p0
                  (list 0.0 0.0 0.0 0.0)
                  (list 0.0 0.0 0.0 0.0)
                  (list 0.0 0.0 0.0 0.0)))

(define src-a
  "fn npl_material(in: MaterialIn) -> vec4<f32> { return vec4<f32>(in.p0.rgb, 1.0); }")
(define src-b
  "fn npl_material(in: MaterialIn) -> vec4<f32> { return vec4<f32>(0.1, 0.2, 1.0, 1.0); }")
(define src-backdrop
  "fn npl_material(in: MaterialIn) -> vec4<f32> { return material_backdrop(in.uv); }")
(define src-bad
  "fn npl_material(in: MaterialIn) -> vec4<f32> { return vec4<f32>( ; }")

(define material-id 0)

;; 1. Valid source compiles to a positive id.
(check "valid source compiles"
       (let ((v (ui-shader-compile src-a)))
         (set! material-id v)
         (and (integer? v) (> v 0))))

;; 2. The compiled material renders p0.
(let ((rgba (render! 200 160
                     (lambda (dl)
                       (draw-clear! dl 0.0 0.0 0.0 1.0)
                       (check "draw-material! appends commands"
                              (begin
                                (draw-material! dl 60.0 40.0 80.0 60.0
                                                material-id
                                                (list 0.9 0.2 0.4 1.0)
                                                (list 0.0 0.0 0.0 0.0)
                                                (list 0.0 0.0 0.0 0.0)
                                                (list 0.0 0.0 0.0 0.0))
                                (> (draw-list-length dl) 0)))))))
  (let ((c (px rgba 200 100 70)))
    (check "material renders p0 rgb"
           (and (> (car c) 180)
                (< (list-ref c 1) 120)
                (> (list-ref c 2) 60)))))

;; 3. Reload hot-swaps the fragment output.
(check "reload succeeds" (= (ui-shader-reload! material-id src-b) 0))
(let ((rgba (render! 200 160
                     (lambda (dl)
                       (draw-clear! dl 0.0 0.0 0.0 1.0)
                       (emit-material! dl material-id
                                       (list 0.9 0.2 0.4 1.0))))))
  (let ((c (px rgba 200 100 70)))
    (check "reload changes the pixel"
           (and (< (car c) 80) (> (list-ref c 2) 180)))))

;; 4. Invalid source returns a diagnostic string without crashing.
(check "invalid compile returns a string"
       (let ((v (ui-shader-compile src-bad)))
         (and (string? v) (> (string-length v) 0))))

;; 5. A failed reload keeps the previous pipeline alive.
(check "invalid reload returns a string"
       (let ((v (ui-shader-reload! material-id src-bad)))
         (and (string? v) (> (string-length v) 0))))
(let ((rgba (render! 200 160
                     (lambda (dl)
                       (draw-clear! dl 0.0 0.0 0.0 1.0)
                       (emit-material! dl material-id
                                       (list 1.0 0.0 0.0 1.0))))))
  (let ((c (px rgba 200 100 70)))
    (check "failed reload keeps old pixel"
           (and (< (car c) 80) (> (list-ref c 2) 180)))))

;; 6. backdrop_tex exposes the blurred scene.
(define backdrop-id 0)
(check "backdrop material compiles"
       (let ((v (ui-shader-compile src-backdrop)))
         (set! backdrop-id v)
         (and (integer? v) (> v 0))))
(let ((rgba (render! 200 160
                     (lambda (dl)
                       (draw-clear! dl 0.0 0.0 0.0 1.0)
                       (draw-quad! dl 0.0 0.0 100.0 160.0 #xEF1D48FF 0.0)
                       (draw-quad! dl 100.0 0.0 100.0 160.0 #x3B82F6FF 0.0)
                       (emit-material! dl backdrop-id
                                       (list 0.0 0.0 0.0 0.0))))))
  (let ((l (px rgba 200 80 70))
        (r (px rgba 200 120 70)))
    (check "backdrop samples both halves"
           (and (> (car l) 30) (> (list-ref l 2) 30)
                (> (car r) 30) (> (list-ref r 2) 30))))
  (check "backdrop material destroys" (= (ui-shader-destroy! backdrop-id) 0)))

;; 7. Destroy falls back to the default quad (p0 rgb).
(check "material destroys" (= (ui-shader-destroy! material-id) 0))
(let ((rgba (render! 200 160
                     (lambda (dl)
                       (draw-clear! dl 0.0 0.0 0.0 1.0)
                       (emit-material! dl material-id
                                       (list 0.0 1.0 0.0 1.0))))))
  (let ((c (px rgba 200 100 70)))
    (check "destroyed material falls back to p0"
           (and (< (car c) 80) (> (list-ref c 1) 180)))))

(check "unknown material destroy returns -1"
       (= (ui-shader-destroy! 9999) -1))

(if (> failures 0)
    (error "ui_material_test failed" failures))
(display "ALL UI MATERIAL TESTS PASSED")
(newline)
