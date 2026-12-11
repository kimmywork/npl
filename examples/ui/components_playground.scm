;; Components playground — every standard component with live configuration.
;;
;; Change accent seed, mode, radius/density and watch the whole component set
;; update.  Run:
;;   NPL_NATIVE_PATH=build/lib/npl/native ./build/bin/npli --stdlib-root lib \
;;     examples/ui/components_playground.scm

(import (scheme base)
        (scheme inexact)
        (scheme write)
        (npl ui))

(define seeds (vector #xEAB308FF #x1D4ED8FF #x10B981FF #xF43F5EFF #x8B5CF6FF))

;; A WGSL material compiled once at startup.  The card falls back to a plain
;; gradient if this machine's backend rejects the shader.
(define material-src
  "fn npl_material(in: MaterialIn) -> vec4<f32> {\n  let uv = in.uv;\n  let t = in.p0.x;\n  let a = 0.5 + 0.5 * sin(t + uv.x * 6.2831);\n  let b = 0.5 + 0.5 * sin(t * 1.3 + uv.y * 6.2831 + uv.x * 3.0);\n  let g = 0.5 + 0.5 * sin(t * 0.7 + (uv.x + uv.y) * 4.0);\n  return vec4<f32>(0.12 + 0.62 * a, 0.10 + 0.48 * b, 0.42 + 0.55 * g, 1.0);\n}\n")
(define material-result (ui-shader-compile material-src))
(define material-id (if (integer? material-result) material-result 0))

(define (choice-chip label value sig)
  (pressable
    (lambda (_)
      (signal-set! sig value)
      'stop)
    (lambda (hovered active focused)
      `(box (padding (6 12)
              radius ,(lambda () (theme-token 'radius-sm 6.0))
              bg ,(lambda ()
                    (cond ((eq? (signal-get sig) value)
                           (theme-token 'accent))
                          ((signal-get hovered)
                           (theme-token 'surface-hover))
                          (else (theme-token 'surface-alt))))
              border-width 1.0
              border-color ,(lambda ()
                              (if (eq? (signal-get sig) value)
                                  (theme-token 'accent)
                                  (theme-token 'border)))
              cursor pointer)
         (text (font-size 12.0 weight 700
                color ,(lambda ()
                        (if (eq? (signal-get sig) value)
                            #xFFFFFFFF
                            (theme-token 'text-muted))))
               ,label)))))

(define (glass-demo)
  `(box (position relative width 360 height 150 radius 22 clip #t
         bg #x0B1220FF bg2 #x2A1240FF
         border-width 1.0
         border-color #xFFFFFF22)
     (box (position absolute x -10 y -20 width 220 height 160 radius 90
           bg #xFF3B6BFF bg2 #x7A5CFFFF))
     (box (position absolute x 170 y -40 width 220 height 180 radius 100
           bg #x22D3EEFF bg2 #x0EA5E9FF))
     (box (position absolute x 120 y 70 width 250 height 170 radius 100
           bg #xF59E0BFF bg2 #xEC4899FF))
     (box (position absolute x 20 y 22 width 250 height 106 radius 28
           direction column justify center gap 5 padding 18
           glass #t
           glass-strength 1.0
           glass-edge 26.0
           glass-dispersion 0.6
           glass-tint #xFFFFFF1C
           glass-rim #xCCFFFFFF)
       (text (font-size 17.0 weight 800 color #xFFFFFFFF) "Liquid Glass")
       (text (font-size 12.0 color #xD9E6FFFF)
             "Kawase backdrop · refraction · rim"))))

(define (material-demo)
  (if (> material-id 0)
      (canvas 300 150
        (lambda (p w h)
          (painter-shader! p material-id 0 0 w h
                           (list 1.7 0.0 0.0 0.0)
                           (list 0.0 0.0 0.0 0.0)
                           (list 0.0 0.0 0.0 0.0)
                           (list 0.0 0.0 0.0 0.0))
          (painter-text! p "WGSL material" 14.0 16.0 16.0 #xFFFFFFFF 240.0)
          (painter-text! p "compiled at runtime · live params"
                         14.0 40.0 11.0 #xE6F0FFFF 260.0))
        'radius 22.0 'clip #t)
      (canvas 300 150
        (lambda (p w h)
          (painter-quad! p 0 0 w h #x7C3AEDFF 22.0)
          (painter-text! p "Material unavailable" 14.0 16.0 14.0
                         #xFFFFFFFF 260.0))
        'radius 22.0 'clip #t)))


(define (card title . children)
  `(box (direction column gap 10 padding 14
         radius ,(lambda () (theme-token 'radius-lg 14.0))
         bg ,(lambda () (theme-token 'surface))
         border-width 1.0
         border-color ,(lambda () (theme-token 'border))
         shadow-color #x00000044 shadow-blur 14.0)
     (text (font-size 15.0 weight 700
            color ,(lambda () (theme-token 'text)))
           ,title)
     ,@children))

(define (button-matrix)
  (map (lambda (v)
         `(box (direction row gap 10 align center)
            (box (width 78)
              (text (font-size 12.0 weight 700
                     color ,(lambda () (theme-token 'text-muted)))
                    ,(symbol->string v)))
            ,@(map (lambda (sz)
                     (ui-button (string-append (symbol->string v)
                                               " " (symbol->string sz))
                                (lambda (_) #f) v sz))
                   '(sm md lg))))
       '(primary secondary ghost danger)))

(define (make-playground)
  (let* ((accent-idx (make-signal 2))
         (mode-sig (make-signal 'dark))
         (radius-sig (make-signal 1.0))
         (density-sig (make-signal 1.0))
         (corner-sig (make-signal 'circular))
         (checked (make-signal #t))
         (enabled (make-signal #t))
         (volume (make-signal 0.4))
         (choice (make-signal "Option A"))
         (tab-idx (make-signal 0))
         (tab2-idx (make-signal 1))
         (dialog-open (make-signal #f))
         (toast-msg (make-signal ""))
         (name (make-text-buffer "NPL"))
         (notes (make-text-buffer "mono\ntext area\nline three"))
         (rows-sig
          (make-signal
            (list (list "alpha" "120" "ok")
                  (list "bravo" "84" "warn")
                  (list "charlie" "240" "ok")
                  (list "delta" "36" "error"))))
         (columns '(("Name" 110) ("Size" 70) ("State" 80))))

    (define content
  `(box (direction column gap 14 padding 18
           bg ,(lambda () (theme-token 'bg)))
       (box (direction row align center justify between gap 16 flex-shrink 0)
         (box (direction column gap 2)
           (text (font-size 27.0 weight 800
                  color ,(lambda () (theme-token 'text)))
                 "Components Playground")
           (text (font-size 13.0 color ,(lambda () (theme-token 'text-muted)))
                 ,(lambda ()
                    (string-append "accent #"
                                   (number->string
                                     (vector-ref seeds (signal-get accent-idx)) 16)
                                   " · " (symbol->string (signal-get mode-sig))
                                   " · radius ×" (number->string (signal-get radius-sig))
                                   " · density ×" (number->string (signal-get density-sig))
                                   " · corners " (symbol->string (signal-get corner-sig))))))
         ,(ui-button (lambda () (if (eq? (signal-get mode-sig) 'dark)
                                    "Light mode" "Dark mode"))
                     (lambda (_)
                       (signal-set! mode-sig
                                    (if (eq? (signal-get mode-sig) 'dark)
                                        'light 'dark)))
                     'secondary))

       (box (direction column gap 12 padding 12 flex-shrink 0
              radius ,(lambda () (theme-token 'radius-md 8.0))
              bg ,(lambda () (theme-token 'surface-alt))
              border-width 1.0
              border-color ,(lambda () (theme-token 'border)))
         (box (direction row gap 16 align center flex-wrap)
           (text (font-size 12.0 weight 700
                  color ,(lambda () (theme-token 'text-muted))) "ACCENT")
           ,@(map (lambda (i)
                    `(box (width 32 height 32 radius 8
                           bg ,(vector-ref seeds i)
                           border-width 2
                           border-color ,(lambda ()
                                           (if (= i (signal-get accent-idx))
                                               #xFFFFFFFF 0))
                           on-click ,(lambda (_)
                                       (signal-set! accent-idx i)
                                       'stop))))
                  (list 0 1 2 3 4))
           (box (width 1 height 24 bg ,(lambda () (theme-token 'border))))
           (text (font-size 12.0 weight 700
                  color ,(lambda () (theme-token 'text-muted))) "RADIUS")
           ,(ui-slider radius-sig 0.5 2.0 190.0))
         (box (direction row gap 16 align center flex-wrap)
           (text (font-size 12.0 weight 700
                  color ,(lambda () (theme-token 'text-muted))) "DENSITY")
           ,(ui-slider density-sig 0.85 1.2 190.0)
           (box (width 1 height 24 bg ,(lambda () (theme-token 'border))))
           (text (font-size 12.0 weight 700
                  color ,(lambda () (theme-token 'text-muted))) "CORNERS")
           ,(choice-chip "Circular" 'circular corner-sig)
           ,(choice-chip "Continuous" 'continuous corner-sig)))

       (box (direction row gap 14 align start flex-shrink 0)
         (box (flex 1 direction column gap 14)
           ,(apply card (cons "Buttons" (button-matrix)))
           ,(card "Forms"
              `(box (direction row gap 12)
                (box (flex 1 direction column gap 4)
                  (text (font-size 12.0 color ,(lambda () (theme-token 'text-muted)))
                        "text input")
                  ,(ui-text-input name "Your name"))
                (box (flex 1 direction column gap 4)
                  (text (font-size 12.0 color ,(lambda () (theme-token 'text-muted)))
                        "select")
                  ,(ui-select '("Option A" "Option B" "Option C") choice)))
              `(box (direction row gap 18 align center)
                ,(ui-checkbox "Checkbox" checked)
                ,(ui-switch enabled)
                (text (font-size 12.0 color ,(lambda () (theme-token 'text-muted)))
                      ,(lambda () (string-append
                                    "volume "
                                    (number->string
                                      (inexact (round (* 100 (signal-get volume)))))
                                    "%"))))
              `(box (width 260) ,(ui-slider volume 0.0 1.0 240.0)))
           ,(card "Text area"
              (ui-text-area notes "Notes")))

         (box (flex 1 direction column gap 14)
           ,(card "Tabs"
              (ui-tabs
                 (list (cons "Overview"
                             (lambda ()
                               `(box (direction column gap 6)
                                  (text (font-size 13.0
                                         color ,(lambda () (theme-token 'text)))
                                        "Tabs keep subtrees alive.")
                                  ,(ui-button "Action" (lambda (_) #f)))))
                       (cons "Details"
                             (lambda ()
                               `(box (direction column gap 6)
                                  (text (font-size 13.0
                                         color ,(lambda () (theme-token 'text)))
                                        "Second tab.")
                                  ,(ui-checkbox "Enable" checked)))))
                 tab-idx))
           ,(card "Tabs · segmented"
              (ui-tabs
                 (list (cons "Day"
                             (lambda ()
                               `(box (direction column gap 6)
                                  (text (font-size 13.0
                                         color ,(lambda () (theme-token 'text)))
                                        "Segmented control style."))))
                       (cons "Week"
                             (lambda ()
                               `(box (direction column gap 6)
                                  (text (font-size 13.0
                                         color ,(lambda () (theme-token 'text)))
                                        "Raised selected chip."))))
                       (cons "Month"
                             (lambda ()
                               `(box (direction column gap 6)
                                  (text (font-size 13.0
                                         color ,(lambda () (theme-token 'text)))
                                        "Keyboard roving inherited.")))))
                 tab2-idx
                 'segmented))
           ,(card "Tree"
              (ui-tree-view
                 '(("src" (("ui" (("components.sld" ())
                                 ("canvas.sld" ())))
                           ("examples" (("playground.scm" ())))))
                   ("tools" (("gen-icons.py" ()))))
                 (lambda (label) #f)))
           ,(card "Data table"
              (ui-data-table columns rows-sig 190.0))))

       (box (direction row gap 14 flex-shrink 0)
         ,(card "Surfaces"
            `(box (direction row gap 14 align start)
               ,(glass-demo)
               ,(material-demo))))

       (box (direction row gap 14 flex-shrink 0)
         ,(card "Menu"
            (ui-menu
               (list (cons "New file" (cons "cmd+n" (lambda (_) #f)))
                     (cons "Open" (cons "cmd+o" (lambda (_) #f)))
                     '---
                     (cons "Preferences" (cons "cmd+," (lambda (_) #f))))
               (lambda () #f)))
         ,(card "Split pane"
            `(box (height 104)
              ,(ui-split-pane
                 `(box (flex 1 padding 10 radius 8
                        bg ,(lambda () (theme-token 'surface-alt)))
                    (text (font-size 13.0 color ,(lambda () (theme-token 'text)))
                          "left"))
                 `(box (flex 1 padding 10 radius 8
                        bg ,(lambda () (theme-token 'surface)))
                    (text (font-size 13.0 color ,(lambda () (theme-token 'text)))
                          "right"))
                 0.42)))
         ,(card "Overlays"
            `(box (direction row gap 10)
              ,(ui-button "Dialog" (lambda (_) (signal-set! dialog-open #t)))
              ,(ui-button "Toast"
                          (lambda (_)
                            (signal-set! toast-msg "Saved to workspace")
                            'stop)
                          'secondary)
              ,(ui-button "Clear"
                          (lambda (_) (signal-set! toast-msg ""))
                          'ghost))))))

    (create-effect
      (lambda ()
        (set-theme!
          (make-theme-from-seed
            'mode (signal-get mode-sig)
            'accent (vector-ref seeds (signal-get accent-idx))
            'radius-scale (signal-get radius-sig)
            'density (signal-get density-sig)
            'surface-material 'solid))
        (scene-corner-style! (signal-get corner-sig))))

    `(box (flex 1 bg ,(lambda () (theme-token 'bg)))
       ,(scroll-view '(flex 1 direction column clip #t)
           (list content)
           1600.0)

       ,(ui-dialog dialog-open "Dialog component"
          (lambda ()
            `(box (direction column gap 8)
               (text (font-size 14.0 color ,(lambda () (theme-token 'text)))
                     "Escape closes; the portal follows the logical window size.")
               ,(ui-button "Close"
                           (lambda (_) (signal-set! dialog-open #f)))))
          (lambda () (signal-set! dialog-open #f)))
       ,(ui-toast toast-msg 'success))))

(ui-run "NPL UI — Components Playground" 1180 900 make-playground)
