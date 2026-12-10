; E1 acceptance: live-resize callback + virtual-list filter/lazy behavior.
(import (scheme base)
        (scheme write)
        (npl ui)
        (npl ui native)
        (npl ui scene)
        (npl ui draw))

(define failures 0)
(define (check name cond)
  (if cond
      (begin (display "PASS: ") (display name) (newline))
      (begin
        (set! failures (+ failures 1))
        (display "FAIL: ") (display name) (newline))))

(define (collect-text node acc)
  (let ((acc (if (eq? (node-kind node) 'text)
                 (cons (node-prop-ref node 'text "") acc)
                 acc)))
    (let loop ((cs (node-children node)) (a acc))
      (if (null? cs)
          a
          (loop (cdr cs) (collect-text (car cs) a))))))

;; 1. The production live-resize callback resizes and repaints synchronously.
(let* ((root (mount-vnode '(box (width 200 height 100 bg #xFF0000FF))))
       (sr (make-scene-root root))
       (dl (make-draw-list 65536))
       (h (ui-headless-create 200 100)))
  (scene-layout! sr 200.0 100.0)
  (scene-paint! sr dl 0.0 0.0 0.0)
  (check "bind scene for live resize" (= (ui-window-bind-scene h (node-id root)) 0))
  (let loop ((sizes '((220 140) (260 120) (300 180) (240 160)
                      (280 200) (320 240) (360 200) (400 260)
                      (360 220) (300 160))))
    (if (pair? sizes)
        (let* ((w (car (car sizes)))
               (hgt (cadr (car sizes)))
               (rgba (make-bytevector (* w hgt 4) 0)))
          (check (string-append "resize " (number->string w) "x"
                                (number->string hgt))
                 (and (= (ui-scene-simulate-resize w hgt 1.0) 0)
                      (= (ui-headless-readback h rgba) (* w hgt 4))))
          (loop (cdr sizes)))))
  (check "unbind scene" (= (ui-window-unbind-scene h) 0))
  (ui-window-destroy h))

;; 2. Filtering a virtual-list vector immediately updates the visible rows.
(let* ((items (make-signal (vector "A" "B" "C" "D")))
       (vl (virtual-list items 20.0 40.0
                         (lambda (i item) `(text (font-size 12.0) ,item))
                         (lambda (item) item)))
       (sr (make-scene-root vl)))
  (scene-layout! sr 200.0 40.0)
  (let ((texts (reverse (collect-text vl '()))))
    (check "initial rows rendered"
           (and (member "A" texts) (member "B" texts))))
  (signal-set! items (vector "X" "Y"))
  (scene-layout! sr 200.0 40.0)
  (let ((texts (reverse (collect-text vl '()))))
    (check "filtered rows replace old content"
           (and (member "X" texts) (member "Y" texts)
                (not (member "A" texts))))))

;; 3. Lazy source materializes only the viewport window, not 100k items.
(let* ((calls 0)
       (count (make-signal 100000))
       (vl (virtual-list-lazy
             count
             (lambda (i) (set! calls (+ calls 1)) (number->string i))
             20.0 40.0
             (lambda (i item) `(text (font-size 12.0) ,item))
             (lambda (item) item)))
       (sr (make-scene-root vl)))
  (scene-layout! sr 200.0 40.0)
  (check "lazy list materializes visible rows only" (< calls 40)))

(if (> failures 0)
    (error "ui_live_resize_vlist_test failed" failures))
(display "ALL LIVE RESIZE / VLIST TESTS PASSED")
(newline)
