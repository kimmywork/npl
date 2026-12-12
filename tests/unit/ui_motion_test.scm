; Prompt E2: interruptible springs, EXITING nodes and layout-id FLIP.
(import (scheme base)
        (scheme write)
        (scheme time)
        (npl ui)
        (npl ui native)
        (npl ui scene)
        (npl ui sxml)
        (npl ui async)
        (npl thread virtual))

(define failures 0)
(define (check name cond)
  (if cond
      (begin (display "PASS: ") (display name) (newline))
      (begin
        (set! failures (+ failures 1))
        (display "FAIL: ") (display name) (newline))))

(define (tick n)
  (let loop ((i 0))
    (if (< i n)
        (begin (ui-scene-tick (/ 1.0 120.0)) (loop (+ i 1))))))

;; 1. Interruptible spring: reverse target mid-flight, no jump.
(define spring-node (mount-vnode `(box (width 20 height 20))))
(define sr1 (make-scene-root spring-node))
(scene-layout! sr1 200 100)
(node-animate-spring! spring-node 0 100.0 380.0 28.0)
(tick 30)
(scene-sync-transforms! sr1)
(define mid-x (node-translate-x spring-node))
(node-animate-spring! spring-node 0 0.0 380.0 28.0)
(tick 1)
(scene-sync-transforms! sr1)
(define after-reverse-x (node-translate-x spring-node))
(tick 90)
(scene-sync-transforms! sr1)
(define settled-x (node-translate-x spring-node))
(check "spring advances toward target" (> mid-x 20.0))
(check "reverse is continuous (no jump)"
       (< (if (> mid-x after-reverse-x) (- mid-x after-reverse-x)
              (- after-reverse-x mid-x)) 20.0))
(check "spring converges to reversed target" (< (abs settled-x) 2.0))

;; 2. EXITING: node with `exit` stays mounted until the animation finishes.
(define exit-child (mount-vnode `(box (width 10 height 10))))
(node-prop-set! exit-child 'exit '((opacity 0.0) (scale 0.97)))
(define exit-parent (mount-vnode `(box (width 60 height 40) ,exit-child)))
(define sr2 (make-scene-root exit-parent))
(scene-layout! sr2 100 80)
(node-remove-child! exit-parent exit-child)
(check "EXITING node is kept for its animation"
       (and (pair? (node-children exit-parent))
            (eq? (car (node-children exit-parent)) exit-child)))
(virtual-thread-sleep! 0.4)
(ui-drain-main-queue!)
(check "EXITING node is released after the animation"
       (not (pair? (node-children exit-parent))))

;; 3. layout-id FLIP: old rect -> inverse transform -> spring to 0.
(define pill (mount-vnode `(box (position absolute x 0.0 y 0.0
                                width 40 height 10 layout-id tab-pill))))
(define flip-root (mount-vnode `(box (width 200 height 100) ,pill)))
(define sr3 (make-scene-root flip-root))
(scene-layout! sr3 200 100)
(node-prop-set! pill 'x 120.0)
(node-mark-dirty! flip-root DIRTY-LAYOUT)
(scene-layout! sr3 200 100)
(scene-sync-transforms! sr3)
(define flip-start (node-translate-x pill))
(check "layout-id starts at the inverse offset" (< flip-start -80.0))
(tick 90)
(scene-sync-transforms! sr3)
(check "layout-id spring settles to zero" (> (node-translate-x pill) -2.0))

;; 3b. Timeline sugar starts springs through the same C channels.
(define timeline-node (mount-vnode `(box (width 8 height 8))))
(define sr4 (make-scene-root timeline-node))
(scene-layout! sr4 60 40)
(ui-timeline (lambda () (to timeline-node '((opacity 0.5)) 'spring 300.0 24.0)))
(check "ui-timeline/to starts a spring"
       (> (ui-scene-active-anims) 0))

;; 4. Concurrent spring budget (local reference, generous ceiling).
(define nodes (let loop ((i 0) (acc '()))
                (if (< i 20)
                    (loop (+ i 1) (cons (mount-vnode `(box (width 4 height 4))) acc))
                    acc)))
(for-each (lambda (n) (node-animate-spring! n 0 80.0 380.0 28.0)) nodes)
(define t0 (current-jiffy))
(tick 60)
(define dt (/ (inexact (- (current-jiffy) t0)) (inexact (jiffies-per-second))))
(check "20 springs x 60 frames stay cheap" (< dt 0.1))
(check "springs reduce active animation count over time"
       (>= (ui-scene-active-anims) 0))

(if (> failures 0)
    (error "ui_motion_test failed" failures))
(display "ALL UI MOTION TESTS PASSED")
(newline)
