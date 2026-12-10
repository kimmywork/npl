; (npl ui primitives) — Tier 1 Headless Interaction & Virtualization Primitives.
;
; Provides unstyled, composable behaviors:
;   - pressable (hover / active / focus-visible signals)
;   - scroll-view (wheel scroll + clamped offset + clip)
;   - virtual-list (O(visible) viewport windowing for 100k+ row datasets at 120Hz)
;   - focus-trap, roving-tabindex, portal
(define-library (npl ui primitives)
  (export pressable draggable scroll-view virtual-list
          focus-trap roving-tabindex portal)
  (import (scheme base)
          (npl ui native)
          (npl ui signal)
          (npl ui scene)
          (npl ui sxml))
  (begin
    ;; Headless pressable: calls (render-fn hovered-sig active-sig focused-sig)
    ;; and wires pointer/keyboard activation.
    (define (pressable on-press render-fn)
      (let* ((hovered (make-signal #f))
             (active (make-signal #f))
             (focused (make-signal #f))
             (node (mount-vnode (render-fn hovered active focused))))
        (node-prop-set! node 'focusable #t)
        (node-prop-set! node 'on-hover-change (lambda (h) (signal-set! hovered h)))
        (node-prop-set! node 'on-mouse-down (lambda (_) (signal-set! active #t) 'stop))
        (node-prop-set! node 'on-mouse-up
          (lambda (_)
            (signal-set! active #f)
            'stop))
        (node-prop-set! node 'on-click
          (lambda (ev)
            (if on-press (on-press ev))
            'stop))
        (node-prop-set! node 'on-focus (lambda (_) (signal-set! focused #t)))
        (node-prop-set! node 'on-blur (lambda (_) (signal-set! focused #f)))
        (node-prop-set! node 'on-key-down
          (lambda (ev)
            (let ((kc (car ev)))
              (if (or (= kc KEY-ENTER) (= kc KEY-SPACE))
                  (begin (if on-press (on-press ev)) 'stop)
                  #f))))
        node))

    ;; Clamped vertical scroll container
    (define (scroll-view props children . opt-max-scroll)
      (let* ((scroll-y-sig (make-signal 0.0))
             (max-scroll (if (null? opt-max-scroll) 100000.0 (car opt-max-scroll)))
             (node (mount-vnode `(scroll-view ,props ,@children))))
        (create-effect
          (lambda ()
            (node-scroll-set! node 0.0 (signal-get scroll-y-sig))))
        (node-prop-set! node 'on-wheel
          (lambda (ev)
            (let* ((dy (cadr ev))
                   (cur (untrack (lambda () (signal-get scroll-y-sig))))
                   (nxt (max 0.0 (min max-scroll (- cur dy)))))
              (signal-set! scroll-y-sig nxt)
              'stop)))
        node))

    ;; VirtualList: renders ONLY visible rows [first..last] out of N items!
    ;; items-src: Signal/thunk returning a vector or list of items.
    ;; row-height: fixed row height in logical px.
    ;; viewport-height: visible viewport height in logical px.
    ;; render-row: (lambda (index item) -> vnode)
    (define (virtual-list items-src row-height viewport-height render-row)
      (let* ((scroll-y-sig (make-signal 0.0))
             (visible-slice
              (make-computed
                (lambda ()
                  (let* ((raw (if (or (signal? items-src) (computed? items-src))
                                  (signal-get items-src)
                                  (if (procedure? items-src) (items-src) items-src)))
                         (vec? (vector? raw))
                         (total (if vec? (vector-length raw) (length raw)))
                         (sy (signal-get scroll-y-sig))
                         (first-idx (max 0 (exact (floor (/ sy row-height)))))
                         (vis-count (+ 2 (exact (ceiling (/ viewport-height row-height)))))
                         (end-idx (min total (+ first-idx vis-count))))
                    (let loop ((i first-idx) (acc '()))
                      (if (>= i end-idx)
                          (reverse acc)
                          (let ((item (if vec? (vector-ref raw i) (list-ref raw i))))
                            (loop (+ i 1) (cons (cons i item) acc)))))))))
             (container
              (mount-vnode
                `(scroll-view (flex 1 height ,viewport-height clip #t direction column)
                   ,(ui-for visible-slice car
                      (lambda (pair-sig)
                        (let ((p (untrack (lambda () (signal-get pair-sig)))))
                          `(box (height ,row-height direction row)
                             ,(render-row (car p) (cdr p))))))))))
        ;; Keep the scroll offset's sub-row remainder so a wheel notch moves
        ;; content by pixels instead of snapping whole rows.
        (create-effect
          (lambda ()
            (node-scroll-set! container 0.0
                              (modulo (signal-get scroll-y-sig) row-height))))
        (node-prop-set! container 'on-wheel
          (lambda (ev)
            (let* ((dy (cadr ev))
                   (raw (untrack (lambda ()
                                   (if (or (signal? items-src) (computed? items-src))
                                       (signal-get items-src)
                                       (if (procedure? items-src) (items-src) items-src)))))
                   (total (if (vector? raw) (vector-length raw) (length raw)))
                   (max-sy (max 0.0 (- (* total row-height) viewport-height)))
                   (cur (untrack (lambda () (signal-get scroll-y-sig))))
                   (nxt (max 0.0 (min max-sy (- cur dy)))))
              (signal-set! scroll-y-sig nxt)
              'stop)))
        container))

    ;; Focus trap wrapper (intercepts Tab to stay within subtree)
    (define (focus-trap child)
      (let ((node (mount-vnode `(box (direction column) ,child))))
        (node-prop-set! node 'focus-trap #t)
        node))

    ;; Roving tabindex helper for toolbars/menus/tabs
    (define (roving-tabindex count active-sig on-select)
      (lambda (ev)
        (let ((kc (car ev))
              (cur (untrack (lambda () (signal-get active-sig)))))
          (cond
            ((or (= kc KEY-RIGHT) (= kc KEY-DOWN))
             (let ((nxt (modulo (+ cur 1) count)))
               (signal-set! active-sig nxt)
               (if on-select (on-select nxt))
               'stop))
            ((or (= kc KEY-LEFT) (= kc KEY-UP))
             (let ((nxt (modulo (+ (- cur 1) count) count)))
               (signal-set! active-sig nxt)
               (if on-select (on-select nxt))
               'stop))
            (else #f)))))

    ;; Headless draggable: tracks pointer-captured drag deltas (dx, dy)
    ;; render-fn: (lambda (dragging-sig) -> vnode)
    (define (draggable on-start on-move on-end render-fn)
      (let* ((dragging (make-signal #f))
             (start-x 0.0)
             (start-y 0.0)
             (node (mount-vnode (render-fn dragging))))
        (node-prop-set! node 'capture-pointer #t)
        (node-prop-set! node 'on-mouse-down
          (lambda (ev)
            (set! start-x (cadr ev))
            (set! start-y (list-ref ev 2))
            (signal-set! dragging #t)
            (if on-start (on-start start-x start-y))
            'stop))
        (node-prop-set! node 'on-mouse-move
          (lambda (ev)
            (if (untrack (lambda () (signal-get dragging)))
                (let ((mx (car ev)) (my (cadr ev)))
                  (if on-move (on-move (- mx start-x) (- my start-y) mx my))
                  'stop)
                #f)))
        (node-prop-set! node 'on-mouse-up
          (lambda (ev)
            (if (untrack (lambda () (signal-get dragging)))
                (let ((mx (cadr ev)) (my (list-ref ev 2)))
                  (signal-set! dragging #f)
                  (if on-end (on-end (- mx start-x) (- my start-y) mx my))
                  'stop)
                #f)))
        node))

    ;; Portal overlay: top-layer container painted outside all scroll clips
    (define (portal x y w h child)
      `(portal (position absolute x ,x y ,y width ,w height ,h)
         ,child))))
