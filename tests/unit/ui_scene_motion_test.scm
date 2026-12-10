; C-owned oscillator channels keep running during native live resize.
(import (scheme base)
        (scheme write)
        (npl ui scene)
        (npl ui native))

(define failures 0)
(define (check name cond)
  (if cond
      (begin (display "PASS: ") (display name) (newline))
      (begin
        (set! failures (+ failures 1))
        (display "FAIL: ") (display name) (newline))))

(check "oscillator APIs resolve"
       (and (procedure? node-oscillate!)
            (procedure? node-oscillate-stop!)
            (procedure? ui-scene-oscillate)
            (procedure? ui-scene-oscillate-stop)))

(define n (make-scene-node 'box))
(ui-scene-oscillate (node-id n) 0 0.0 10.0 1.0 0.0)
(check "oscillator counts as an active animation"
       (= (ui-scene-active-anims) 1))
(ui-scene-tick 0.016)
(check "oscillator stays active across ticks"
       (= (ui-scene-active-anims) 1))
(ui-scene-oscillate-stop (node-id n) 0)
(check "stopping the oscillator clears the count"
       (= (ui-scene-active-anims) 0))

(ui-scene-oscillate (node-id n) 1 5.0 2.0 0.5 0.0)
(ui-scene-node-destroy (node-id n))
(check "destroying a node clears its oscillator"
       (= (ui-scene-active-anims) 0))

(if (> failures 0)
    (error "ui_scene_motion_test failed" failures))
(display "ALL UI SCENE MOTION TESTS PASSED")
(newline)
