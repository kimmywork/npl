; (npl ui) — Top-level Umbrella API & 120Hz Desktop Frame Loop.
(define-library (npl ui)
  (export ui-run ui-run-headless-frame
          ;; Re-exports from L1 / L2
          make-signal signal? signal-get signal-set! signal-update!
          make-computed computed? create-effect batch untrack
          create-root on-cleanup dispose-owner!
          with-suspense with-error-boundary make-resource resource-value
          define-component mount-vnode ui-show ui-for
          make-scene-root scene-layout! scene-paint!
          dark-theme light-theme theme-token with-theme toggle-theme!
          make-text-buffer text-buffer-text text-buffer-set!
          pressable draggable scroll-view virtual-list portal
          ui-button ui-text-input ui-text-area ui-checkbox ui-switch ui-slider
          ui-select ui-tabs ui-split-pane ui-tree-view ui-data-table
          ui-menu ui-dialog ui-toast
          ui-spawn-async ui-create-async-resource
          make-inspector-stats ui-inspector-overlay)
  (import (scheme base)
          (npl ui native)
          (npl ui draw)
          (npl ui signal)
          (npl ui scene)
          (npl ui sxml)
          (npl ui theme)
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

    (define (dispatch-events! sr ev-bv tx-bv count mx-box my-box)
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
        closed?))

    ;; Run a single headless offscreen frame and return the RGBA8 bytevector.
    (define (ui-run-headless-frame width height app-thunk)
      (let ((h (ui-headless-create width height)))
        (if (<= h 0) (error "ui-run-headless-frame: failed to create headless GPU context"))
        (dynamic-wind
          (lambda () #f)
          (lambda ()
            (let ((rgba (make-bytevector (* width height 4) 0))
                  (dl (make-draw-list 65536)))
              (create-root
                (lambda (dispose)
                  (let* ((root (mount-vnode (app-thunk)))
                         (sr (make-scene-root root)))
                    (scene-layout! sr (inexact width) (inexact height))
                    (let-values (((r g b) (decode-bg-rgb)))
                      (scene-paint! sr dl r g b))
                    (ui-frame-submit h (draw-list-bytes dl) (draw-list-length dl))
                    (ui-headless-readback h rgba)
                    (dispose))))
              rgba))
          (lambda () (ui-window-destroy h)))))

    ;; Run an interactive desktop window at up to 120Hz (8ms poll timeout).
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
                           (my-box (list 0.0)))
                      (let loop ()
                        (let ((cnt (ui-window-poll h 8 ev-bv tx-bv)))
                          (ui-drain-main-queue!)
                          (let ((closed? (if (> cnt 0)
                                             (dispatch-events! sr ev-bv tx-bv cnt mx-box my-box)
                                             #f)))
                            (if (not closed?)
                                (begin
                                  (ui-window-info h info-bv)
                                  (let* ((pw (bv-ref-i32-le info-bv 0))
                                         (ph (bv-ref-i32-le info-bv 4))
                                         (sc (bv-ref-f32-le info-bv 8))
                                         (scale (if (> sc 0.0) sc 1.0))
                                         (lw (/ (inexact pw) scale))
                                         (lh (/ (inexact ph) scale)))
                                    (if (and (> lw 0.0) (> lh 0.0))
                                        (begin
                                          (scene-layout! sr lw lh)
                                          (let-values (((r g b) (decode-bg-rgb)))
                                            (scene-paint! sr dl r g b))
                                          (ui-frame-submit h (draw-list-bytes dl)
                                                           (draw-list-length dl)))))
                                  (loop))))))
                      (dispose)))))))
          (lambda () (ui-window-destroy h)))))))
