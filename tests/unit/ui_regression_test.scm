; UI regression tests for the Stage-0 fixes:
;   - focusable ancestor hit-test + IME commit
;   - clipped hit-test pruning
;   - UTF-8 window titles
;   - virtual-list sub-row scroll offset
;   - idle frames do not submit
;   - half-leading text centering
(import (scheme base)
        (scheme write)
        (npl ui)
        (npl ui native)
        (npl ui scene)
        (npl ui text-edit)
        (npl ui async)
        (npl thread virtual))

(define failures 0)
(define (check name cond)
  (if cond
      (begin (display "PASS: ") (display name) (newline))
      (begin
        (set! failures (+ failures 1))
        (display "FAIL: ") (display name) (newline))))

(define (check-close? name got want tolerance)
  (check name (<= (abs (- got want)) tolerance)))

;; 1. Clicking the text child of a text input focuses the focusable ancestor,
;;    then an IME commit reaches the text buffer.
(create-root
  (lambda (dispose)
    (let* ((tb (make-text-buffer ""))
           (input (ui-text-input tb "type here"))
           (container (mount-vnode '(box (width 240 height 80))))
           (sr (make-scene-root container)))
      (node-append-child! container input)
      (scene-layout! sr 240.0 80.0)
      (let ((mx (+ (node-rect-x input) 8.0))
            (my (+ (node-rect-y input) 8.0)))
        (scene-dispatch-mouse! sr EVT-MOUSE-DOWN 1 mx my 0)
        (check "click focuses focusable ancestor"
               (eq? (scene-root-focused sr) input))
        (scene-dispatch-ime! sr EVT-IME-COMMIT "你好" 0)
        (check "IME commit reaches text buffer"
               (string=? (text-buffer-text tb) "你好"))
        (scene-dispatch-key! sr EVT-KEY-DOWN 65 0 MOD-SUPER)
        (check "Cmd+A select-all reaches the text buffer"
               (string=? (text-buffer-selected-text tb) "你好")))
      (dispose))))

;; 2. A child painted outside a clipped parent must not receive clicks.
(create-root
  (lambda (dispose)
    (let* ((outer (mount-vnode '(box (width 100 height 40 clip #t))))
           (inner (mount-vnode '(box (width 100 height 100))))
           (sr (make-scene-root outer))
           (clicked #f))
      (node-append-child! outer inner)
      (node-prop-set! inner 'on-click (lambda (ev) (set! clicked #t)))
      (scene-layout! sr 200.0 200.0)
      (scene-dispatch-mouse! sr EVT-MOUSE-DOWN 1 10.0 80.0 0)
      (scene-dispatch-mouse! sr EVT-MOUSE-UP 1 10.0 80.0 0)
      (check "clipped-out child does not click" (not clicked))
      (scene-dispatch-mouse! sr EVT-MOUSE-DOWN 1 10.0 10.0 0)
      (scene-dispatch-mouse! sr EVT-MOUSE-UP 1 10.0 10.0 0)
      (check "visible child still clicks" clicked)
      (dispose))))

;; 2b. Overlapping portals hit-test topmost-first (paint order is reversed).
(create-root
  (lambda (dispose)
    (let* ((root (mount-vnode '(box (width 100 height 100))))
           (p1 (mount-vnode '(portal (position absolute x 0 y 0
                                     width 50 height 50))))
           (p2 (mount-vnode '(portal (position absolute x 10 y 10
                                     width 50 height 50))))
           (sr (make-scene-root root)))
      (node-append-child! root p1)
      (node-append-child! root p2)
      (scene-layout! sr 100.0 100.0)
      (check "topmost portal wins hit-test" (eq? (scene-hit-test sr 20.0 20.0) p2))
      (check "lower portal hit outside topmost"
             (eq? (scene-hit-test sr 2.0 2.0) p1))
      (dispose))))

;; 3. Non-ASCII titles survive the NplString -> UTF-8 conversion.
(let ((h (ui-window-create "NPL Studio — 中文 Title" 120 80)))
  (check "window created for title test" (> h 0))
  (check "UTF-8 title round-trips"
         (string=? (ui-window-title h) "NPL Studio — 中文 Title"))
  (check "title test window destroyed" (= (ui-window-destroy h) 0)))

;; 4. Virtual-list keeps the sub-row remainder as pixel scroll offset.
(create-root
  (lambda (dispose)
    (let* ((items (vector 'a 'b 'c 'd 'e 'f 'g 'h))
           (vl (virtual-list (lambda () items) 20.0 60.0
                             (lambda (i item)
                               `(text (font-size 12.0) ,(number->string i)))))
           (sr (make-scene-root vl)))
      (scene-layout! sr 200.0 60.0)
      (scene-dispatch-wheel! sr 10.0 10.0 0.0 -5.0 0)
      (check-close? "scroll offset 5px" (node-scroll-y vl) 5.0 0.01)
      (scene-dispatch-wheel! sr 10.0 10.0 0.0 -5.0 0)
      (check-close? "scroll offset 10px" (node-scroll-y vl) 10.0 0.01)
      (scene-dispatch-wheel! sr 10.0 10.0 0.0 -5.0 0)
      (check-close? "scroll offset 15px" (node-scroll-y vl) 15.0 0.01)
      (dispose))))

;; 5. Idle headless frames do not submit; the initial dirty frame does.
(let ((app (lambda ()
             `(box (width 100 height 50)
                (text (font-size 14.0) "idle")))))
  (check "one tick submits the initial frame"
         (= (ui-run-headless-ticks 120 80 app 1) 1))
  (check "20 idle ticks submit no extra frames"
         (= (ui-run-headless-ticks 120 80 app 20) 1)))

;; 6. Half-leading centers a single glyph in a fixed-height control.
(let* ((rgba
        (ui-run-headless-frame
          120 40
          (lambda ()
            `(box (width 120 height 40 bg #x000000FF
                   direction column justify center align center)
               (text (font-size 16.0 weight 500 color #xFFFFFFFF) "H")))))
       (extent
        (let loop ((y 0) (first #f) (last #f))
          (if (< y 40)
              (let ((found
                     (let loop2 ((x 0) (hit #f))
                       (if (< x 120)
                           (let* ((p (* (+ (* y 120) x) 4))
                                  (sum (+ (bytevector-u8-ref rgba p)
                                          (bytevector-u8-ref rgba (+ p 1))
                                          (bytevector-u8-ref rgba (+ p 2)))))
                             (loop2 (+ x 1) (or hit (> sum 120))))
                           hit))))
                (loop (+ y 1)
                      (if (and found (not first)) y first)
                      (if found y last)))
              (cons first last)))))
  (check "glyph pixels found" (and (car extent) (cdr extent)))
  (if (and (car extent) (cdr extent))
      (let ((top (car extent))
            (bottom (- 39 (cdr extent))))
        ;; Font ink boxes differ slightly between CoreText and FreeType; the
        ;; pre-fix drift was 4-5px, so allow one pixel of font rounding.
        (check-close? "text vertically centered" top bottom 2))))

;; 7. CJK glyphs actually rasterize (no all-empty fallback).
(let* ((rgba
        (ui-run-headless-frame
          160 60
          (lambda ()
            `(box (width 160 height 60 bg #x000000FF
                   direction column justify center align center)
               (text (font-size 18.0 color #xFFFFFFFF) "你好 NPL")))))
       (lit
        (let loop ((i 0) (n 0))
          (if (< i (bytevector-length rgba))
              (loop (+ i 4)
                    (if (> (bytevector-u8-ref rgba i) 40) (+ n 1) n))
              n))))
  (check "CJK text rasterizes visible glyphs" (> lit 100)))

;; 7b. Nested input click uses absolute layout coordinates, not rect sums.
(create-root
  (lambda (dispose)
    (let* ((tb (make-text-buffer "abcdef"))
           (input (ui-text-input tb ""))
           (root (mount-vnode
                   `(box (width 400 height 200)
                      (box (padding 50) ,input))))
           (sr (make-scene-root root)))
      (scene-layout! sr 400.0 200.0)
      (let-values (((ax ay) (node-absolute-xy input)))
        (check "nested input absolute origin" (and (> ax 40.0) (> ay 40.0)))
        (scene-dispatch-mouse! sr EVT-MOUSE-DOWN 1
                               (+ ax 40.0) (+ ay 18.0) 0)
        (check "click moves caret off the end"
               (< (text-buffer-cursor tb) 6)))
      (dispose))))

;; 7c. ui-spawn-async must actually start the virtual thread.
(let ((result #f))
  (let ((vt (ui-spawn-async (lambda () 42)
                            (lambda (v) (set! result v)))))
    (virtual-thread-join! vt))
  (ui-drain-main-queue!)
  (check "ui-spawn-async starts work" (= result 42)))

;; 8. C scene only re-measures the changed text node and springs converge.
(create-root
  (lambda (dispose)
    (let* ((a (mount-vnode '(text (font-size 12.0) "aaa")))
           (b (mount-vnode '(text (font-size 12.0) "bbb")))
           (c (mount-vnode '(text (font-size 12.0) "ccc")))
           (root (mount-vnode '(box (width 300 height 100))))
           (sr #f))
      (node-append-child! root a)
      (node-append-child! root b)
      (node-append-child! root c)
      (set! sr (make-scene-root root))
      (scene-layout! sr 300.0 100.0)
      (let ((before (ui-scene-text-measure-count)))
        (node-prop-set! b 'text "bbb-updated")
        (scene-layout! sr 300.0 100.0)
        (check "only changed text node re-measured"
               (= (- (ui-scene-text-measure-count) before) 1)))
      (node-animate-spring! a ANIM-TX 50.0 380.0 28.0)
      (check "spring starts active" (> (ui-scene-active-anims) 0))
      (let loop ((i 0))
        (if (< i 120)
            (begin
              (ui-scene-tick (/ 1.0 120.0))
              (scene-layout! sr 300.0 100.0)
              (loop (+ i 1)))))
      (scene-sync-transforms! sr)
      (check "spring reaches target"
             (< (abs (- (node-translate-x a) 50.0)) 1.0))
      (check "spring stops when converged" (= (ui-scene-active-anims) 0))
      (dispose))))

(if (> failures 0)
    (error "ui_regression_test failed" failures))
(display "ALL UI REGRESSION TESTS PASSED")
(newline)
