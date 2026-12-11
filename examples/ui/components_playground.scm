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
         (checked (make-signal #t))
         (enabled (make-signal #t))
         (volume (make-signal 0.4))
         (choice (make-signal "Option A"))
         (tab-idx (make-signal 0))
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
                                   " · density ×" (number->string (signal-get density-sig))))))
         ,(ui-button (lambda () (if (eq? (signal-get mode-sig) 'dark)
                                    "Light mode" "Dark mode"))
                     (lambda (_)
                       (signal-set! mode-sig
                                    (if (eq? (signal-get mode-sig) 'dark)
                                        'light 'dark)))
                     'secondary))

       (box (direction row gap 18 align center flex-wrap padding 10 flex-shrink 0
              radius ,(lambda () (theme-token 'radius-md 8.0))
              bg ,(lambda () (theme-token 'surface-alt))
              border-width 1.0
              border-color ,(lambda () (theme-token 'border)))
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
         (text (font-size 12.0 weight 700
                color ,(lambda () (theme-token 'text-muted))) "RADIUS")
         ,(ui-slider radius-sig 0.5 2.0 100.0)
         (text (font-size 12.0 weight 700
                color ,(lambda () (theme-token 'text-muted))) "DENSITY")
         ,(ui-slider density-sig 0.85 1.2 100.0))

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
            'surface-material 'solid))))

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
