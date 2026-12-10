;; Canvas painter demo — local pointer coordinates, retained repaint and
;; wheel/keyboard state.  Draw with the mouse, wheel changes the brush,
;; keys 1-5 pick colours, C clears and [ / ] resize the brush.
;;
;; Run:
;;   NPL_NATIVE_PATH=build/lib/npl/native ./build/bin/npli --stdlib-root lib \
;;     examples/ui/canvas_paint.scm

(import (scheme base)
        (scheme write)
        (npl ui)
        (npl ui scene)
        (npl ui canvas))

(define W 960)
(define H 620)
(define palette #(#xFF3B6BFF #x22D3EEFF #x22C55EFF #xF59E0BFF #xA855F7FF))

(define (make-canvas-paint-app)
  (let* ((strokes (make-signal '()))
         (color-idx (make-signal 0))
         (brush (make-signal 8.0))
         (drawing #f)
         (last-x 0.0)
         (last-y 0.0)
         (canvas-node
          (canvas W H
            (lambda (p w h)
              (painter-quad! p 0 0 w h #x0B1018FF)
              ;; graph paper grid
              (let loop ((x 0.0))
                (if (<= x w)
                    (begin
                      (painter-line! p x 0.0 x h 1.0 #x1A2434FF)
                      (loop (+ x 32.0)))))
              (let loop ((y 0.0))
                (if (<= y h)
                    (begin
                      (painter-line! p 0.0 y w y 1.0 #x1A2434FF)
                      (loop (+ y 32.0)))))
              ;; newest stroke first
              (for-each
                (lambda (seg)
                  (painter-line! p (list-ref seg 0) (list-ref seg 1)
                                 (list-ref seg 2) (list-ref seg 3)
                                 (list-ref seg 4) (list-ref seg 5)))
                (signal-get strokes))
              (painter-circle! p
                               (+ 40.0 (/ (signal-get brush) 2.0))
                               (+ 110.0 (/ (signal-get brush) 2.0))
                               (/ (signal-get brush) 2.0)
                               (vector-ref palette (signal-get color-idx))))
            'focusable #t
            'cursor 'crosshair
            'on-pointer-down
            (lambda (x y button)
              (set! drawing #t)
              (set! last-x x)
              (set! last-y y))
            'on-pointer-move
            (lambda (x y)
              (if drawing
                  (begin
                    (signal-set! strokes
                                 (cons (list last-x last-y x y
                                             (signal-get brush)
                                             (vector-ref palette
                                                         (signal-get color-idx)))
                                       (signal-get strokes)))
                    (set! last-x x)
                    (set! last-y y))))
            'on-pointer-up
            (lambda (x y button)
              (set! drawing #f))
            'on-wheel
            (lambda (x y dx dy)
              (signal-set! brush
                           (max 2.0 (min 40.0 (+ (signal-get brush) dy)))))
            'on-key-down
            (lambda (keycode scancode mods)
              (cond
                ((= keycode 99) (signal-set! strokes '()))
                ((and (>= keycode 49) (<= keycode 53))
                 (signal-set! color-idx (- keycode 49)))
                ((= keycode 91)
                 (signal-set! brush (max 2.0 (- (signal-get brush) 2.0))))
                ((= keycode 93)
                 (signal-set! brush (min 40.0 (+ (signal-get brush) 2.0))))
                (else #f))))))
    `(box (flex 1 width ,W height ,H bg #x0B1018FF)
       ,canvas-node
       (box (position absolute x 22.0 y 18.0 width 700.0 height 70.0
              direction column gap 4)
         (text (font-size 22.0 weight 800 color #xFFFFFFFF)
               "Canvas Painter")
         (text (font-size 13.0 color #x9FB0C8FF)
               "Drag to paint · wheel = brush · 1-5 colours · C clears · [ ] resize")
         (text (font-size 13.0 weight 700 color #xFFFFFFFF)
               ,(lambda ()
                  (string-append "brush " (number->string (signal-get brush))
                                 "px · " (number->string
                                            (length (signal-get strokes)))
                                 " segments"))))
       (box (position absolute x 22.0 y ,(- H 44.0) width 400.0 height 30.0)
         (text (font-size 12.0 color #x6F8098FF)
               "Local pointer coordinates are translated from the canvas origin.")))))

(ui-run "NPL UI — Canvas Paint" W H make-canvas-paint-app)
