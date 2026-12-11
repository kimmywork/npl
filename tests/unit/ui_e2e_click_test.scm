; End-to-end interaction: synthesize a real pointer click through the scene
; hit-test/bubble path and assert the label text and signal update.
(import (scheme base)
        (scheme write)
        (npl ui)
        (npl ui scene)
        (npl ui native) (npl ui async))

(define failures 0)
(define (check name cond)
  (if cond
      (begin (display "PASS: ") (display name) (newline))
      (begin
        (set! failures (+ failures 1))
        (display "FAIL: ") (display name) (newline))))

(define count (make-signal 0))
(define label-sig (make-signal "Clicked 0 times"))
(define label-node
  (mount-vnode
    `(text (font-size 14.0 color #xFFFFFFFF) ,label-sig)))
(define button
  (ui-button "Click me"
             (lambda (_)
               (signal-update! count (lambda (n) (+ n 1)))
               (signal-set! label-sig
                            (string-append "Clicked "
                                           (number->string (signal-get count))
                                           " times")))))
(define root
  (mount-vnode
    `(box (width 260 height 120 direction column gap 10 padding 16
           bg #x101820FF)
       ,label-node
       ,button)))
(define sr (make-scene-root root))
(ui-drain-main-queue!)
(scene-layout! sr 260 120)

(define (find-clickable node)
  (if (procedure? (node-prop-ref node 'on-click #f))
      node
      (let loop ((cs (node-children node)))
        (if (null? cs)
            #f
            (or (find-clickable (car cs)) (loop (cdr cs)))))))

(define target (find-clickable root))
(check "scene contains a clickable node" (if target #t #f))
(check "button has a positive hit area"
       (and target
            (> (node-rect-w target) 0.0)
            (> (node-rect-h target) 0.0)))

(if target
    (let ((cx (+ (node-rect-x target) (/ (node-rect-w target) 2.0)))
          (cy (+ (node-rect-y target) (/ (node-rect-h target) 2.0))))
      (check "hit-test resolves a node in the button subtree"
             (if (scene-hit-test sr cx cy) #t #f))
      (scene-dispatch-mouse! sr EVT-MOUSE-DOWN 0 cx cy 0)
      (scene-dispatch-mouse! sr EVT-MOUSE-UP 0 cx cy 0)
      (ui-drain-main-queue!)
      (check "click increments the signal" (= (signal-get count) 1))
      (check "click updates the label text"
             (string=? (node-prop-ref label-node 'text "")
                       "Clicked 1 times"))))

; A second click must go through the same path.
(if target
    (let ((cx (+ (node-rect-x target) (/ (node-rect-w target) 2.0)))
          (cy (+ (node-rect-y target) (/ (node-rect-h target) 2.0))))
      (scene-dispatch-mouse! sr EVT-MOUSE-DOWN 0 cx cy 0)
      (scene-dispatch-mouse! sr EVT-MOUSE-UP 0 cx cy 0)
      (ui-drain-main-queue!)
      (check "second click increments again" (= (signal-get count) 2))
      (check "second click updates the label"
             (string=? (node-prop-ref label-node 'text "")
                       "Clicked 2 times"))))

(if (> failures 0)
    (error "ui_e2e_click_test failed" failures))
(display "ALL UI E2E CLICK TESTS PASSED")
(newline)
