; Prompt C acceptance: OKLCH seed themes, (tw ...) macros and (canvas ...).
(import (scheme base)
        (scheme eval)
        (scheme repl)
        (scheme write)
        (npl ui)
        (npl ui scene)
        (npl ui canvas))

(define failures 0)
(define (check name cond)
  (if cond
      (begin (display "PASS: ") (display name) (newline))
      (begin
        (set! failures (+ failures 1))
        (display "FAIL: ") (display name) (newline))))

(define (px rgba w x y)
  (let ((p (* (+ (* y w) x) 4)))
    (list (bytevector-u8-ref rgba p)
          (bytevector-u8-ref rgba (+ p 1))
          (bytevector-u8-ref rgba (+ p 2))
          (bytevector-u8-ref rgba (+ p 3)))))

;; ---- 1. OKLCH seed themes satisfy WCAG AA -------------------------
(define seeds (list #xEAB308FF #x1D4ED8FF #x10B981FF))
(for-each
  (lambda (seed)
    (for-each
      (lambda (mode)
        (let ((th (make-theme-from-seed 'mode mode 'accent seed)))
          (let ((a (cdr (assq 'accent th)))
                (fg (cdr (assq 'accent-text th)))
                (text (cdr (assq 'text th)))
                (bg (cdr (assq 'bg th))))
            (check (string-append (symbol->string mode) " accent-fg contrast")
                   (>= (theme-contrast a fg) 4.5))
            (check (string-append (symbol->string mode) " text/bg contrast")
                   (>= (theme-contrast text bg) 4.5))
            (check (string-append (symbol->string mode) " surfaces are distinct")
                   (not (= (cdr (assq 'surface th))
                           (cdr (assq 'surface-hover th))))))))
      '(dark light)))
  seeds)

(check "theme derivation API resolves"
       (and (procedure? make-theme-from-seed)
            (procedure? extend-theme)
            (procedure? theme-contrast)))
(check "window-size-signal is a signal" (signal? window-size-signal))

;; extend-theme and with-theme scoping
(define base (make-theme-from-seed 'mode 'dark 'accent #x3B82F6FF))
(check "extend-theme returns a theme"
       (pair? (extend-theme base 'accent #x102030FF)))
(let ((extended (extend-theme base 'accent #x112233FF 'radius-md 20.0)))
  (check "extend-theme overrides accent"
         (= (with-theme extended (lambda () (theme-token 'accent))) #x112233FF))
  (check "extend-theme overrides radius"
         (= (with-theme extended (lambda () (theme-token 'radius-md))) 20.0))
  (check "base theme is unchanged" (= (theme-token 'accent) #x3B82F6FF)))
(check "with-theme restores outer theme"
       (= (theme-token 'accent) #x3B82F6FF))

(check "tw-token resolves" (procedure? tw-token))

;; ---- 2. (tw ...) expands to static + reactive props -----------------
(define tw-props
  (tw 'flex-row 'items-center 'gap-2 'px-3 'h-8 'bg-elevated
      'border-default 'rounded-md 'shadow-sm 'font-bold))
(check "tw direction" (eq? (cadr (memq 'direction tw-props)) 'row))
(check "tw align" (eq? (cadr (memq 'align tw-props)) 'center))
(check "tw gap uses 4px scale" (= (cadr (memq 'gap tw-props)) 8))
(check "tw px padding" (equal? (cadr (memq 'padding tw-props)) (list 0 12)))
(check "tw height" (= (cadr (memq 'height tw-props)) 32))
(check "tw border width" (= (cadr (memq 'border-width tw-props)) 1.0))
(check "tw shadow blur" (= (cadr (memq 'shadow-blur tw-props)) 8.0))
(check "tw weight" (= (cadr (memq 'weight tw-props)) 700))
(check "tw theme colour is reactive"
       (procedure? (cadr (memq 'bg tw-props))))
(check "tw radius is reactive"
       (procedure? (cadr (memq 'radius tw-props))))
(check "tw unknown token raises at expansion"
       (eq? (guard (e (else 'caught))
                  (eval '(tw 'not-a-token) (interaction-environment)))
            'caught))

;; tw in a real vnode: bg-accent paints the theme accent.
(let* ((rgba (ui-run-headless-frame
               120 80
               (lambda ()
                 `(box (flex 1 width 120 height 80 bg #x000000FF)
                    (box ,(tw 'w-full 'h-8 'bg-accent))))))
       (c (px rgba 120 60 10)))
  (check "tw vnode renders the accent background"
         (and (> (car c) 20) (> (list-ref c 2) 180))))

(check "canvas painter API resolves"
       (and (procedure? canvas)
            (procedure? painter?)
            (procedure? painter-quad!)
            (procedure? painter-circle!)
            (procedure? painter-line!)
            (procedure? painter-icon!)
            (procedure? painter-path!)
            (procedure? painter-text!)
            (procedure? painter-shader!)
            (procedure? painter-clip!)
            (procedure? painter-pop-clip!)
            (procedure? painter-save!)
            (procedure? painter-restore!)
            (procedure? painter-translate!)
            (procedure? painter-scale!)
            (procedure? painter-opacity!)))

;; ---- 3. (canvas ...) paints and reports local pointer coordinates ----
(define canvas-node #f)
(define click-x -1.0)
(define click-y -1.0)

(let* ((rgba (ui-run-headless-frame
               240 180
               (lambda ()
                 `(box (flex 1 width 240 height 180 bg #x101820FF)
                    (box (position absolute x 40.0 y 20.0)
                      ,(canvas 140 100
                         (lambda (p w h)
                           (painter-quad! p 10 10 60 40 #xFF3B6BFF 8.0)
                           (painter-circle! p 40 70 18 #x22D3EEFF)
                           (painter-line! p 0 95 140 95 3.0 #xFFFFFFFF)
                           (painter-save! p)
                           (painter-translate! p 20 0)
                           (painter-opacity! p 0.5)
                           (painter-quad! p 0 0 20 20 #xFFFFFFFF)
                           (painter-restore! p)
                           (painter-icon! p 110 8 24 24 #xFFFFFFFF 5 2.0))
                         'on-pointer-down
                         (lambda (x y b)
                           (set! click-x x)
                           (set! click-y y))))))))
       (quad (px rgba 240 60 40))
       (circle (px rgba 240 82 90))
       (line (px rgba 240 110 115))
       (translated (px rgba 240 72 28)))
  (check "canvas draws a quad"
         (and (> (car quad) 180) (< (list-ref quad 1) 120)))
  (check "canvas draws a circle"
         (and (> (list-ref circle 1) 150) (> (list-ref circle 2) 150)))
  (check "canvas draws a line" (> (car line) 200))
  (check "canvas translate/opacity state" (> (car translated) 60)))

;; Build a canvas at (40,20) and dispatch a click; coordinates are local.
(ui-run-headless-frame
  240 180
  (lambda ()
    (set! click-x -1.0)
    (set! click-y -1.0)
    (set! canvas-node
      (canvas 140 100
        (lambda (p w h) (painter-quad! p 0 0 10 10 #xFFFFFFFF))
        'on-pointer-down
        (lambda (x y b) (set! click-x x) (set! click-y y))
        'cursor 'pointer))
    `(box (flex 1 width 240 height 180 bg #x101820FF)
       (box (position absolute x 40.0 y 20.0) ,canvas-node))))
(check "canvas exposes pointer-down handler"
       (procedure? (node-prop-ref canvas-node 'on-mouse-down #f)))
((node-prop-ref canvas-node 'on-mouse-down #f) (list 1 60.0 50.0 0))
(check "canvas local click coordinates"
       (and (= click-x 20.0) (= click-y 30.0)))

(if (> failures 0)
    (error "ui_theme_tw_canvas_test failed" failures))
(display "ALL THEME / TW / CANVAS TESTS PASSED")
(newline)
