;; NPL Studio — Prompt D comprehensive showcase.
;;
;; A desktop layout assembled from the standard component library: tree
;; sidebar, segmented workspace tabs, split code/preview editor, inspector,
;; data table, status bar, dialog and animated toast.
;;
;; Run:
;;   NPL_NATIVE_PATH=build/lib/npl/native ./build/bin/npli --stdlib-root lib \
;;     examples/ui/studio_showcase.scm

(import (scheme base)
        (scheme inexact)
        (scheme write)
        (npl ui))

(define seeds (vector #x8B5CF6FF #x10B981FF #xF43F5EFF #xEAB308FF))

(define (label text)
  `(text (font-size 11.0 weight 700 color ,(lambda () (theme-token 'text-muted)))
         ,text))

(define (quick-actions)
  (map (lambda (name)
         (ui-button name (lambda (_) #f) 'ghost 'sm))
       '("Build" "Run" "Format")))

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
         (name (make-text-buffer "untitled.npl"))
         (code (make-text-buffer
                 "(define (compose f g)\n  (lambda (x) (f (g x))))\n\n(define inc (lambda (x) (+ x 1)))\n(define double (lambda (x) (* x 2)))\n\n((compose inc double) 20) ; => 41"))
         (rows (make-signal
                 (list (list "app.npl" "12.4 KB" "ready")
                       (list "scene.sld" "8.1 KB" "ready")
                       (list "theme.sld" "4.7 KB" "warn")
                       (list "build.log" "31 KB" "error"))))
         (columns '(("File" 130) ("Size" 70) ("State" 70))))

    (create-effect
      (lambda ()
        (set-theme!
          (make-theme-from-seed
            'mode (signal-get mode-sig)
            'accent (vector-ref seeds (signal-get accent-idx))
            'radius-scale 1.0
            'density 1.0
            'surface-material 'solid))))

    `(box (flex 1 direction column bg ,(lambda () (theme-token 'bg)))

       ;; Header
       (box (height 56 direction row align center gap 12 padding (0 16)
              bg ,(lambda () (theme-token 'surface-alt))
              border-width 1.0
              border-color ,(lambda () (theme-token 'border)))
         (box (width 30 height 30 radius 8 align center justify center
                bg ,(lambda () (theme-token 'accent)))
           (text (font-size 16.0 weight 800 color #xFFFFFFFF) "N"))
         (box (direction column gap 1)
           (text (font-size 15.0 weight 700 color ,(lambda () (theme-token 'text)))
                 "NPL Studio")
           (text (font-size 11.0 color ,(lambda () (theme-token 'text-muted)))
                 "workspace · compose.npl"))
         (box (flex 1))
         (box (width 280)
           ,(ui-tabs
             (list (cons "Design"
                         (lambda ()
                           `(box (height 0))))
                   (cons "Code"
                         (lambda ()
                           `(box (height 0))))
                   (cons "Data"
                         (lambda ()
                           `(box (height 0)))))
             tab-idx
             'segmented))
         ,(ui-button
            (lambda () (if (eq? (signal-get mode-sig) 'dark) "Light" "Dark"))
            (lambda (_)
              (signal-set! mode-sig
                           (if (eq? (signal-get mode-sig) 'dark) 'light 'dark)))
            'secondary 'sm)
         ,(ui-button "Share" (lambda (_) (signal-set! dialog-open #t)) 'primary 'sm))

       ;; Body
       (box (flex 1 direction row align stretch)

         ;; Sidebar
         (box (width 232 direction column gap 10 padding 12
                bg ,(lambda () (theme-token 'surface))
                border-width 1.0
                border-color ,(lambda () (theme-token 'border)))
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
           (box (padding 10 radius 8 direction column gap 4
                  bg ,(lambda () (theme-token 'surface-alt))
                  border-width 1.0
                  border-color ,(lambda () (theme-token 'border)))
             (text (font-size 12.0 weight 700 color ,(lambda () (theme-token 'text)))
                   "Session")
             (text (font-size 11.0 color ,(lambda () (theme-token 'text-muted)))
                   "120 Hz · GPU backend")))

         ;; Center
         (box (flex 1 direction column gap 8 padding 12)
           ,(ui-tabs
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
                                    (text (font-size 12.0 weight 700
                                           color ,(lambda () (theme-token 'text)))
                                          "Preview")
                                    (box (flex 1 radius 6 bg #x121826FF bg2 #x241844FF)
                                      (box (flex 1 padding 14 direction column gap 6
                                             justify center)
                                        (text (font-size 24.0 weight 800 color #xFFFFFFFF)
                                              "41")
                                        (text (font-size 12.0 color #xA9B4C8FF)
                                              "compose inc double 20")))
                                    (text (font-size 11.0 color ,(lambda () (theme-token 'text-muted)))
                                          "Evaluated in 0.8 ms"))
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
                                   "- old compose helper")))))
             tab-idx)
           (box (height 1 bg ,(lambda () (theme-token 'border))))
           (text (font-size 11.0 color ,(lambda () (theme-token 'text-muted)))
                 "Ln 7 · UTF-8 · NPL"))

         ;; Inspector
         (box (width 286 direction column gap 12 padding 14
                bg ,(lambda () (theme-token 'surface))
                border-width 1.0
                border-color ,(lambda () (theme-token 'border)))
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

       ;; Status bar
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
