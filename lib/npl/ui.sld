; (npl ui) — Top-level Umbrella API & 120Hz Desktop Frame Loop.
(define-library (npl ui)
  (export ui-run ui-run-headless-frame ui-run-headless-ticks
          ;; Re-exports from L1 / L2
          make-signal signal? signal-get signal-set! signal-update!
          make-computed computed? create-effect batch untrack
          create-root on-cleanup dispose-owner!
          with-suspense with-error-boundary make-resource resource-value
          define-component mount-vnode ui-show ui-for
          make-scene-root scene-layout! scene-paint! scene-corner-style!
          node-animate-spring-vel! ui-timeline to stagger parallel
          dark-theme light-theme theme-token with-theme toggle-theme! set-theme!
          make-theme-from-seed extend-theme theme-contrast
          tw tw-token
          canvas
          ui-shader-compile ui-shader-reload! ui-shader-destroy!
          ui-image-create ui-image-destroy ui-text-missing-glyphs
          painter? painter-quad! painter-circle! painter-line!
          painter-icon! painter-path! painter-text! painter-shader! painter-image!
          painter-clip! painter-pop-clip!
          painter-save! painter-restore!
          painter-translate! painter-scale! painter-opacity!
          window-size-signal
          make-text-buffer text-buffer-text text-buffer-set!
          text-x-for-col text-col-for-x
          pressable draggable scroll-view virtual-list virtual-list-lazy portal
          ui-icon ui-button ui-text-input ui-text-area ui-checkbox ui-switch ui-slider
          ui-select ui-tabs ui-split-pane ui-tree-view ui-data-table
          ui-menu ui-dialog ui-toast glass-panel surface-panel
          ui-spawn-async ui-create-async-resource
          make-inspector-stats ui-inspector-overlay)
  (import (scheme base)
          (npl ui native)
          (npl ui draw)
          (npl ui signal)
          (npl ui scene)
          (npl ui anim)
          (npl ui sxml)
          (npl ui theme)
          (npl ui tw)
          (npl ui canvas)
          (npl ui text-edit)
          (npl ui primitives)
          (npl ui components)
          (npl ui async)
          (npl ui inspector))
  (begin
    (define (decode-bg-rgb)
      (let ((c (untrack (lambda () (theme-token 'bg #x11111BFF)))))
        (values (/ (modulo (quotient c 16777216) 256) 255.0)
                (/ (modulo (quotient c 65536) 256) 255.0)
                (/ (modulo (quotient c 256) 256) 255.0))))

    (define (cursor-for-node node)
      (if node
          (node-prop-ref node 'cursor (cursor-for-node (node-parent node)))
          'default))

    (define (sync-cursor! sr handle last-cursor)
      (let ((cursor (cursor-for-node (scene-root-hovered sr))))
        (if (not (eq? cursor (car last-cursor)))
            (begin
              (set-car! last-cursor cursor)
              (ui-window-set-cursor handle cursor)))))

    (define (dispatch-events! sr ev-bv tx-bv count mx-box my-box handle
                              last-cursor)
      (let ((closed? #f))
        (let loop ((i 0))
          (if (< i count)
              (let* ((o (* i 32))
                     (type (bv-ref-u32-le ev-bv o))
                     (mods (bv-ref-u32-le ev-bv (+ o 4)))
                     (a (bv-ref-i32-le ev-bv (+ o 8)))
                     (b (bv-ref-i32-le ev-bv (+ o 12)))
                     (f0 (bv-ref-f32-le ev-bv (+ o 16)))
                     (f1 (bv-ref-f32-le ev-bv (+ o 20)))
                     (toff (bv-ref-u32-le ev-bv (+ o 24)))
                     (tlen (bv-ref-u32-le ev-bv (+ o 28))))
                (cond
                  ((= type EVT-CLOSE) (set! closed? #t))
                  ((or (= type EVT-RESIZE) (= type EVT-FOCUS) (= type EVT-WAKE))
                   (scene-dirty-set! #t))
                  ((= type EVT-MOUSE-MOVE)
                   (set-car! mx-box f0)
                   (set-car! my-box f1)
                   (scene-dispatch-mouse! sr type 0 f0 f1 mods))
                  ((or (= type EVT-MOUSE-DOWN) (= type EVT-MOUSE-UP))
                   (set-car! mx-box f0)
                   (set-car! my-box f1)
                   (scene-dispatch-mouse! sr type a f0 f1 mods))
                  ((= type EVT-MOUSE-WHEEL)
                   (scene-dispatch-wheel! sr (car mx-box) (car my-box) f0 f1 mods))
                  ((or (= type EVT-KEY-DOWN) (= type EVT-KEY-UP))
                   (if (and (= type EVT-KEY-DOWN) (= a KEY-TAB))
                       (scene-focus-next! sr (= (modulo mods 2) 1))
                       (scene-dispatch-key! sr type a b mods)))
                  ((= type EVT-CHAR)
                   (scene-dispatch-char! sr a mods))
                  ((or (= type EVT-IME-PREEDIT) (= type EVT-IME-COMMIT) (= type EVT-IME-END))
                   (let ((txt (if (> tlen 0)
                                  (utf8->string (bytevector-copy tx-bv toff (+ toff tlen)))
                                  "")))
                     (scene-dispatch-ime! sr type txt b))))
                (loop (+ i 1)))))
        (sync-cursor! sr handle last-cursor)
        closed?))

    (define (sync-window-appearance! handle last-box)
      (let ((name (untrack (lambda () (theme-token 'name 'dark)))))
        (if (not (eq? name (car last-box)))
            (begin
              (set-car! last-box name)
              (ui-window-set-appearance handle
                                        (if (eq? name 'dark) 1 2))))))

    ;; One frame tick shared by the interactive and headless loops.
    ;; Returns -1 when the window closed, 1 when a frame was submitted, and 0
    ;; when the frame was idle (no dirty state).
    (define (ui-tick! h sr dl ev-bv tx-bv info-bv mx-box my-box last-appearance
                      last-cursor)
      (let* ((active-anims (ui-scene-tick (/ 1.0 120.0)))
             (_ (if (> active-anims 0) (scene-dirty-set! #t)))
             (dirty (scene-dirty?))
             (timeout (cond (dirty 0)
                            ((> active-anims 0) 8)
                            (else 500)))
             (cnt (ui-window-poll h timeout ev-bv tx-bv)))
        (ui-drain-main-queue!)
        (sync-window-appearance! h last-appearance)
        (let ((closed? (if (> cnt 0)
                           (dispatch-events! sr ev-bv tx-bv cnt mx-box my-box
                                             h last-cursor)
                           #f)))
          (if closed?
              -1
              (if (not (scene-dirty?))
                  0
                  (begin
                    (ui-text-begin-frame)
                    (ui-window-info h info-bv)
                    (let* ((pw (bv-ref-i32-le info-bv 0))
                           (ph (bv-ref-i32-le info-bv 4))
                           (sc (bv-ref-f32-le info-bv 8))
                           (scale (if (> sc 0.0) sc 1.0))
                           (lw (/ (inexact pw) scale))
                           (lh (/ (inexact ph) scale)))
                      (let ((old (signal-get window-size-signal)))
                        (if (or (not (= (vector-ref old 0) lw))
                                (not (= (vector-ref old 1) lh)))
                            (signal-set! window-size-signal (vector lw lh))))
                      (if (and (> lw 0.0) (> lh 0.0))
                          (begin
                            (parameterize ((ui-scale-factor scale))
                              (scene-layout! sr lw lh)
                              (let-values (((r g b) (decode-bg-rgb)))
                                (scene-paint! sr dl r g b)))
                            ;; Keep the frame dirty until a real submit
                            ;; succeeds; the first surface texture can fail
                            ;; before the native window is mapped.
                            (if (= (ui-frame-submit h (draw-list-bytes dl)
                                                    (draw-list-length dl))
                                   0)
                                (begin
                                  (scene-dirty-set! #f)
                                  1)
                                (begin
                                  (scene-dirty-set! #t)
                                  0)))
                          (begin
                            (scene-dirty-set! #t)
                            0)))))))))

    ;; Run a single headless offscreen frame and return the RGBA8 bytevector.
    ;; Optional scale renders `width x height` logical units into a
    ;; `width*scale x height*scale` physical readback (HiDPI screenshots).
    (define (ui-run-headless-frame width height app-thunk . opt-scale)
      (let* ((scale (if (null? opt-scale) 1.0 (inexact (car opt-scale))))
             (pw (exact (round (* width scale))))
             (ph (exact (round (* height scale))))
             (h (ui-headless-create pw ph)))
        (if (not (= scale 1.0)) (ui-headless-set-scale h scale))
        (if (<= h 0) (error "ui-run-headless-frame: failed to create headless GPU context"))
        (dynamic-wind
          (lambda () #f)
          (lambda ()
            (let ((rgba (make-bytevector (* pw ph 4) 0))
                  (dl (make-draw-list 65536)))
              (create-root
                (lambda (dispose)
                  (let* ((root (mount-vnode (app-thunk)))
                         (sr (make-scene-root root)))
                    ;; Mount-time reactive props are queued; flush them before
                    ;; the single headless frame so dynamic theme colors and
                    ;; text are present in the readback.
                    (ui-drain-main-queue!)
                    (ui-text-begin-frame)
                    (parameterize ((ui-scale-factor scale))
                      (scene-layout! sr (inexact width) (inexact height))
                      (let-values (((r g b) (decode-bg-rgb)))
                        (scene-paint! sr dl r g b)))
                    (ui-frame-submit h (draw-list-bytes dl) (draw-list-length dl))
                    (ui-headless-readback h rgba)
                    (dispose))))
              rgba))
          (lambda () (ui-window-destroy h)))))

    ;; Run an interactive desktop window.  Idle frames block in wait_events;
    ;; only dirty/animated/resized frames submit.
    (define (ui-run title width height app-thunk)
      (let ((h (ui-window-create title width height)))
        (if (<= h 0) (error "ui-run: failed to create window"))
        (dynamic-wind
          (lambda () #f)
          (lambda ()
            (ui-with-window-handle h
              (lambda ()
                (create-root
                  (lambda (dispose)
                    (let* ((root (mount-vnode (app-thunk)))
                           (sr (make-scene-root root))
                           (dl (make-draw-list 65536))
                           (ev-bv (make-bytevector (* 128 32) 0))
                           (tx-bv (make-bytevector 4096 0))
                           (info-bv (make-bytevector 16 0))
                           (mx-box (list 0.0))
                           (my-box (list 0.0))
                           (last-appearance (list #f))
                           (last-cursor (list 'default)))
                      (ui-window-bind-scene h (node-id root))
                      (let loop ()
                        (if (not (= (ui-tick! h sr dl ev-bv tx-bv info-bv
                                             mx-box my-box last-appearance
                                             last-cursor)
                                    -1))
                            (loop)))
                      (dispose)))))))
          (lambda ()
            (ui-window-unbind-scene h)
            (ui-window-destroy h)))))

    ;; Headless tick loop for idle/dirty regression tests.  Returns the number
    ;; of frames actually submitted (the initial dirty frame is included).
    (define (ui-run-headless-ticks width height app-thunk tick-count)
      (let ((h (ui-headless-create width height)))
        (if (<= h 0) (error "ui-run-headless-ticks: failed to create headless GPU context"))
        (dynamic-wind
          (lambda () #f)
          (lambda ()
            (ui-with-window-handle h
              (lambda ()
                (create-root
                  (lambda (dispose)
                    (let* ((root (mount-vnode (app-thunk)))
                           (sr (make-scene-root root))
                           (dl (make-draw-list 65536))
                           (ev-bv (make-bytevector (* 128 32) 0))
                           (tx-bv (make-bytevector 4096 0))
                           (info-bv (make-bytevector 16 0))
                           (mx-box (list 0.0))
                           (my-box (list 0.0))
                           (last-appearance (list #f))
                           (last-cursor (list 'default))
                           (submits 0))
                      (let loop ((i 0))
                        (if (< i tick-count)
                            (let ((status (ui-tick! h sr dl ev-bv tx-bv info-bv
                                                   mx-box my-box last-appearance
                                                   last-cursor)))
                              (if (= status 1)
                                  (set! submits (+ submits 1)))
                              (loop (+ i 1)))))
                      (dispose)
                      submits))))))
          (lambda () (ui-window-destroy h)))))))
