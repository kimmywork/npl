; (npl ui canvas) — retained 2D painter on a scene node.
;
; (canvas width height paint-fn option value ...)
;   paint-fn: (lambda (painter w h) ...)
; Options:
;   on-pointer-down (lambda (x y button) ...)
;   on-pointer-move (lambda (x y) ...)
;   on-pointer-up   (lambda (x y button) ...)
;   on-wheel        (lambda (x y dx dy) ...)
;   on-key-down / on-key-up (lambda (keycode scancode mods) ...)
;   focusable, clip, cursor, bg, radius
;
; The paint function is re-run reactively (signal reads become dependencies)
; and its commands are cached in the C scene's custom display list.  Pointer
; coordinates are local to the canvas origin.  Transform state is applied on
; the CPU, so it works with the existing DrawCmd pipelines.
(define-library (npl ui canvas)
  (export canvas
          painter? painter-quad! painter-circle! painter-line!
          painter-icon! painter-path! painter-text! painter-shader! painter-image!
          painter-clip! painter-pop-clip!
          painter-save! painter-restore!
          painter-translate! painter-scale! painter-opacity!)
  (import (scheme base)
          (scheme inexact)
          (npl ui native)
          (npl ui draw)
          (npl ui path)
          (npl ui signal)
          (npl ui scene)
          (npl ui sxml))

  (begin
    (define-record-type <painter>
      (%make-painter dl ox oy scale alpha dry stack pb)
      painter?
      (dl p-dl)
      (ox p-ox p-ox-set!)
      (oy p-oy p-oy-set!)
      (scale p-scale p-scale-set!)
      (alpha p-alpha p-alpha-set!)
      (dry p-dry?)
      (stack p-stack p-stack-set!)
      (pb p-pb p-pb-set!))

    (define (make-painter dl ox oy dry)
      (%make-painter dl ox oy 1.0 1.0 dry '() #f))

    (define (paint-x p x) (+ (p-ox p) (* (p-scale p) x)))
    (define (paint-y p y) (+ (p-oy p) (* (p-scale p) y)))
    (define (paint-l p n) (* (p-scale p) n))
    (define (paint-color p color)
      (let ((alpha (p-alpha p)))
        (if (>= alpha 0.999)
            color
            (let* ((a (modulo color 256))
                   (na (exact (round (* a alpha)))))
              (+ (- color a) na)))))

    (define (painter-quad! p x y w h color . opt-radius)
      (if (not (p-dry? p))
          (let ((radius (if (null? opt-radius) 0.0 (car opt-radius))))
            (draw-quad! (p-dl p)
                        (paint-x p x) (paint-y p y)
                        (paint-l p w) (paint-l p h)
                        (paint-color p color)
                        (paint-l p radius)))))

    (define (painter-circle! p cx cy r color)
      (painter-quad! p (- cx r) (- cy r) (* 2.0 r) (* 2.0 r) color r))

    (define (painter-line! p x1 y1 x2 y2 width color)
      (if (not (p-dry? p))
          (let ((pb (or (p-pb p)
                        (let ((np (make-path)))
                          (p-pb-set! p np)
                          np))))
            (path-reset! pb)
            (path-move-to! pb (paint-x p x1) (paint-y p y1))
            (path-line-to! pb (paint-x p x2) (paint-y p y2))
            (draw-path! (p-dl p) (path-bytes pb)
                        (paint-color p color)
                        (paint-l p width) #f))))

    ;; Copy a path command stream with translate/scale applied.  Arcs keep
    ;; their angles and scale the radius uniformly.
    (define (transform-path p cmds)
      (let* ((n (bytevector-length cmds))
             (out (make-bytevector n 0))
             (sx (p-scale p))
             (sy (p-scale p))
             (ox (p-ox p))
             (oy (p-oy p)))
        (define (xf-x at)
          (bv-set-f32-le! out at (+ ox (* sx (bv-ref-f32-le cmds at)))))
        (define (xf-y at)
          (bv-set-f32-le! out at (+ oy (* sy (bv-ref-f32-le cmds at)))))
        (define (copy-bytes i)
          (if (< i n)
              (begin
                (bytevector-u8-set! out i (bytevector-u8-ref cmds i))
                (copy-bytes (+ i 1)))))
        (copy-bytes 0)
        (let loop ((pos 0))
          (if (>= pos n)
              out
              (let ((op (bv-ref-u32-le cmds pos)))
                (cond
                  ((or (= op 0) (= op 1))
                   (xf-x (+ pos 4)) (xf-y (+ pos 8)) (loop (+ pos 12)))
                  ((= op 2)
                   (xf-x (+ pos 4)) (xf-y (+ pos 8))
                   (xf-x (+ pos 12)) (xf-y (+ pos 16)) (loop (+ pos 20)))
                  ((= op 3)
                   (xf-x (+ pos 4)) (xf-y (+ pos 8))
                   (xf-x (+ pos 12)) (xf-y (+ pos 16))
                   (xf-x (+ pos 20)) (xf-y (+ pos 24)) (loop (+ pos 28)))
                  ((= op 4) (loop (+ pos 4)))
                  ((= op 5)
                   (xf-x (+ pos 4)) (xf-y (+ pos 8))
                   (bv-set-f32-le! out (+ pos 12)
                                   (* sx (bv-ref-f32-le cmds (+ pos 12))))
                   (bv-set-f32-le! out (+ pos 16)
                                   (bv-ref-f32-le cmds (+ pos 16)))
                   (bv-set-f32-le! out (+ pos 20)
                                   (bv-ref-f32-le cmds (+ pos 20)))
                   (loop (+ pos 24)))
                  (else out)))))))

    (define (painter-image! p image-id x y w h . opt-tint)
      (if (not (p-dry? p))
          (apply draw-image!
                 (p-dl p) image-id
                 (paint-x p x) (paint-y p y)
                 (paint-l p w) (paint-l p h)
                 opt-tint)))

    (define (painter-path! p path-or-bytes color stroke fill?)
      (if (not (p-dry? p))
          (let* ((cmds (if (path? path-or-bytes)
                           (path-bytes path-or-bytes)
                           path-or-bytes))
                 (moved (transform-path p cmds)))
            (draw-path! (p-dl p) moved (paint-color p color)
                        (paint-l p stroke) fill?))))

    (define (painter-icon! p x y w h color icon-id stroke)
      (if (not (p-dry? p))
          (draw-icon! (p-dl p) (paint-x p x) (paint-y p y)
                      (paint-l p w) (paint-l p h)
                      (paint-color p color) icon-id stroke)))

    (define (painter-text! p text x y font-size color max-width)
      (if (not (p-dry? p))
          (let ((size (paint-l p font-size)))
            (draw-text! (p-dl p) text (paint-x p x) (paint-y p y)
                        size 400 (paint-color p color)
                        (paint-l p max-width)))))

    (define (painter-shader! p material-id x y w h p0 p1 p2 p3)
      (if (not (p-dry? p))
          (draw-material! (p-dl p) (paint-x p x) (paint-y p y)
                          (paint-l p w) (paint-l p h) material-id
                          p0 p1 p2 p3)))

    (define (painter-clip! p x y w h)
      (if (not (p-dry? p))
          (draw-push-clip! (p-dl p) (paint-x p x) (paint-y p y)
                           (paint-l p w) (paint-l p h))))

    (define (painter-pop-clip! p)
      (if (not (p-dry? p))
          (draw-pop-clip! (p-dl p))))

    (define (painter-save! p)
      (if (not (p-dry? p))
          (p-stack-set! p (cons (list (p-ox p) (p-oy p) (p-scale p)
                                      (p-alpha p))
                                (p-stack p)))))

    (define (painter-restore! p)
      (if (not (p-dry? p))
          (if (pair? (p-stack p))
              (let ((s (car (p-stack p))))
                (p-stack-set! p (cdr (p-stack p)))
                (p-ox-set! p (list-ref s 0))
                (p-oy-set! p (list-ref s 1))
                (p-scale-set! p (list-ref s 2))
                (p-alpha-set! p (list-ref s 3))))))

    (define (painter-translate! p dx dy)
      (p-ox-set! p (+ (p-ox p) (* (p-scale p) dx)))
      (p-oy-set! p (+ (p-oy p) (* (p-scale p) dy))))

    (define (painter-scale! p factor)
      (p-scale-set! p (* (p-scale p) factor)))

    (define (painter-opacity! p alpha)
      (p-alpha-set! p (* (p-alpha p) alpha)))

    ;; ---- canvas node --------------------------------------------------
    (define (option-ref opts key default)
      (let loop ((rest opts))
        (cond ((null? rest) default)
              ((eq? (car rest) key) (cadr rest))
              (else (loop (cddr rest))))))

    (define (canvas width height paint-fn . opts)
      (let* ((on-down (option-ref opts 'on-pointer-down #f))
             (on-move (option-ref opts 'on-pointer-move #f))
             (on-up (option-ref opts 'on-pointer-up #f))
             (on-wheel (option-ref opts 'on-wheel #f))
             (on-key-down (option-ref opts 'on-key-down #f))
             (on-key-up (option-ref opts 'on-key-up #f))
             (focusable (option-ref opts 'focusable (if on-key-down #t #f)))
             (clip? (option-ref opts 'clip #t))
             (cursor (option-ref opts 'cursor #f))
             (bg (option-ref opts 'bg #f))
             (radius (option-ref opts 'radius 0.0))
             (node
              (mount-vnode
                `(box (width ,width height ,height radius ,radius
                       clip ,clip? bg ,(if bg bg #x00000000)))))
             (rev 0)
             (last-x 0.0)
             (last-y 0.0))

        (define (local mx my)
          (let-values (((ax ay) (node-absolute-xy node)))
            (values (- mx ax) (- my ay))))

        ;; A dry run tracks signal dependencies; any change bumps `rev`,
        ;; which marks the cached custom display list dirty.
        (create-effect
          (lambda ()
            (paint-fn (make-painter #f 0.0 0.0 #t) width height)
            (set! rev (+ rev 1))
            (node-prop-set! node 'canvas-rev rev)))

        (node-prop-set! node 'on-paint
          (lambda (dl x y w h)
            (paint-fn (make-painter dl x y #f) w h)))

        (node-prop-set! node 'focusable focusable)
        (if cursor (node-prop-set! node 'cursor cursor))
        (node-prop-set! node 'capture-pointer
                        (if (or on-down on-move on-up) #t #f))

        (if on-down
            (node-prop-set! node 'on-mouse-down
              (lambda (ev)
                (let-values (((lx ly) (local (cadr ev) (list-ref ev 2))))
                  (set! last-x lx)
                  (set! last-y ly)
                  (on-down lx ly (car ev))
                  'stop))))
        (if on-move
            (node-prop-set! node 'on-mouse-move
              (lambda (ev)
                (let-values (((lx ly) (local (car ev) (cadr ev))))
                  (set! last-x lx)
                  (set! last-y ly)
                  (on-move lx ly)))))
        (if on-up
            (node-prop-set! node 'on-mouse-up
              (lambda (ev)
                (let-values (((lx ly) (local (cadr ev) (list-ref ev 2))))
                  (set! last-x lx)
                  (set! last-y ly)
                  (on-up lx ly (car ev))
                  'stop))))
        (if on-wheel
            (node-prop-set! node 'on-wheel
              (lambda (ev)
                (on-wheel last-x last-y (car ev) (cadr ev))
                'stop)))
        (if on-key-down
            (node-prop-set! node 'on-key-down
              (lambda (ev) (on-key-down (car ev) (cadr ev) (list-ref ev 2)))))
        (if on-key-up
            (node-prop-set! node 'on-key-up
              (lambda (ev) (on-key-up (car ev) (cadr ev) (list-ref ev 2)))))
        node))))
