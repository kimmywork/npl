;; Utility-token gallery — (tw ...) expands to a props list at macro time.
;;
;; Run:
;;   NPL_NATIVE_PATH=build/lib/npl/native ./build/bin/npli --stdlib-root lib \
;;     examples/ui/tw_gallery.scm

(import (scheme base)
        (scheme write)
        (npl ui))

(define (badge label tint)
  `(box ,(append (tw 'px-2 'h-6 'rounded-full 'items-center 'justify-center
                     'font-sm 'font-bold)
                 (list 'bg tint 'color #xFFFFFFFF))
     (text ,(tw 'font-sm 'font-bold) ,label)))

(define (make-tw-gallery-app)
  (let* ((count (make-signal 0))
         (hover (make-signal #f))
         (press
          (lambda (_)
            (signal-set! count (+ (signal-get count) 1))
            'stop)))
    `(box (flex 1 direction column gap 18 padding 26
           bg ,(lambda () (theme-token 'bg)))
       (box ,(append (tw 'flex-row 'items-center 'justify-between)
                     (list 'gap 12))
         (box ,(tw 'flex-col 'gap-1)
           (text ,(tw 'font-xl 'font-bold 'text) "Utility Tokens")
           (text ,(tw 'font-sm 'text-muted)
                 "(tw 'flex-row 'items-center 'gap-2 'px-3 'h-8 …) → static props plist"))
         ,(ui-button "Toggle theme" (lambda (_) (toggle-theme!)) 'secondary))

       (box ,(append (tw 'flex-row 'gap-4 'flex-1) (list 'align 'stretch))
         (box ,(append (tw 'flex-1 'flex-col 'gap-3 'p-4 'bg-elevated
                           'border-default 'rounded-lg 'shadow-sm)
                       (list 'min-height 220.0))
           (text ,(tw 'font-lg 'font-bold 'text) "Layout")
           (text ,(tw 'font-sm 'text-muted)
                 "flex-row · items-center · gap-2 · px-3 · h-8")
           (box ,(tw 'flex-row 'items-center 'gap-2)
             ,(badge "row" (theme-token 'accent))
             ,(badge "center" (theme-token 'success))
             ,(badge "gap-2" (theme-token 'warning)))
           (box ,(append (tw 'mt-2 'p-3 'bg-surface-alt 'rounded-md)
                         (list 'border-width 1.0
                               'border-color (theme-token 'border)))
             (text ,(tw 'font-sm 'text) "Nested padding/border props.")
             (box ,(tw 'flex-row 'gap-2)
               (box ,(tw 'w-full 'h-2 'bg-accent 'rounded-full))
               (box ,(tw 'w-full 'h-2 'bg-accent-subtle 'rounded-full)))))

         (box ,(append (tw 'flex-1 'flex-col 'gap-3 'p-4 'bg-elevated
                           'border-default 'rounded-lg 'shadow-sm)
                       (list 'min-height 220.0))
           (text ,(tw 'font-lg 'font-bold 'text) "Theme colours")
           (text ,(tw 'font-sm 'text-muted)
                 "bg · text · border · rounded-lg · shadow-sm")
           (box ,(tw 'flex-row 'gap-2)
             (box ,(tw 'flex-1 'h-10 'rounded-md 'bg-accent))
             (box ,(tw 'flex-1 'h-10 'rounded-md 'bg-surface-alt))
             (box ,(tw 'flex-1 'h-10 'rounded-md 'bg-danger)))
           (box ,(tw 'flex-row 'gap-2)
             (box ,(tw 'flex-1 'h-10 'rounded-md 'bg-success))
             (box ,(tw 'flex-1 'h-10 'rounded-md 'bg-warning))
             (box ,(tw 'flex-1 'h-10 'rounded-md 'bg-accent-subtle)))
           (text ,(tw 'font-sm 'text-muted)
                 "All values are reactive theme-token lambdas."))

         (box ,(append (tw 'flex-1 'flex-col 'gap-3 'p-4 'bg-elevated
                           'border-default 'rounded-lg 'shadow-sm
                           'cursor-pointer)
                       (list 'min-height 220.0
                             'on-click press
                             'on-hover-change
                             (lambda (h) (signal-set! hover h))))
           (text ,(tw 'font-lg 'font-bold 'text) "Events + state")
           (text ,(tw 'font-sm 'text-muted) "Click this card (props come from tw).")
           (box ,(append (tw 'flex-1 'items-center 'justify-center)
                         (list 'bg (lambda ()
                                     (if (signal-get hover)
                                         #x1E3A2AFF #x121A24FF))
                               'radius 10.0))
             (text ,(tw 'font-xl 'font-bold 'text-on-accent)
                   ,(lambda () (number->string (signal-get count)))))))

       (text ,(tw 'font-sm 'text-muted)
             "tw supports flex, spacing, sizing, colours, borders, radii, shadows, fonts, clip and cursor."))))
(ui-run "NPL UI — tw Gallery" 980 640 make-tw-gallery-app)
