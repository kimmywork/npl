; (canvas ...) persistent raw-RGBA image textures + painter-image!.
(import (scheme base)
        (scheme write)
        (npl ui))

(define w 100)
(define h 100)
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

;; 2x2 checker: red, green / blue, white (packed RGBA8).
(define src (make-bytevector 16 0))
(bytevector-u8-set! src 0 255) (bytevector-u8-set! src 3 255)        ; red
(bytevector-u8-set! src 4 0)  (bytevector-u8-set! src 5 255)  (bytevector-u8-set! src 7 255) ; green
(bytevector-u8-set! src 8 0)  (bytevector-u8-set! src 9 0)    (bytevector-u8-set! src 10 255) (bytevector-u8-set! src 11 255) ; blue
(bytevector-u8-set! src 12 255)(bytevector-u8-set! src 13 255)(bytevector-u8-set! src 14 255)(bytevector-u8-set! src 15 255) ; white

(define img (ui-image-create 2 2 src))
(check "ui-image-create returns a positive id" (and (integer? img) (> img 0)))

(define canvas-node
  (canvas 100 100
    (lambda (p w h)
      (painter-image! p img 10 10 50 50))
    'clip #t
    'radius 0.0))

(define rgba
  (ui-run-headless-frame
    w h
    (lambda () `(box (flex 1 width 100 height 100 bg #x101820FF)
       ,canvas-node))))

(check "painter-image! draws persistent RGBA images"
       (let ((a (px rgba 22 22))
             (b (px rgba 47 22))
             (c (px rgba 22 47))
             (d (px rgba 47 47)))
         (and (> (car a) 200) (< (list-ref a 1) 60) (< (list-ref a 2) 60)
              (> (list-ref b 1) 200) (< (car b) 60)
              (> (list-ref c 2) 200) (< (car c) 60)
              (> (car d) 200) (> (list-ref d 1) 200) (> (list-ref d 2) 200))))
(check "image does not bleed outside its rect"
       (let ((c (px rgba 5 5)))
         (and (< (car c) 60) (< (list-ref c 1) 60) (< (list-ref c 2) 60))))
(check "image destroy accepts a valid id" (= (ui-image-destroy img) 0))

(if (> failures 0)
    (error "ui_image_test failed" failures))
(display "ALL UI IMAGE TESTS PASSED")
(newline)
