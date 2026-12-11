;; Vector playground — Lucide icon set + 2D path fills/strokes on a canvas.
;;
;; The highlighted icon changes over time, the five-point star pulses and the
;; cubic stroke animates its control points.
;;
;; Run:
;;   NPL_NATIVE_PATH=build/lib/npl/native ./build/bin/npli --stdlib-root lib \
;;     examples/ui/vector_playground.scm
;; Headless still:
;;   ... vector_playground.scm --headless-ppm vector.ppm

(import (scheme base)
        (scheme file)
        (scheme inexact)
        (scheme process-context)
        (scheme time)
        (scheme write)
        (npl ui)
        (npl ui scene)
        (npl ui canvas)
        (npl ui path)
        (npl ui async)
        (npl thread virtual))

(define W 960)
(define H 620)

(define (star-path cx cy r)
  (let ((p (make-path))
        (inner (* r 0.4)))
    (path-move-to! p cx (- cy r))
    (let loop ((k 1))
      (if (< k 10)
          (let* ((a (* 3.141592653589793 (/ k 5.0)))
                 (rr (if (= (modulo k 2) 1) inner r))
                 (x (+ cx (* rr (sin a))))
                 (y (- cy (* rr (cos a)))))
            (path-line-to! p x y)
            (loop (+ k 1)))))
    (path-close! p)
    p))

(define (make-vector-playground-app animate?)
  (let* ((t-sig (make-signal 0.0))
         (star (star-path 760.0 170.0 78.0))
         (curve (make-path))
         (paint-fn
          (lambda (p w h)
            (let ((t (signal-get t-sig)))
              (painter-quad! p 0 0 w h #x0B1018FF)
              (painter-quad! p 0 0 w 210 #x111A2AFF)
              (painter-text! p "Vector Playground" 40.0 40.0 28.0 #xFFFFFFFF 500.0)
              (painter-text! p "Lucide 1.89 · 24 icons · path fill + cubic stroke"
                             40.0 78.0 14.0 #x9FB0C8FF 560.0)

              ;; 24 icons, 6 x 4, highlight moves every half second.
              (let loop ((i 0))
                (if (< i 24)
                    (let* ((col (modulo i 6))
                           (row (quotient i 6))
                           (x (+ 48.0 (* col 92.0)))
                           (y (+ 120.0 (* row 88.0)))
                           (hot (= i (modulo (exact (floor (* t 2.0))) 24))))
                      (if hot
                          (painter-quad! p x y 70.0 70.0
                                         (if (> (sin (* t 6.0)) 0.0)
                                             #x1E3A5FFF #x24304AFF)
                                         16.0))
                      (painter-icon! p (+ x 15.0) (+ y 15.0) 40.0 40.0
                                     (if hot #x8EF0C2FF #xFFFFFFFF)
                                     i 2.0)
                      (loop (+ i 1)))))

              ;; Pulsing filled star.
              (painter-save! p)
              (painter-translate! p 760.0 170.0)
              (painter-scale! p (+ 1.0 (* 0.06 (sin (* t 2.0)))))
              (painter-translate! p -760.0 -170.0)
              (painter-path! p star #x22C55EFF 0.0 #t)
              (painter-restore! p)
              (painter-text! p "star fill" 720.0 268.0 12.0 #x9FB0C8FF 160.0)

              ;; Animated cubic stroke.
              (path-reset! curve)
              (path-move-to! curve 640.0 380.0)
              (path-cubic-to! curve
                              (+ 700.0 (* 40.0 (sin (* t 1.3))))
                              (- 300.0 (* 50.0 (cos (* t 1.1))))
                              (+ 820.0 (* 40.0 (cos (* t 0.9))))
                              (+ 430.0 (* 30.0 (sin (* t 1.7))))
                              900.0 380.0)
              (painter-path! p curve #xF59E0BFF 5.0 #f)
              (painter-text! p "cubic stroke" 700.0 450.0 12.0 #x9FB0C8FF 200.0)

              ;; A small path strip: circle, rounded rect and arc.
              (painter-circle! p 380.0 500.0 34.0 #x22D3EEFF)
              (painter-quad! p 470.0 466.0 120.0 68.0 #x7C3AEDFF 16.0)
              (let ((arc (make-path))
                    (a0 (* 3.141592653589793 1.0))
                    (a1 (* 3.141592653589793 2.0)))
                (path-arc! arc 700.0 500.0 40.0 a0 a1)
                (painter-path! p arc #xFF3B6BFF 4.0 #f))
              (painter-text! p "circle · quad · arc" 330.0 560.0
                             12.0 #x9FB0C8FF 400.0))))
         (background
          (canvas W H paint-fn 'clip #t)))

    (if animate?
        (let ((running #t)
              (start-jiffy (current-jiffy)))
          (on-cleanup (lambda () (set! running #f)))
          (ui-spawn-async
            (lambda ()
              (let loop ()
                (if running
                    (begin
                      (virtual-thread-sleep! 0.033)
                      (ui-enqueue-main!
                        (lambda ()
                          ;; Read the clock when the main loop actually runs;
                          ;; queued frames must not replay stale times.
                          (signal-set! t-sig
                            (inexact (/ (- (current-jiffy) start-jiffy)
                                        (jiffies-per-second))))))
                      (loop)))))
            #f)))

    `(box (flex 1 width ,W height ,H bg #x0B1018FF)
       ,background)))

(define (ppm! path w h rgba)
  (let ((port (open-binary-output-file path)))
    (write-bytevector
      (string->utf8 (string-append "P6\n" (number->string w) " "
                                   (number->string h) "\n255\n")) port)
    (let ((rgb (make-bytevector (* w h 3) 0)))
      (let loop ((i 0) (j 0))
        (if (< i (* w h 4))
            (begin
              (bytevector-u8-set! rgb j (bytevector-u8-ref rgba i))
              (bytevector-u8-set! rgb (+ j 1) (bytevector-u8-ref rgba (+ i 1)))
              (bytevector-u8-set! rgb (+ j 2) (bytevector-u8-ref rgba (+ i 2)))
              (loop (+ i 4) (+ j 3)))))
      (write-bytevector rgb port))
    (close-port port)))

(let ((args (command-line)))
  (if (and (pair? (cdr args)) (string=? (cadr args) "--headless-ppm"))
      (let ((out (if (pair? (cddr args)) (list-ref args 2) "vector.ppm")))
        (ppm! out W H
              (ui-run-headless-frame W H
                (lambda () (make-vector-playground-app #f))))
        (display "Wrote headless render to ") (display out) (newline))
      (ui-run "NPL UI — Vector Playground" W H
              (lambda () (make-vector-playground-app #t)))))
