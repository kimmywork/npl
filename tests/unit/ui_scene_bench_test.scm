; Stage-A CPU budget check: 1000 retained nodes + 20 spring channels.
; The GPU submit is intentionally excluded so the threshold covers the work
; the C scene owns (tick + layout + display-list generation).
(import (scheme base)
        (scheme write)
        (scheme time)
        (npl ui)
        (npl ui scene)
        (npl ui draw)
        (npl ui native))

(define (make-kids n)
  (let loop ((i 0) (acc '()))
    (if (= i n)
        (reverse acc)
        (loop (+ i 1)
              (cons `(box (width 20 height 20 bg #x3B82F6FF)) acc)))))

(define root
  (mount-vnode
    (append (list 'box '(direction row wrap gap 2 width 1000 height 800))
            (make-kids 1000))))
(define sr (make-scene-root root))
(define dl (make-draw-list (* 1024 1024)))
(scene-layout! sr 1000.0 800.0)
(scene-paint! sr dl 0.04 0.04 0.06)

(let loop ((i 0) (kids (node-children root)))
  (if (and (< i 20) (pair? kids))
      (begin
        (node-animate-spring! (car kids) ANIM-TY 40.0 380.0 28.0)
        (loop (+ i 1) (cdr kids)))))

(define start (current-jiffy))
(let loop ((i 0))
  (if (< i 100)
      (begin
        (ui-scene-tick (/ 1.0 120.0))
        (ui-text-begin-frame)
        (scene-layout! sr 1000.0 800.0)
        (scene-paint! sr dl 0.04 0.04 0.06)
        (loop (+ i 1)))))
(define elapsed (- (current-jiffy) start))
(define avg-ms (/ (* 1000.0 elapsed) (jiffies-per-second) 100.0))
(display "scene bench avg ms/frame: ") (display avg-ms) (newline)
(if (> avg-ms 3.0)
    (error "ui_scene_bench_test: frame budget exceeded" avg-ms))
(display "ALL UI SCENE BENCH TESTS PASSED")
(newline)
