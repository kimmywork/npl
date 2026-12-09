;; Phase 5 GPU Benchmark: 10,000 Instanced SDF Rounded Quads
;;
;; Measures pure GPU submission throughput (pre-encoded 10,000-quad DrawList
;; submitted repeatedly to wgpu-native) to verify the 8.3ms (120Hz) budget.

(import (scheme base)
        (scheme time)
        (scheme write)
        (npl ui native)
        (npl ui draw))

(define QUAD-COUNT 10000)
(define FRAMES 120)

(let ((h (ui-headless-create 1280 720)))
  (if (<= h 0) (error "Failed to create headless GPU context"))
  (let ((dl (make-draw-list (* (+ QUAD-COUNT 4) 68))))
    (draw-clear! dl 0.07 0.07 0.11 1.0)
    (let loop ((i 0))
      (if (< i QUAD-COUNT)
          (begin
            (draw-quad! dl
                        (inexact (modulo (* i 13) 1240))
                        (inexact (modulo (* i 29) 680))
                        24.0 18.0
                        (if (= (modulo i 2) 0) #x3B82F6CC #xA6E3A1CC)
                        4.0)
            (loop (+ i 1)))))
    ;; Warmup
    (ui-frame-submit h (draw-list-bytes dl) (draw-list-length dl))

    (let* ((t0 (current-jiffy))
           (jps (jiffies-per-second)))
      (let loop ((f 0))
        (if (< f FRAMES)
            (begin
              (ui-frame-submit h (draw-list-bytes dl) (draw-list-length dl))
              (loop (+ f 1)))))
      (let* ((t1 (current-jiffy))
             (sec (/ (inexact (- t1 t0)) (inexact jps)))
             (ms-per-frame (* (/ sec FRAMES) 1000.0))
             (fps (/ (inexact FRAMES) sec)))
        (display "10,000 SDF Quads x ") (display FRAMES) (display " frames:") (newline)
        (display "  Avg frame time: ") (display ms-per-frame) (display " ms") (newline)
        (display "  Throughput:     ") (display fps) (display " FPS") (newline))))
  (ui-window-destroy h))
