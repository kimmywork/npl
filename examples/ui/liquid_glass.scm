;; NPL UI showcase: animated, draggable Liquid Glass.
;;
;; A Kawase-blurred scene of drifting colour blobs sits behind two glass
;; surfaces.  The large card is pointer-draggable with spring physics; a small
;; glass orb keeps orbiting.  Hovering the card brightens its tint/rim.
;;
;; Run:
;;   NPL_NATIVE_PATH=build/lib/npl/native ./build/bin/npli --stdlib-root lib \
;;     examples/ui/liquid_glass.scm
;; Headless still frame:
;;   ... examples/ui/liquid_glass.scm --headless-ppm liquid_glass.ppm

(import (scheme base)
        (scheme file)
        (scheme inexact)
        (scheme process-context)
        (scheme write)
        (npl ui)
        (npl ui scene))

(define window-w 960)
(define window-h 640)

(define (blob-node x y w h radius c1 c2)
  (mount-vnode
    `(box (position absolute
           x ,x y ,y width ,w height ,h radius ,radius
           bg ,c1 bg2 ,c2))))

(define (make-liquid-glass-app animate?)
  (let* ((card-x 300.0)
         (card-y 190.0)
         (base-x 0.0)
         (base-y 0.0)
         (drag-x 0.0)
         (drag-y 0.0)
         (dragging #f)
         (orb-x 740.0)
         (orb-y 110.0)
         (bg-node
          (mount-vnode
            `(box (position absolute x 0.0 y 0.0
                   width ,window-w height ,window-h
                   bg #x0B1220FF bg2 #x2A1240FF))))
         (b0 (blob-node -80.0 40.0 420.0 360.0 180.0 #xFF3B6BFF #x7A5CFFFF))
         (b1 (blob-node 560.0 -80.0 460.0 400.0 200.0 #x22D3EEFF #x0EA5E9FF))
         (b2 (blob-node 140.0 380.0 500.0 360.0 180.0 #xF59E0BFF #xEC4899FF))
         (b3 (blob-node 660.0 360.0 380.0 360.0 190.0 #x22C55EFF #x84CC16FF))
         (card #f)
         (orb #f))

    (define (card-render drag-sig)
      (set! dragging drag-sig)
      `(box (position absolute
             x ,card-x y ,card-y width 360.0 height 220.0 radius 36.0
             glass #t
             glass-strength 1.0
             glass-edge 30.0
             glass-dispersion 0.55
             glass-tint #xFFFFFF1C
             glass-rim #xCCFFFFFF)))

    (set! card
      (draggable
        (lambda (sx sy)
          (node-oscillate-stop! card 0)
          (node-oscillate-stop! card 1)
          (set! drag-x (node-translate-x card))
          (set! drag-y (node-translate-y card)))
        (lambda (dx dy mx my)
          (node-animate-spring! card 0 (+ drag-x dx) 760.0 44.0)
          (node-animate-spring! card 1 (+ drag-y dy) 760.0 44.0))
        (lambda (dx dy mx my)
          (set! base-x (+ drag-x dx))
          (set! base-y (+ drag-y dy))
          (node-oscillate! card 0 base-x 8.0 0.70 0.0)
          (node-oscillate! card 1 base-y 14.0 1.07 1.5708))
        card-render))

    ;; Hover response: the glass gets a little stronger and lifts slightly.
    (node-prop-set! card 'on-hover-change
      (lambda (hovered)
        (node-prop-set! card 'glass-strength (if hovered 1.35 1.0))
        (node-prop-set! card 'glass-tint (if hovered #xFFFFFF30 #xFFFFFF1C))
        (node-animate-spring! card 2 (if hovered 1.025 1.0) 240.0 20.0)))

    (set! orb
      (mount-vnode
        `(box (position absolute
               x ,orb-x y ,orb-y width 148.0 height 148.0 radius 74.0
               glass #t
               glass-strength 1.1
               glass-edge 22.0
               glass-dispersion 0.75
               glass-tint #xFFFFFF14
               glass-rim #xFFFFFFFF))))

    ;; C-owned oscillations keep moving during the native live-resize loop.
    (node-oscillate! b0 0 0.0 70.0 0.31 0.0)
    (node-oscillate! b0 1 0.0 52.0 0.37 1.5708)
    (node-oscillate! b1 0 0.0 84.0 0.27 1.4)
    (node-oscillate! b1 1 0.0 46.0 0.33 3.6708)
    (node-oscillate! b2 0 0.0 60.0 0.23 3.0)
    (node-oscillate! b2 1 0.0 70.0 0.29 2.2708)
    (node-oscillate! b3 0 0.0 90.0 0.21 4.2)
    (node-oscillate! b3 1 0.0 58.0 0.35 3.4708)
    (node-oscillate! card 0 base-x 8.0 0.70 0.0)
    (node-oscillate! card 1 base-y 14.0 1.07 1.5708)
    (node-oscillate! orb 0 0.0 46.0 0.48 0.0)
    (node-oscillate! orb 1 0.0 34.0 0.67 1.5708)
    (node-oscillate! orb 2 1.0 0.055 1.9 0.0)

    `(box (flex 1 direction column
           bg ,(lambda () (theme-token 'bg #x0B0E14FF)))
       ,bg-node
       ,b0 ,b1 ,b2 ,b3

       (box (position absolute x 48.0 y 36.0 width 520.0 height 96.0)
         (text (font-size 38.0 weight 800 color #xFFFFFFFF)
               "Liquid Glass")
         (text (font-size 15.0 color #xC8D2E4FF)
               "Kawase dual blur · SDF edge refraction · chromatic rim"))

       (box (position absolute x 48.0 y 566.0 width 720.0 height 48.0)
         (text (font-size 15.0 color #xE8EEF8FF)
               "Drag the glass card — the colour field keeps drifting behind it."))

       ,card
       ,orb)))

(define (ppm! path w h rgba)
  (let ((port (open-binary-output-file path)))
    (write-bytevector (string->utf8 (string-append
                                      "P6\n" (number->string w) " "
                                      (number->string h) "\n255\n"))
                      port)
    (let ((rgb (make-bytevector (* w h 3) 0)))
      (let loop ((i 0) (j 0))
        (if (< i (* w h 4))
            (begin
              (bytevector-u8-set! rgb j (bytevector-u8-ref rgba i))
              (bytevector-u8-set! rgb (+ j 1) (bytevector-u8-ref rgba (+ i 1)))
              (bytevector-u8-set! rgb (+ j 2) (bytevector-u8-ref rgba (+ i 2)))
              (loop (+ i 4) (+ j 3)))))
      (write-bytevector rgb port))
    (close-port port)))

(let ((args (command-line)))
  (if (and (pair? (cdr args)) (string=? (cadr args) "--headless-ppm"))
      (let ((out (if (pair? (cddr args)) (list-ref args 2)
                     "liquid_glass.ppm")))
        (let ((rgba (ui-run-headless-frame
                      window-w window-h
                      (lambda () (make-liquid-glass-app #f)))))
          (ppm! out window-w window-h rgba)
          (display "Wrote headless render to ") (display out) (newline)))
      (ui-run "NPL UI — Liquid Glass" window-w window-h
              (lambda () (make-liquid-glass-app #t)))))
