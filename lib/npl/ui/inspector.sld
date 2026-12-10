; (npl ui inspector) — Built-in Dogfooded DevTools Inspector Overlay.
;
; Renders a live floating panel showing scene node count, frame timing metrics
; (layout / paint / submit), focused node ID, and dark/light theme toggle.
(define-library (npl ui inspector)
  (export make-inspector-stats inspector-stats?
          inspector-record-frame!
          ui-inspector-overlay)
  (import (scheme base)
          (npl ui signal)
          (npl ui scene)
          (npl ui sxml)
          (npl ui theme)
          (npl ui primitives)
          (npl ui components))
  (begin
    (define-record-type <inspector-stats>
      (%make-inspector-stats frames-sig nodes-sig layout-ms-sig
                             paint-ms-sig submit-ms-sig focused-id-sig)
      inspector-stats?
      (frames-sig is-frames)
      (nodes-sig is-nodes)
      (layout-ms-sig is-layout-ms)
      (paint-ms-sig is-paint-ms)
      (submit-ms-sig is-submit-ms)
      (focused-id-sig is-focused-id))

    (define (make-inspector-stats)
      (%make-inspector-stats (make-signal 0)
                             (make-signal 0)
                             (make-signal 0.0)
                             (make-signal 0.0)
                             (make-signal 0.0)
                             (make-signal 0)))

    (define (inspector-record-frame! stats sr layout-ms paint-ms submit-ms)
      (batch
        (lambda ()
          (signal-update! (is-frames stats) (lambda (n) (+ n 1)))
          (signal-set! (is-nodes stats) (scene-node-count (scene-root-node sr)))
          (signal-set! (is-layout-ms stats) layout-ms)
          (signal-set! (is-paint-ms stats) paint-ms)
          (signal-set! (is-submit-ms stats) submit-ms)
          (let ((foc (scene-root-focused sr)))
            (signal-set! (is-focused-id stats) (if foc (node-id foc) 0))))))

    (define (ui-inspector-overlay open-sig stats)
      (ui-show open-sig
        (lambda ()
          (portal 16 16 260 190
            `(box (direction column gap 6 padding 12 radius 10.0 flex 1
                   bg ,(lambda () (theme-token 'surface))
                   border-width 1.0
                   border-color ,(lambda () (theme-token 'accent))
                   shadow-color #x00000088
                   shadow-blur 16.0)
               (box (direction row justify space-between align center)
                 (text (weight 700 font-size 14.0
                        color ,(lambda () (theme-token 'accent)))
                       "npl-ui Inspector")
                 ,(ui-button "Theme" (lambda (_) (toggle-theme!)) 'secondary))
               (text (font-size 12.0 color ,(lambda () (theme-token 'text)))
                     ,(lambda ()
                        (string-append "Frames: "
                                       (number->string (signal-get (is-frames stats))))))
               (text (font-size 12.0 color ,(lambda () (theme-token 'text)))
                     ,(lambda ()
                        (string-append "Scene Nodes: "
                                       (number->string (signal-get (is-nodes stats))))))
               (text (font-size 12.0 color ,(lambda () (theme-token 'text-muted)))
                     ,(lambda ()
                        (string-append "Focused ID: #"
                                       (number->string (signal-get (is-focused-id stats))))))
               (text (font-size 12.0 color ,(lambda () (theme-token 'success)))
                     ,(lambda ()
                        (string-append "GPU Backend: wgpu-native"))))))))))
