;; NPL Studio — Prompt D comprehensive showcase.
;;
;; Sidebar tree, segmented workspace tabs, split editor/preview, inspector,
;; data table, status bar, LiquidGlass floating toolbar, live canvas waveform,
;; runtime WGSL material hot reload, dialog and animated toast.
;;
;; Run:
;;   NPL_NATIVE_PATH=build/lib/npl/native ./build/bin/npli --stdlib-root lib \
;;     examples/ui/studio_showcase.scm

(import (scheme base)
        (scheme file)
        (scheme time)
        (scheme inexact)
        (scheme process-context)
        (scheme write)
        (npl ui)
        (npl ui native)
        (npl ui scene)
        (npl ui canvas)
        (npl ui path)
        (npl ui async)
        (npl thread virtual))

(define seeds (vector #x8B5CF6FF #x10B981FF #xF43F5EFF #xEAB308FF))

(define shader-a
  "fn npl_material(in: MaterialIn) -> vec4<f32> {\n  let uv = in.uv;\n  let t = in.p0.x;\n  let a = 0.5 + 0.5 * sin(t + uv.x * 8.0);\n  let b = 0.5 + 0.5 * sin(t * 1.3 + uv.y * 7.0 + uv.x * 4.0);\n  return vec4<f32>(0.12 + 0.35 * a, 0.10 + 0.22 * b, 0.42 + 0.45 * a, 1.0);\n}\n")
(define shader-b
  "fn npl_material(in: MaterialIn) -> vec4<f32> {\n  let uv = in.uv;\n  let t = in.p0.x;\n  let a = 0.5 + 0.5 * sin(t * 0.9 + uv.y * 9.0);\n  let b = 0.5 + 0.5 * sin(t * 1.4 + uv.x * 6.0);\n  return vec4<f32>(0.55 + 0.35 * a, 0.18 + 0.30 * b, 0.16 + 0.28 * a, 1.0);\n}\n")

(define headless?
  (and (pair? (command-line))
       (pair? (cdr (command-line)))
       (let ((mode (cadr (command-line))))
         (or (string=? mode "--headless-ppm")
             (string=? mode "--headless-ppm-2x")))))
(define material-result (if headless? "" (ui-shader-compile shader-a)))
(define material-id (if (integer? material-result) material-result 0))

(define (label text)
  `(text (font-size 11.0 weight 700 color ,(lambda () (theme-token 'text-muted)))
         ,text))

(define (quick-actions)
  (map (lambda (name)
         (ui-button name (lambda (_) #f) 'ghost 'sm))
       '("Build" "Run" "Format")))

(define (wave-path w h t)
  (let ((p (make-path))
        (mid (/ h 2.0)))
    (path-move-to! p 0.0 mid)
    (let loop ((x 0.0))
      (if (<= x w)
          (begin
            (path-line-to! p x (+ mid (* 34.0
                                          (sin (+ (* x 0.035) t))
                                          (sin (+ (* x 0.011) (* t 0.4))))))
            (loop (+ x 4.0)))))
    p))

(define (make-studio)
  (let* ((accent-idx (make-signal 0))
         (mode-sig (make-signal 'dark))
         (tab-idx (make-signal 0))
         (inspector-tab (make-signal 0))
         (opacity (make-signal 0.86))
         (snap (make-signal #t))
         (grid (make-signal #t))
         (preset (make-signal "Production"))
         (dialog-open (make-signal #f))
         (toast-msg (make-signal ""))
         (wave-t (make-signal 0.0))
         (hud-sig (make-signal (list 0.0 0)))
         (shader-variant (make-signal 0))
         (shader-src (make-text-buffer shader-a))
         (name (make-text-buffer "untitled.npl"))
         (code (make-text-buffer
                 "(define (compose f g)\n  (lambda (x) (f (g x))))\n\n(define inc (lambda (x) (+ x 1)))\n(define double (lambda (x) (* x 2)))\n\n((compose inc double) 20) ; => 41"))
         (rows (make-signal
                 (list (list "app.npl" "12.4 KB" "ready")
                       (list "scene.sld" "8.1 KB" "ready")
                       (list "theme.sld" "4.7 KB" "warn")
                       (list "build.log" "31 KB" "error"))))
         (columns '(("File" 130) ("Size" 70) ("State" 70))))

    ;; Live canvas: WGSL material backdrop + animated signal waveform.
    ;; Material canvas (WGSL renders as an overlay pass, so keep it separate
    ;; from the vector waveform).
    (define material-canvas
      (if headless?
          `(box (width 320 height 108 radius 8 bg #x241844FF))
          (canvas 320 108
        (lambda (p w h)
          (let ((t (signal-get wave-t))
                (warm? (= (signal-get shader-variant) 1)))
            (if (> material-id 0)
                (painter-shader! p material-id 0 0 w h
                                 (list t 0.0 0.0 0.0)
                                 (list 0.0 0.0 0.0 0.0)
                                 (list 0.0 0.0 0.0 0.0)
                                 (list 0.0 0.0 0.0 0.0))
                (painter-quad! p 0 0 w h (if warm? #x5A2438FF #x241844FF) 8.0))
            (painter-text! p (if warm? "B" "A") 10.0 8.0 12.0 #xFFFFFFFF 20.0)))
        'radius 8.0 'clip #t)))

    ;; Vector waveform canvas, repainted by the wave clock.
    (define wave-canvas
      (if headless?
          `(box (width 320 height 92 radius 8 bg #x101826FF))
          (canvas 320 92
        (lambda (p w h)
          (painter-quad! p 0 0 w h #x101826FF 8.0)
          (let loop ((y 18.0))
            (if (< y h)
                (begin
                  (painter-line! p 0 y w y 1.0 #xFFFFFF10)
                  (loop (+ y 18.0)))))
          (painter-path! p (wave-path w h (signal-get wave-t))
                         #x8EF0C2FF 2.0 #f)
          (painter-text! p "signal" 10.0 6.0 10.0 #x9FB0C8FF 80.0)
          (painter-text! p "120Hz"
                         10.0 (- h 18.0) 10.0 #x8EF0C2FF 80.0))
        'radius 8.0 'clip #t)))

    ;; 120Hz HUD: last frame interval and live C animation count.
    (define hud-canvas
      (canvas 150 30
        (lambda (p w h)
          (painter-quad! p 0 0 w h #x101826FF 6.0)
          (let ((v (signal-get hud-sig)))
            (painter-text! p
                           (string-append "anims " (number->string (cadr v)))
                           8.0 5.0 11.0 #x8EF0C2FF 140.0)
            (painter-text! p
                           (string-append
                             (number->string
                               (inexact (round (* 10.0 (car v)))))
                             " ms")
                           8.0 17.0 10.0 #x9FB0C8FF 140.0)))
        'radius 6.0 'clip #t))

    ;; LiquidGlass floating toolbar, floated by a C oscillator so it keeps
    ;; moving during native window resizes.
    (define glass-toolbar
      (mount-vnode
        `(box (position absolute
               x ,(lambda ()
                    (max 8.0 (- (/ (vector-ref (signal-get window-size-signal) 0)
                                   2.0) 168.0)))
               y ,(lambda ()
                    (max 8.0 (- (vector-ref (signal-get window-size-signal) 1)
                                100.0)))
               width 336 height 48 direction row align center gap 6 padding (7 10)
               radius 24.0
               glass ,(not headless?) glass-strength 1.0 glass-edge 20.0
               glass-dispersion 0.5
               glass-tint #xFFFFFF20 glass-rim #xCCFFFFFF
               bg ,(if headless? #xCC1A1F2EFF 0)
               border-width 1.0 border-color #xFFFFFF33
               shadow-color #x00000066 shadow-blur 18.0)
           (box (width 26 height 26 radius 13 align center justify center
                  bg ,(lambda () (theme-token 'accent)))
             (text (font-size 11.0 weight 800 color #xFFFFFFFF) "S"))
           (text (font-size 12.0 weight 700 color #xFFFFFFFF) "Select")
           (box (flex 1))
           ,(ui-button "Move" (lambda (_) #f) 'ghost 'sm)
           ,(ui-button "Frame" (lambda (_) #f) 'ghost 'sm)
           ,(ui-button "Zoom" (lambda (_) #f) 'ghost 'sm))))
    (define center-content
      (if headless?
          `(box (flex 1 direction column gap 8 padding 12)
             (text (font-size 14.0 weight 700 color #xFFFFFFFF)
                   "Studio editor")
             (text (font-size 11.0 color #xA9B4C8FF)
                   "Interactive tabs are available in the windowed app; headless software rasterizers skip this subtree."))
          (ui-tabs
             (list (cons "Editor"
                         (lambda ()
                           `(box (flex 1 height 430)
                              ,(ui-split-pane
                                 `(box (flex 1 direction column gap 6
                                        padding 10 radius 8 clip #t
                                        bg ,(lambda () (theme-token 'surface-alt)))
                                    (box (direction row align center justify between)
                                      (text (font-size 12.0 weight 700
                                             color ,(lambda () (theme-token 'text)))
                                            "compose.npl")
                                      ,(ui-button "Run"
                                                  (lambda (_)
                                                    (signal-set! toast-msg "Build passed"))
                                                  'primary 'sm))
                                    ,(ui-text-area code "Code"))
                                 `(box (flex 1 direction column gap 8 padding 12 radius 8
                                        bg ,(lambda () (theme-token 'surface))
                                        border-width 1.0
                                        border-color ,(lambda () (theme-token 'border)))
                                    (box (direction row align center justify between)
                                      (text (font-size 12.0 weight 700
                                             color ,(lambda () (theme-token 'text)))
                                            "Preview")
                                      ,(ui-button "Reload shader"
                                                  (lambda (_)
                                                    (let* ((next
                                                            (if (= (signal-get shader-variant) 0)
                                                                1 0))
                                                           (src (if (= next 0) shader-a shader-b)))
                                                      (if (> material-id 0)
                                                          (let ((r (ui-shader-reload! material-id src)))
                                                            (if (string? r)
                                                                (signal-set! toast-msg "Shader reload failed")
                                                                (begin
                                                                  (signal-set! shader-variant next)
                                                                  (signal-set! toast-msg "Shader reloaded"))))
                                                          (signal-set! toast-msg "Material unavailable"))))
                                                  'secondary 'sm))
                                    ,material-canvas
                                    (text (font-size 10.0
                                           color ,(lambda () (theme-token 'text-muted)))
                                          "WGSL material · hot reload")
                                    ,wave-canvas
                                    (text (font-size 10.0
                                           color ,(lambda () (theme-token 'text-muted)))
                                          "Canvas waveform · vector path"))
                                 0.52))))
                  (cons "Data"
                        (lambda ()
                          `(box (flex 1 direction column)
                             ,(ui-data-table columns rows 260.0))))
                  (cons "Diff"
                        (lambda ()
                          `(box (flex 1 direction column gap 6 padding 12 radius 8
                                 bg ,(lambda () (theme-token 'surface)))
                             (text (font-size 13.0 color ,(lambda () (theme-token 'text)))
                                   "+ (define (compose f g)")
                             (text (font-size 13.0 color ,(lambda () (theme-token 'success)))
                                   "- old compose helper"))))
                  (cons "Stream"
                        (lambda ()
                          `(box (flex 1 direction column)
                             ,(virtual-list-lazy
                                100000
                                (lambda (idx)
                                  (list idx (string-append "row " (number->string idx))))
                                24.0 380.0
                                (lambda (idx item)
                                  `(box (height 24 direction row align center padding (0 12)
                                         bg ,(lambda ()
                                               (if (= (modulo idx 2) 0)
                                                   (theme-token 'surface)
                                                   (theme-token 'surface-alt))))
                                     (text (font-size 12.0 wrap none
                                            color ,(lambda () (theme-token 'text-muted)))
                                           ,(cadr item))))
                                (lambda (item) (car item))))))
             tab-idx))))
    ;; Scheme-side wave clock; the C glass toolbar keeps floating even while
    ;; the native resize loop blocks this timer.  Headless software rasterizers
    ;; skip the async clock and heavy glass/material passes.
    (if (not headless?)
        (let ((running #t)
          (last-j (current-jiffy)))
      (on-cleanup (lambda () (set! running #f)))
      (ui-spawn-async
        (lambda ()
          (let loop ()
            (if running
                (begin
                  (virtual-thread-sleep! 0.033)
                  (ui-enqueue-main!
                    (lambda ()
                      (let ((now (current-jiffy)))
                        (signal-set!
                          hud-sig
                          (list (/ (- now last-j) (inexact (jiffies-per-second)))
                                (ui-scene-active-anims)))
                        (set! last-j now))
                      (signal-update! wave-t (lambda (v) (+ v 0.033)))))
                  (loop)))))
            #f)))

    (if (not headless?)
        (node-oscillate! glass-toolbar 1 0.0 6.0 0.6 0.0))

    `(box (flex 1 direction column bg ,(lambda () (theme-token 'bg)))

       ;; Header (tw utility tokens + explicit border width).
       (box ,(append (tw 'flex-row 'items-center 'gap-3 'px-4
                         'bg-surface-alt 'border-default)
                     (list 'height 56.0 'border-width 1.0))
         (box (width 30 height 30 radius 8 align center justify center
                bg ,(lambda () (theme-token 'accent)))
           (text (font-size 16.0 weight 800 color #xFFFFFFFF) "N"))
         (box (direction column gap 1)
           (text (font-size 15.0 weight 700 color ,(lambda () (theme-token 'text)))
                 "NPL Studio")
           (text (font-size 11.0 color ,(lambda () (theme-token 'text-muted)))
                 "workspace · compose.npl"))
         (box (flex 1))
         ,hud-canvas
         (box (width 280)
           ,(ui-tabs
             (list (cons "Design" (lambda () `(box (height 0))))
                   (cons "Code" (lambda () `(box (height 0))))
                   (cons "Data" (lambda () `(box (height 0)))))
             tab-idx
             'segmented))
         ,(ui-button
            (lambda () (if (eq? (signal-get mode-sig) 'dark) "Light" "Dark"))
            (lambda (_)
              (signal-set! mode-sig
                           (if (eq? (signal-get mode-sig) 'dark) 'light 'dark)))
            'secondary 'sm)
         ,(ui-button "Share" (lambda (_) (signal-set! dialog-open #t)) 'primary 'sm))

       ;; Body.
       (box (flex 1 direction row align stretch)

         ;; Sidebar.
         (box ,(append (tw 'flex-col 'gap-2 'p-3 'bg-surface 'border-default)
                       (list 'width 232.0 'border-width 1.0))
           (box (direction row align center justify between)
             ,(label "WORKSPACE")
             ,(ui-button "New"
                         (lambda (_) (signal-set! toast-msg "Created file"))
                         'ghost 'sm))
           ,(ui-tree-view
             '(("compose" (("src" (("app.npl" ())
                                  ("scene.sld" ())
                                  ("theme.sld" ())))
                           ("examples" (("studio_showcase.scm" ())))))
               ("build" (("app" ()))))
             (lambda (name)
               (signal-set! toast-msg (string-append "Selected " name))))
           (box (height 1 bg ,(lambda () (theme-token 'border))))
           ,(label "QUICK ACTIONS")
           ,@(quick-actions)
           (box (flex 1))
           (box ,(append (tw 'flex-col 'gap-1 'p-3 'rounded-lg
                             'bg-surface-alt 'border-default)
                         (list 'border-width 1.0))
             (text (font-size 12.0 weight 700 color ,(lambda () (theme-token 'text)))
                   "Session")
             (text (font-size 11.0 color ,(lambda () (theme-token 'text-muted)))
                   "120 Hz · GPU backend")))

         ;; Center.
         (box (flex 1 direction column gap 8 padding 12)
           ,center-content
           (box (height 1 bg ,(lambda () (theme-token 'border))))
           (text (font-size 11.0 color ,(lambda () (theme-token 'text-muted)))
                 "Ln 7 · UTF-8 · NPL"))

         ;; Inspector.
         (box ,(append (tw 'flex-col 'gap-3 'p-3 'bg-surface 'border-default)
                       (list 'width 286.0 'border-width 1.0))
           (box (direction row align center justify between)
             ,(label "INSPECTOR")
             ,(ui-icon 3 14 (lambda () (theme-token 'text-muted))))
           ,(ui-tabs
             (list (cons "Props"
                         (lambda ()
                           `(box (direction column gap 10)
                              (box (direction column gap 4)
                                (text (font-size 12.0 color ,(lambda () (theme-token 'text-muted)))
                                      "name")
                                ,(ui-text-input name "File name"))
                              (box (direction column gap 4)
                                (text (font-size 12.0 color ,(lambda () (theme-token 'text-muted)))
                                      "preset")
                                ,(ui-select '("Production" "Preview" "Debug") preset))
                              (text (font-size 12.0 color ,(lambda () (theme-token 'text-muted)))
                                    "opacity")
                              ,(ui-slider opacity 0.2 1.0 220.0)
                              ,(ui-checkbox "Snap to grid" snap)
                              (box (direction row align center gap 10)
                                (text (font-size 12.0 color ,(lambda () (theme-token 'text-muted)))
                                      "grid overlay")
                                ,(ui-switch grid)))))
                  (cons "Shader"
                        (lambda ()
                          `(box (direction column gap 6)
                             (text (font-size 11.0 color ,(lambda () (theme-token 'text-muted)))
                                   "fn npl_material(in: MaterialIn)")
                             ,(ui-text-area shader-src "WGSL")
                             ,(ui-button "Apply shader"
                                         (lambda (_)
                                           (let ((r (ui-shader-reload!
                                                     material-id
                                                     (text-buffer-text shader-src))))
                                             (if (string? r)
                                                 (signal-set! toast-msg
                                                              (string-append "Shader error: " r))
                                                 (signal-set! toast-msg "Shader applied"))))
                                         'primary 'sm))))
                  (cons "Layer"
                        (lambda ()
                          `(box (direction column gap 8)
                             ,(ui-text-area code "Layer notes")
                             (text (font-size 11.0 color ,(lambda () (theme-token 'text-muted)))
                                   "Selected: compose.npl")))))
             inspector-tab
             'segmented)
           (box (height 1 bg ,(lambda () (theme-token 'border))))
           ,(label "ACCENT")
           (box (direction row gap 8)
             ,@(map (lambda (i)
                      `(box (width 26 height 26 radius 7
                             bg ,(vector-ref seeds i)
                             border-width 2
                             border-color ,(lambda ()
                                             (if (= i (signal-get accent-idx))
                                                 #xFFFFFFFF 0))
                             on-click ,(lambda (_)
                                         (signal-set! accent-idx i)
                                         'stop))))
                    (list 0 1 2 3)))
           (box (flex 1))
           ,(ui-button "Export…"
                       (lambda (_) (signal-set! toast-msg "Exported bundle"))
                       'primary)))

       ;; Status bar.
       (box (height 28 direction row align center gap 12 padding (0 14)
              bg ,(lambda () (theme-token 'surface-alt))
              border-width 1.0
              border-color ,(lambda () (theme-token 'border)))
         (box (width 6 height 6 radius 3 bg ,(lambda () (theme-token 'success))))
         (text (font-size 11.0 color ,(lambda () (theme-token 'text-muted)))
               "Ready · 0 errors · 1 warning")
         (box (flex 1))
         (text (font-size 11.0 color ,(lambda () (theme-token 'text-muted)))
               "NPL · wgpu native"))

       ,glass-toolbar

       ,(ui-dialog dialog-open "Share workspace"
          (lambda ()
            `(box (direction column gap 10)
               (text (font-size 14.0 color ,(lambda () (theme-token 'text)))
                     "Create a read-only link to this workspace?")
               (box (direction row gap 8 justify end)
                 ,(ui-button "Cancel"
                             (lambda (_) (signal-set! dialog-open #f))
                             'ghost)
                 ,(ui-button "Create link"
                             (lambda (_)
                               (signal-set! dialog-open #f)
                               (signal-set! toast-msg "Link copied to clipboard"))
                             'primary))))
          (lambda () (signal-set! dialog-open #f)))
       ,(ui-toast toast-msg 'success))))

(ui-run "NPL Studio — Showcase" 1280 820 make-studio)

(let ((args (command-line)))
  (if (and (pair? (cdr args))
           (or (string=? (cadr args) "--headless-ppm")
               (string=? (cadr args) "--headless-ppm-2x")))
      (let* ((scale (if (string=? (cadr args) "--headless-ppm-2x") 2 1))
             (out-path (if (pair? (cddr args)) (list-ref args 2) "studio_showcase.ppm"))
             (pw (* 960 scale))
             (ph (* 640 scale))
             (rgba (ui-run-headless-frame 960 640 make-studio (inexact scale))))
        (let ((port (open-binary-output-file out-path)))
          (write-bytevector
            (string->utf8 (string-append "P6\n" (number->string pw) " "
                                         (number->string ph) "\n255\n")) port)
          (let ((rgb (make-bytevector (* pw ph 3) 0)))
            (let loop ((i 0) (j 0))
              (if (< i (* pw ph 4))
                  (begin
                    (bytevector-u8-set! rgb j (bytevector-u8-ref rgba i))
                    (bytevector-u8-set! rgb (+ j 1) (bytevector-u8-ref rgba (+ i 1)))
                    (bytevector-u8-set! rgb (+ j 2) (bytevector-u8-ref rgba (+ i 2)))
                    (loop (+ i 4) (+ j 3)))))
            (write-bytevector rgb port))
          (close-port port))
        (display "Wrote headless render to ") (display out-path) (newline))
      (ui-run "NPL Studio — Showcase" 1280 820 make-studio)))
