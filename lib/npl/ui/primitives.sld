; (npl ui primitives) — Tier 1 Headless Interaction & Virtualization Primitives.
;
; Provides unstyled, composable behaviors:
;   - pressable (hover / active / focus-visible signals)
;   - scroll-view (wheel scroll + clamped offset + clip)
;   - virtual-list (O(visible) viewport windowing for 100k+ row datasets at 120Hz)
;   - focus-trap, roving-tabindex, portal
(define-library (npl ui primitives)
  (export pressable draggable scroll-view virtual-list virtual-list-lazy
          focus-trap roving-tabindex portal)
  (import (scheme base)
          (npl ui native)
          (npl ui signal)
          (npl ui scene)
          (npl ui sxml)
          (npl ui draw))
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
        (node-prop-set! node 'cursor 'pointer)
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
        ;; Visible scrollbar: track + proportional thumb, drawn on the scroll
        ;; node so it stays fixed while the children move.
        (node-prop-set! node 'on-paint
          (lambda (dl x y w h)
            (if (and (> max-scroll 0.0) (> h 0.0))
                (let* ((sy (untrack (lambda () (signal-get scroll-y-sig))))
                       (content-h (+ h max-scroll))
                       (thumb-h (max 28.0 (* h (/ h content-h))))
                       (travel (- h thumb-h))
                       (ratio (if (> max-scroll 0.0)
                                  (min 1.0 (/ sy max-scroll)) 0.0))
                       (tx (- (+ x w) 6.0)))
                  (draw-quad! dl tx y 4.0 h #xFFFFFF1A 2.0)
                  (draw-quad! dl tx (+ y (* travel ratio)) 4.0 thumb-h
                              #xFFFFFF66 2.0)))))
        (create-effect
          (lambda ()
            (node-prop-set! node 'scroll-rev (signal-get scroll-y-sig))))
        node))

    ;; Shared viewport: lazy slice + sub-row offset + clamp/reset.
    (define (make-virtual-viewport slice row-height viewport-height render-row
                                   key-fn scroll-y-sig total-fn reset-sig)
      (let ((container
             (mount-vnode
               `(scroll-view (flex 1 height ,viewport-height clip #t
                               direction column)
                  ,(ui-for slice
                     (lambda (pair) (key-fn (cdr pair)))
                     (lambda (pair-sig)
                       (let ((row (mount-vnode
                                    `(box (height ,row-height direction row)))))
                         ;; Row content is bound to the item signal: filtering
                         ;; or key reuse refreshes the row without scrolling.
                         (create-effect
                           (lambda ()
                             (let ((p (signal-get pair-sig)))
                               (node-replace-children!
                                 row
                                 (list (mount-vnode
                                         (render-row (car p) (cdr p))))))))
                         row)))))))
        ;; Clamp when a filter shrinks the data set.
        (create-effect
          (lambda ()
            (let ((max-sy (max 0.0
                               (- (* (total-fn) row-height)
                                  viewport-height)))
                  (sy (signal-get scroll-y-sig)))
              (if (> sy max-sy) (signal-set! scroll-y-sig max-sy)))))
        (if reset-sig
            (create-effect
              (lambda ()
                (signal-get reset-sig)
                (signal-set! scroll-y-sig 0.0))))
        ;; Sub-row remainder keeps wheel scrolling smooth instead of snapping.
        (create-effect
          (lambda ()
            (node-scroll-set! container 0.0
                              (modulo (signal-get scroll-y-sig) row-height))))
        (node-prop-set! container 'on-wheel
          (lambda (ev)
            (let* ((dy (cadr ev))
                   (max-sy (max 0.0
                                (- (* (total-fn) row-height) viewport-height)))
                   (cur (untrack (lambda () (signal-get scroll-y-sig))))
                   (nxt (max 0.0 (min max-sy (- cur dy)))))
              (signal-set! scroll-y-sig nxt)
              'stop)))
        container))

    (define (item-source-total src)
      (let ((raw (read-reactive src)))
        (if (vector? raw) (vector-length raw) (length raw))))

    ;; VirtualList over a vector/list/signal/thunk.  key-fn maps an item to a
    ;; stable key; the default item value also remounts rows whose content
    ;; changed.  reset-sig (optional) forces scroll to the top on change.
    (define (virtual-list items-src row-height viewport-height render-row
                          . opt)
      (let* ((key-fn (if (pair? opt) (car opt) (lambda (item) item)))
             (reset-sig (if (and (pair? opt) (pair? (cdr opt)))
                            (cadr opt) #f))
             (scroll-y-sig (make-signal 0.0))
             (total-fn (lambda () (item-source-total items-src)))
             (visible-slice
              (make-computed
                (lambda ()
                  (let* ((raw (read-reactive items-src))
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
                            (loop (+ i 1) (cons (cons i item) acc))))))))))
        (make-virtual-viewport visible-slice row-height viewport-height
                               render-row key-fn scroll-y-sig total-fn reset-sig)))

    ;; Lazy 100k+ variant: item-at-fn is called only for visible indices.
    (define (virtual-list-lazy count-src item-at-fn row-height viewport-height
                               render-row . opt)
      (let* ((key-fn (if (pair? opt) (car opt) (lambda (item) item)))
             (reset-sig (if (and (pair? opt) (pair? (cdr opt)))
                            (cadr opt) #f))
             (scroll-y-sig (make-signal 0.0))
             (total-fn
              (lambda ()
                (if (or (signal? count-src) (computed? count-src))
                    (signal-get count-src)
                    count-src)))
             (visible-slice
              (make-computed
                (lambda ()
                  (let* ((total (total-fn))
                         (sy (signal-get scroll-y-sig))
                         (first-idx (max 0 (exact (floor (/ sy row-height)))))
                         (vis-count (+ 2 (exact (ceiling (/ viewport-height row-height)))))
                         (end-idx (min total (+ first-idx vis-count))))
                    (let loop ((i first-idx) (acc '()))
                      (if (>= i end-idx)
                          (reverse acc)
                          (loop (+ i 1)
                                (cons (cons i (item-at-fn i)) acc)))))))))
        (make-virtual-viewport visible-slice row-height viewport-height
                               render-row key-fn scroll-y-sig total-fn reset-sig)))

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
