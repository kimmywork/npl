;; Theme Lab — OKLCH seed derivation, accent swatches and WCAG readout.
;;
;; Accent, hover, active, subtle, focus ring, accent-fg and five surface
;; levels all derive from one seed colour.  accent-fg on accent is guaranteed
;; >= 4.5:1 by clamping lightness when necessary.
;;
;; Run:
;;   NPL_NATIVE_PATH=build/lib/npl/native ./build/bin/npli --stdlib-root lib \
;;     examples/ui/theme_lab.scm

(import (scheme base)
        (scheme inexact)
        (scheme write)
        (npl ui))

(define seeds
  (vector #xEAB308FF #x1D4ED8FF #x10B981FF #xF43F5EFF #x8B5CF6FF))

(define (scoped-color key)
  (with-theme
    (make-theme-from-seed 'mode 'light 'accent #x0EA5E9FF)
    (lambda () (theme-token key))))

(define (make-theme-lab-app)
  (let* ((accent-idx (make-signal 2))
         (mode-sig (make-signal 'dark))
         (material-sig (make-signal 'liquid-glass))
         (theme-now
          (lambda ()
            (make-theme-from-seed
              'mode (signal-get mode-sig)
              'accent (vector-ref seeds (signal-get accent-idx))
              'surface-material (signal-get material-sig))))
         (contrast
          (lambda (a b)
            (number->string
              (exact (round (* 10.0 (theme-contrast a b)))))))
         (swatch
          (lambda (i)
            `(box (width 54 height 54 radius 13 border-width 2
                   bg ,(vector-ref seeds i)
                   border-color ,(lambda ()
                                   (if (= i (signal-get accent-idx))
                                       #xFFFFFFFF 0))
                   on-click ,(lambda (_)
                               (signal-set! accent-idx i)
                               'stop))))))

    (create-effect (lambda () (set-theme! (theme-now))))

    `(box (flex 1 direction column gap 18 padding 26
           bg ,(lambda () (theme-token 'bg)))
       (text (font-size 30.0 weight 800 color ,(lambda () (theme-token 'text)))
             "Theme Lab")
       (text (font-size 14.0 color ,(lambda () (theme-token 'text-muted)))
             "One OKLCH accent seed → hover / active / subtle / ring / surfaces.")
       (box (direction row align center gap 12)
         ,@(map swatch (list 0 1 2 3 4))
         ,(ui-button
            (lambda () (if (eq? (signal-get mode-sig) 'dark)
                           "Switch to Light" "Switch to Dark"))
            (lambda (_)
              (signal-set! mode-sig
                           (if (eq? (signal-get mode-sig) 'dark)
                               'light 'dark)))
            'secondary)
         ,(ui-button
            (lambda () (if (eq? (signal-get material-sig) 'liquid-glass)
                           "Glass" "Solid"))
            (lambda (_)
              (signal-set! material-sig
                           (if (eq? (signal-get material-sig) 'liquid-glass)
                               'solid 'liquid-glass)))
            'secondary))
       (text (font-size 13.0 color ,(lambda () (theme-token 'text-muted)))
             ,(lambda ()
                (string-append "mode " (symbol->string (signal-get mode-sig))
                               " · material " (symbol->string (signal-get material-sig))
                               " · seed #" (number->string
                                             (vector-ref seeds (signal-get accent-idx)) 16))))
       (box (flex 1 direction row gap 18
              bg ,(lambda () (theme-token 'surface))
              radius 16 border-width 1.0
              border-color ,(lambda () (theme-token 'border))
              padding 20
              shadow-color #x00000055 shadow-blur 18.0)
         (box (flex 1 direction column gap 12)
           (text (font-size 18.0 weight 700 color ,(lambda () (theme-token 'text)))
                 "Current theme")
           ,(ui-button "Accent" (lambda (_) #f))
           ,(ui-button "Secondary" (lambda (_) #f) 'secondary)
           ,(ui-button "Danger" (lambda (_) #f) 'danger)
           (box (direction row gap 10)
             (box (width 40 height 40 radius 11 bg ,(lambda () (theme-token 'accent))))
             (box (width 40 height 40 radius 11 bg ,(lambda () (theme-token 'accent-hover))))
             (box (width 40 height 40 radius 11 bg ,(lambda () (theme-token 'accent-active))))
             (box (width 40 height 40 radius 11 bg ,(lambda () (theme-token 'accent-subtle)))))
           (text (font-size 13.0 color ,(lambda () (theme-token 'text-muted)))
                 "accent · hover · active · subtle"))
         (box (flex 1 direction column gap 10 border-width 1.0
                bg ,(scoped-color 'bg)
                border-color ,(scoped-color 'surface-hover)
                radius 14 padding 16)
           (text (font-size 16.0 weight 700 color ,(scoped-color 'text))
                 "Scoped with-theme")
           (text (font-size 13.0 color ,(scoped-color 'text))
                 "Fixed Porcelain accent, independent of the toggles.")
           (text (font-size 12.0 color ,(scoped-color 'text))
                 "Local surface, accent and accent-text.")
           (box (width 150 height 36 radius 9 bg ,(scoped-color 'accent)
                  align center justify center)
             (text (font-size 13.0 weight 700 color ,(scoped-color 'accent-text))
                   "Scoped accent"))
           (box (direction row gap 10)
             (box (width 30 height 30 radius 8 bg ,(scoped-color 'bg)))
             (box (width 30 height 30 radius 8 bg ,(scoped-color 'surface-alt)))
             (box (width 30 height 30 radius 8 bg ,(scoped-color 'surface-hover)))
             (box (width 30 height 30 radius 8 bg ,(scoped-color 'surface-active))))))
       (box (direction row gap 22)
         (text (font-size 13.0 color ,(lambda () (theme-token 'text-muted)))
               ,(lambda () (string-append "accent-fg / accent = "
                                          (contrast (theme-token 'accent-text)
                                                    (theme-token 'accent))
                                          " / 10")))
         (text (font-size 13.0 color ,(lambda () (theme-token 'text-muted)))
               ,(lambda () (string-append "text / bg = "
                                          (contrast (theme-token 'text)
                                                    (theme-token 'bg))
                                          " / 10")))
         (text (font-size 13.0 color ,(lambda () (theme-token 'text-muted)))
               "radius-md / density / ui-scale are tokens too.")))))

(ui-run "NPL UI — Theme Lab" 980 640 make-theme-lab-app)
