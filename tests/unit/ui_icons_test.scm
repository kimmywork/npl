; Lucide vector icon set: every id renders through the path pipeline.
(import (scheme base)
        (scheme write)
        (npl ui native)
        (npl ui draw))

(define failures 0)
(define (check name cond)
  (if cond
      (begin (display "PASS: ") (display name) (newline))
      (begin
        (set! failures (+ failures 1))
        (display "FAIL: ") (display name) (newline))))

(define (lit-in-cell rgba w x0 y0 x1 y1)
  (let loop ((y y0) (n 0))
    (if (>= y y1)
        n
        (loop (+ y 1)
              (let loop2 ((x x0) (m n))
                (if (>= x x1)
                    m
                    (let ((p (* (+ (* y w) x) 4)))
                      (loop2 (+ x 1)
                             (if (> (bytevector-u8-ref rgba p) 20)
                                 (+ m 1) m)))))))))

(define (render-icons ids)
  (let* ((cols 6)
         (rows (quotient (- (+ (length ids) cols) 1) cols))
         (w (* cols 64))
         (h (* rows 64))
         (dl (make-draw-list 262144))
         (hnd (ui-headless-create w h))
         (rgba (make-bytevector (* w h 4) 0)))
    (draw-clear! dl 0.0 0.0 0.0 1.0)
    (let loop ((rest ids) (i 0))
      (if (pair? rest)
          (let* ((col (modulo i cols))
                 (row (quotient i cols))
                 (x (+ 8 (* col 64)))
                 (y (+ 8 (* row 64))))
            (draw-icon! dl (exact->inexact x) (exact->inexact y)
                        48.0 48.0 #xFFFFFFFF (car rest) 2.0)
            (loop (cdr rest) (+ i 1)))))
    (ui-frame-submit hnd (draw-list-bytes dl) (draw-list-length dl))
    (ui-headless-readback hnd rgba)
    (ui-window-destroy hnd)
    (list w h rgba)))

;; 1. All 24 embedded icons produce visible strokes.
(let* ((ids (let loop ((i 0) (out '()))
              (if (= i 24) (reverse out) (loop (+ i 1) (cons i out)))))
       (shot (render-icons ids))
       (w (car shot))
       (rgba (list-ref shot 2)))
  (check "draw-icon! appends path commands"
         (let ((dl (make-draw-list 65536)))
           (draw-icon! dl 8.0 8.0 32.0 32.0 #xFFFFFFFF 5 2.0)
           (> (draw-list-length dl) 0)))
  (let loop ((i 0))
    (if (< i 24)
        (begin
          (check (string-append "icon " (number->string i) " is visible")
                 (> (lit-in-cell rgba w
                                 (+ 8 (* (modulo i 6) 64))
                                 (+ 8 (* (quotient i 6) 64))
                                 (+ 56 (* (modulo i 6) 64))
                                 (+ 56 (* (quotient i 6) 64)))
                    30))
          (loop (+ i 1))))))

;; 2. Distinct icons have distinct shapes (not duplicated path data).
(let* ((minus (render-icons '(6)))
       (plus (render-icons '(7)))
       (mw (car minus))
       (pw (car plus))
       (minus-lit (lit-in-cell (list-ref minus 2) mw 8 8 56 56))
       (plus-lit (lit-in-cell (list-ref plus 2) pw 8 8 56 56)))
  (check "plus has more ink than minus" (> plus-lit minus-lit)))

;; 3. Up and down chevrons are vertical mirrors, not the same mark.
(let* ((up (render-icons '(2)))
       (down (render-icons '(3)))
       (w (car up))
       (ur (list-ref up 2))
       (dr (list-ref down 2)))
  (check "chevron up apex is at the top"
         (> (lit-in-cell ur w 32 26 33 27) 0))
  (check "chevron up has no ink at the down apex"
         (= (lit-in-cell ur w 32 38 33 39) 0))
  (check "chevron down apex is at the bottom"
         (> (lit-in-cell dr w 32 38 33 39) 0))
  (check "chevron down has no ink at the up apex"
         (= (lit-in-cell dr w 32 26 33 27) 0)))

;; 4. Unknown ids fail fast instead of drawing garbage.
(let ((scratch (make-bytevector (* 4096 16) 0)))
  (check "unknown icon id returns -1"
         (= (ui-icon-emit 999 0 0 24 24 #xFFFFFFFF 2.0 scratch) -1))
  (check "known icon id returns vertices"
         (> (ui-icon-emit 5 0 0 24 24 #xFFFFFFFF 2.0 scratch) 0)))

(if (> failures 0)
    (error "ui_icons_test failed" failures))
(display "ALL UI ICON TESTS PASSED")
(newline)
