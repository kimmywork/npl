; (npl ui components) — Tier 2 Desktop Standard Component Library.
;
; Styled with (npl ui theme) tokens and built on Tier 1 primitives + Signals:
;   ui-button, ui-text-input, ui-text-area, ui-checkbox, ui-switch, ui-slider,
;   ui-select, ui-tabs, ui-split-pane, ui-tree-view, ui-data-table,
;   ui-menu, ui-dialog, ui-toast
(define-library (npl ui components)
  (export ui-icon ui-button ui-text-input ui-text-area ui-checkbox ui-switch ui-slider
          ui-select ui-tabs ui-split-pane ui-tree-view ui-data-table
          ui-menu ui-dialog ui-toast glass-panel surface-panel)
  (import (scheme base)
          (npl ui native)
          (npl ui draw)
          (npl ui canvas)
          (npl ui signal)
          (npl ui scene)
          (npl ui sxml)
          (npl ui theme)
          (npl ui text-edit)
          (npl ui async)
          (npl ui primitives))
  (begin
    (define (ui-icon icon-id size color)
      (canvas size size
        (lambda (p w h)
          (let ((id (if (procedure? icon-id) (icon-id) icon-id)))
            (if (not (and (integer? id) (>= id 0) (< id 24)))
                (error "ui-icon: invalid icon id" icon-id id))
            ;; Use the declared size, not the node rect: a dynamically
            ;; remounted icon can paint once before layout assigns w/h.
            (painter-icon! p 0 0 size size
                           (if (procedure? color) (color) color)
                           id 2.0)))))

    ;; Convenience surfaces: explicit glass and a theme-aware panel that turns
    ;; into LiquidGlass when the active theme requests it.
    (define (glass-panel . children)
      `(box (direction column gap 10 padding 18
             radius ,(lambda () (theme-token 'radius-xl 20.0))
             glass #t glass-strength 1.0 glass-edge 26.0
             glass-dispersion 0.55
             glass-tint #xFFFFFF1C glass-rim #xCCFFFFFF
             border-width 1.0 border-color ,(lambda () (theme-token 'border))
             shadow-color #x00000055 shadow-blur 20.0)
         ,@children))

    (define (surface-panel . children)
      `(box (direction column gap 10 padding 16
             radius ,(lambda () (theme-token 'radius-lg 14.0))
             bg ,(lambda () (theme-token 'surface))
             glass ,(lambda ()
                      (eq? (theme-token 'surface-material 'solid) 'liquid-glass))
             glass-strength ,(lambda () (theme-token 'glass-strength 0.0))
             glass-edge 24.0 glass-dispersion 0.5
             glass-tint #xFFFFFF1C glass-rim #xCCFFFFFF
             border-width 1.0 border-color ,(lambda () (theme-token 'border))
             shadow-color #x00000044 shadow-blur 14.0)
         ,@children))

    (define (ui-button label on-click . opts)
      (let* ((variant (if (null? opts) 'primary (car opts)))
             (size (if (or (null? opts) (null? (cdr opts)))
                       'md (cadr opts)))
             (pad (cond ((eq? size 'sm) (list 4 10))
                        ((eq? size 'lg) (list 10 18))
                        (else (list 8 14))))
             (font-size (lambda ()
                          (theme-token (cond ((eq? size 'sm) 'font-sm)
                                             ((eq? size 'lg) 'font-lg)
                                             (else 'font-md))
                                       14.0))))
        (pressable on-click
          (lambda (hovered active focused)
            `(box (padding 3
                   radius ,(lambda () (+ (theme-token 'radius-md 8.0) 3.0))
                   bg ,(lambda ()
                         (if (signal-get focused)
                             (theme-token 'focus-ring)
                             0)))
               (box (padding ,pad
                      radius ,(lambda () (theme-token 'radius-md 8.0))
                      direction row align center justify center gap 6
                      bg ,(lambda ()
                            (cond
                              ((eq? variant 'ghost)
                               (if (signal-get hovered)
                                   (theme-token 'surface-hover) 0))
                              ((eq? variant 'danger)
                               (theme-token 'danger))
                              ((eq? variant 'secondary)
                               (cond
                                 ((signal-get active) (theme-token 'surface-active))
                                 ((signal-get hovered) (theme-token 'surface-hover))
                                 (else (theme-token 'surface-alt))))
                              (else
                               (cond
                                 ((signal-get active) (theme-token 'accent-active))
                                 ((signal-get hovered) (theme-token 'accent-hover))
                                 (else (theme-token 'accent))))))
                      border-width 1.0
                      border-color ,(lambda ()
                                      (cond
                                        ((eq? variant 'primary) (theme-token 'accent))
                                        ((eq? variant 'danger) (theme-token 'danger))
                                        ((eq? variant 'ghost) 0)
                                        (else (theme-token 'border))))
                      shadow-color #x00000044
                      shadow-blur ,(if (eq? variant 'ghost) 0.0 6.0))
                 (text (font-size ,font-size
                        weight 600
                        color ,(lambda ()
                                 (cond
                                   ((eq? variant 'primary) (theme-token 'accent-text))
                                   ((eq? variant 'danger) #xFFFFFFFF)
                                   (else (theme-token 'text))))
                        wrap none)
                       ,label)))))))

    ;; Internal helper shared by ui-text-input and ui-text-area:
    ;; Draws selection highlight, caret bar, and syncs OS IME candidate rect.
    (define (make-text-field text-buf placeholder multiline? min-h)
      (let* ((focused (make-signal #f))
             (display-str
              (make-computed
                (lambda ()
                  (let ((t (text-buffer-text text-buf))
                        (pre (text-buffer-preedit text-buf)))
                    (if (and (= (string-length t) 0) (= (string-length pre) 0))
                        placeholder
                        (if (> (string-length pre) 0)
                            (string-append t "[" pre "]")
                            t))))))
             (node
              (mount-vnode
                `(box (padding (8 12)
                       min-height ,min-h
                       flex ,(if multiline? 1 0)
                       focusable #t
                       clip #t
                       radius ,(lambda () (theme-token 'radius-sm 4.0))
                       bg ,(lambda () (theme-token 'surface))
                       border-width ,(lambda () (if (signal-get focused) 2.0 1.0))
                       border-color ,(lambda ()
                                       (if (signal-get focused)
                                           (theme-token 'border-focus)
                                           (theme-token 'border))))
                   (text (font-size ,(lambda () (theme-token 'font-md 14.0))
                          color ,(lambda ()
                                   (if (= (string-length (text-buffer-text text-buf)) 0)
                                       (theme-token 'text-muted)
                                       (theme-token 'text))))
                         ,display-str)))))
        (node-prop-set! node 'on-paint
          (lambda (dl x y w h)
            (let* ((txt (untrack (lambda () (text-buffer-text text-buf))))
                   (cur (untrack (lambda () (text-buffer-cursor text-buf))))
                   (anc (untrack (lambda () (text-buffer-anchor text-buf))))
                   (focused? (untrack (lambda () (signal-get focused))))
                   (fs (untrack (lambda () (theme-token 'font-md 14.0))))
                   (lh (* fs 1.35))
                   (pad-l (if multiline? 40.0 12.0))
                   (sel-col (untrack (lambda () (theme-token 'selection #x3B82F666))))
                   (caret-col (untrack (lambda () (theme-token 'accent #x3B82F6FF))))
                   (text-col (untrack (lambda () (theme-token 'text))))
                   (muted-col (untrack (lambda () (theme-token 'text-muted))))
                   (lines (text-buffer-lines text-buf)))
              (let-values (((ln col) (text-buffer-cursor-line-col text-buf)))
                ;; Mono line-number gutter, always visible in a text area.
                (if multiline?
                    (let loop ((i 0))
                      (if (< i (length lines))
                          (let* ((num (number->string (+ i 1)))
                                 (gx (max 6.0 (- pad-l 10.0
                                                 (* 6.6 (string-length num))))))
                            (draw-text! dl num (+ x gx) (+ y 8.0 (* i lh))
                                        11.0 400
                                        (if (and focused? (= i ln)) text-col muted-col)
                                        (- pad-l 8.0) 0 1)
                            (loop (+ i 1))))))
                (if focused?
                    (begin
                      ;; Current-line wash.
                      (if multiline?
                          (draw-quad! dl (+ x pad-l) (+ y 8.0 (* ln lh))
                                      (max 4.0 (- w pad-l 12.0)) lh
                                      #xFFFFFF0A 2.0))
                      ;; Multi-line selection is painted per line so wrapped
                      ;; rows and reversed anchors both highlight the exact
                      ;; columns.
                      (if (not (= cur anc))
                          (let ((sel-start (min cur anc))
                                (sel-end (max cur anc)))
                            (let loop ((i 0))
                              (if (< i (length lines))
                                  (let* ((line (list-ref lines i))
                                         (ls (text-buffer-line-start text-buf i))
                                         (le (+ ls (string-length line)))
                                         (a (max ls sel-start))
                                         (b (min le sel-end)))
                                    (if (< a b)
                                        (let* ((x1 (+ x pad-l (text-x-for-col line (- a ls) fs 400)))
                                               (x2 (+ x pad-l (text-x-for-col line (- b ls) fs 400))))
                                          (draw-quad! dl x1 (+ y 8.0 (* i lh))
                                                      (max 2.0 (- x2 x1)) lh sel-col 2.0)))
                                    (loop (+ i 1)))))))
                      (let* ((line-text (if (< ln (length lines))
                                            (list-ref lines ln)
                                            ""))
                             (cx (+ x pad-l (text-x-for-col line-text col fs 400)))
                             (cy (+ y 8.0 (* ln lh))))
                        (draw-quad! dl cx cy 2.0 lh caret-col 1.0)
                        (let ((wh (ui-current-window-handle)))
                          (if (and wh (> wh 0) (ui-native-available?))
                              (ui-window-set-ime-rect wh (exact (floor cx))
                                                      (exact (floor cy)) 2
                                                      (exact (floor lh))))))))))))
        (node-prop-set! node 'cursor 'text)
        (node-prop-set! node 'on-focus (lambda (_) (signal-set! focused #t)))
        (node-prop-set! node 'on-blur (lambda (_) (signal-set! focused #f)))
        (node-prop-set! node 'on-key-down
          (lambda (ev)
            (let ((wh (ui-current-window-handle)))
              (if wh
                  (text-buffer-handle-key! text-buf (car ev) (list-ref ev 2) wh)
                  (text-buffer-handle-key! text-buf (car ev) (list-ref ev 2))))))
        (node-prop-set! node 'on-char
          (lambda (ev) (text-buffer-handle-char! text-buf (car ev) (cadr ev))))
        (node-prop-set! node 'on-ime
          (lambda (ev) (text-buffer-handle-ime! text-buf (car ev) (cadr ev) (list-ref ev 2))))
        (node-prop-set! node 'on-mouse-down
          (lambda (ev)
            (let* ((mx (cadr ev))
                   (my (list-ref ev 2))
                   (fs (untrack (lambda () (theme-token 'font-md 14.0))))
                   (lh (* fs 1.35)))
              (let-values (((ax ay) (node-absolute-xy node)))
                (let* ((local-y (- my ay 8.0))
                       (lines (text-buffer-lines text-buf))
                       (line (max 0 (min (exact (floor (/ local-y lh)))
                                         (- (length lines) 1))))
                       (line-text (list-ref lines line))
                       (local-x (- mx ax 12.0))
                       (col (text-col-for-x line-text fs 400 local-x)))
                  (text-buffer-move!
                    text-buf
                    (+ (text-buffer-line-start text-buf line) col) #f)))
              'stop)))
        ;; Text areas default to the mono stack; the text child owns the
        ;; font-family property used by layout and C paint.
        (if (and (pair? (node-children node))
                 (eq? (node-kind (car (node-children node))) 'text))
            (begin
              (node-prop-set! (car (node-children node)) 'font-family
                              (if multiline? 'mono 'sans))
              ;; Reserve a line-number gutter without restructuring the
              ;; parent's props list: a left margin on the text child.
              (if multiline?
                  (node-prop-set! (car (node-children node)) 'margin
                                  (list 0.0 0.0 0.0 28.0)))))
        ;; Caret/selection are custom draw; repaint when cursor/selection or
        ;; focus changes, not on every frame.
        (create-effect
          (lambda ()
            (text-buffer-cursor text-buf)
            (text-buffer-anchor text-buf)
            (text-buffer-preedit text-buf)
            (signal-get focused)
            (node-mark-dirty! node DIRTY-PAINT)))
        node))

    (define (ui-text-input text-buf . opt-placeholder)
      (make-text-field text-buf (if (null? opt-placeholder) "" (car opt-placeholder)) #f 36))

    (define (ui-text-area text-buf . opt-placeholder)
      (make-text-field text-buf (if (null? opt-placeholder) "" (car opt-placeholder)) #t 180))

    (define (ui-checkbox label checked-sig . opt-on-change)
      (let ((on-change (if (null? opt-on-change) #f (car opt-on-change))))
        (pressable
          (lambda (_)
            (let ((nxt (not (untrack (lambda () (signal-get checked-sig))))))
              (signal-set! checked-sig nxt)
              (if on-change (on-change nxt))))
          (lambda (_hovered _active focused)
            `(box (direction row gap 8 align center padding 4)
               (box (width 18 height 18 radius 4.0 align center justify center
                     bg ,(lambda ()
                           (if (signal-get checked-sig)
                               (theme-token 'accent)
                               (theme-token 'surface)))
                     border-width ,(lambda () (if (signal-get focused) 2.0 1.0))
                     border-color ,(lambda ()
                                     (if (signal-get checked-sig)
                                         (theme-token 'accent)
                                         (theme-token 'border))))
                 ,(ui-show checked-sig
                    (lambda () (ui-icon 5 14 #xFFFFFFFF))))
               (text (font-size ,(lambda () (theme-token 'font-md 14.0))
                      color ,(lambda () (theme-token 'text)))
                     ,label))))))

    (define (ui-switch checked-sig . opt-on-change)
      (let* ((on-change (if (null? opt-on-change) #f (car opt-on-change)))
             (knob
              (mount-vnode
                `(box (position absolute x 0.0 y 0.0
                       width 18 height 18 radius 9.0
                       bg ,(lambda ()
                              (if (signal-get checked-sig)
                                  #xFFFFFFFF
                                  #xE6EAF2FF))
                       shadow-color #x00000055 shadow-blur 4.0))))
             (track
              (pressable
                (lambda (_)
                  (let ((nxt (not (untrack (lambda () (signal-get checked-sig))))))
                    (signal-set! checked-sig nxt)
                    (if on-change (on-change nxt))))
                (lambda (_h _a _f)
                  `(box (width 42 height 24 radius 12.0 padding 3
                         direction row align center
                         bg ,(lambda ()
                               (if (signal-get checked-sig)
                                   (theme-token 'accent)
                                   (theme-token 'surface-hover)))
                         border-width 1.0
                         border-color ,(lambda ()
                                         (if (signal-get checked-sig)
                                             (theme-token 'accent)
                                             (theme-token 'border))))
                     ,knob)))))
        (create-effect
          (lambda ()
            (node-animate-spring! knob 0
              (if (signal-get checked-sig) 18.0 0.0) 380.0 28.0)))
        track))

    (define (ui-slider value-sig min-v max-v . opt-width)
      (let* ((w (if (null? opt-width) 200.0 (inexact (car opt-width))))
             (ratio (make-computed
                      (lambda ()
                        (let ((v (signal-get value-sig)))
                          (max 0.0 (min 1.0 (/ (- v min-v) (max 0.0001 (- max-v min-v)))))))))
             (node #f))
        (define (update-from-x! mx)
          (let* ((rel (max 0.0 (min 1.0 (/ (- mx (node-rect-x node)) (max 1.0 (node-rect-w node))))))
                 (nv (+ min-v (* rel (- max-v min-v)))))
            (signal-set! value-sig nv)))
        (set! node
          (draggable
            (lambda (sx _sy) (update-from-x! sx))
            (lambda (_dx _dy mx _my) (update-from-x! mx))
            #f
            (lambda (dragging)
              `(box (width ,w height 24 justify center focusable #t)
                 (box (height 6 radius 3.0 direction row align center
                       bg ,(lambda () (theme-token 'surface-hover)))
                   (box (width ,(lambda () (* w (signal-get ratio)))
                         height 6 radius 3.0
                         bg ,(lambda () (theme-token 'accent))))
                   (box (width 14 height 14 radius 7.0
                         bg ,(lambda () (if (signal-get dragging)
                                            (theme-token 'accent-hover)
                                            #xFFFFFFFF))
                         border-width 2.0
                         border-color ,(lambda () (theme-token 'accent)))))))))
        (node-prop-set! node 'on-key-down
          (lambda (ev)
            (let* ((kc (car ev))
                   (step (* (- max-v min-v) 0.05))
                   (cur (untrack (lambda () (signal-get value-sig)))))
              (cond
                ((= kc KEY-RIGHT) (signal-set! value-sig (min max-v (+ cur step))) 'stop)
                ((= kc KEY-LEFT) (signal-set! value-sig (max min-v (- cur step))) 'stop)
                (else #f)))))
        node))

    (define (ui-select options selected-sig)
      (let ((open-sig (make-signal #f)))
        `(box (direction column gap 4)
           (box (direction row align center gap 4)
             ,(ui-button (lambda () (signal-get selected-sig))
                         (lambda (_) (signal-update! open-sig not))
                         'secondary)
             ,(ui-icon 3 14 (lambda () (theme-token 'text-muted))))
           ,(ui-show open-sig
              (lambda ()
                `(box (direction column gap 2 padding 4 radius 6.0
                       bg ,(lambda () (theme-token 'surface))
                       border-width 1.0
                       border-color ,(lambda () (theme-token 'border))
                       shadow-color #x00000055 shadow-blur 10.0)
                   ,@(map (lambda (opt)
                            (ui-button opt
                                       (lambda (_)
                                         (signal-set! selected-sig opt)
                                         (signal-set! open-sig #f))
                                       (if (string=? opt (untrack (lambda () (signal-get selected-sig))))
                                           'primary 'ghost)))
                          options)))))))

    ;; tabs: list of (label . content-thunk).  Optional style:
    ;;   'underline (default) — ghost labels with an accent underline
    ;;   'segmented — raised chip inside a surface-alt track
    (define (ui-tabs tabs active-idx-sig . opt-style)
      (let* ((style (if (null? opt-style) 'underline (car opt-style)))
             (nav-handler (roving-tabindex (length tabs) active-idx-sig #f))
             (tab-items
              (let loop ((ts tabs) (i 0) (acc '()))
                (if (null? ts)
                    (reverse acc)
                    (let ((idx i) (lbl (caar ts)))
                      (loop (cdr ts) (+ i 1)
                            (cons
                              (if (eq? style 'segmented)
                                  (pressable
                                    (lambda (_)
                                      (signal-set! active-idx-sig idx)
                                      'stop)
                                    (lambda (hovered _active _focused)
                                      `(box (padding (6 12)
                                              radius ,(lambda () (theme-token 'radius-sm 6.0))
                                              bg ,(lambda ()
                                                    (cond
                                                      ((= (signal-get active-idx-sig) idx)
                                                       (theme-token 'surface))
                                                      ((signal-get hovered)
                                                       (theme-token 'surface-hover))
                                                      (else 0)))
                                              border-width ,(lambda ()
                                                              (if (= (signal-get active-idx-sig) idx)
                                                                  1.0 0.0))
                                              border-color ,(lambda () (theme-token 'border))
                                              shadow-color ,(lambda ()
                                                              (if (= (signal-get active-idx-sig) idx)
                                                                  #x00000044 0))
                                              shadow-blur 6.0
                                              cursor pointer)
                                         (text (font-size 13.0 weight 700
                                                color ,(lambda ()
                                                        (theme-token
                                                          (if (= (signal-get active-idx-sig) idx)
                                                              'text 'text-muted))))
                                               ,lbl))))
                                  `(box (direction column gap 2)
                                     ,(ui-button lbl
                                                 (lambda (_) (signal-set! active-idx-sig idx))
                                                 'ghost)
                                     (box (height 2
                                           bg ,(lambda ()
                                                 (if (= (signal-get active-idx-sig) idx)
                                                     (theme-token 'accent)
                                                     0))))))
                              acc)))))))
        `(box (direction column gap 8 flex 1)
           (box (direction row gap 4 padding 4 radius 6.0
                 bg ,(lambda () (theme-token 'surface-alt))
                 border-width 1.0 border-color ,(lambda () (theme-token 'border))
                 on-key-down ,nav-handler)
             ,@tab-items)
           (box (flex 1 padding 4 direction column)
             ,(ui-show (make-computed (lambda () (< (signal-get active-idx-sig) (length tabs))))
                (lambda ()
                  (let ((idx (untrack (lambda () (signal-get active-idx-sig)))))
                    ((cdr (list-ref tabs idx))))))))))

    ;; Interactive split pane with draggable divider
    (define (ui-split-pane left-child right-child . opt-ratio)
      (let* ((ratio-sig (make-signal (if (null? opt-ratio) 0.3 (inexact (car opt-ratio)))))
             (base-ratio 0.3)
             (container #f))
        (set! container
          (mount-vnode
            `(box (direction row flex 1 gap 2)
               (box (flex ,(lambda () (signal-get ratio-sig)) flex-basis 0.0 min-width 0 clip #t direction column) ,left-child)
               ,(draggable
                  (lambda (_sx _sy)
                    (set! base-ratio (untrack (lambda () (signal-get ratio-sig)))))
                  (lambda (dx _dy _mx _my)
                    (let ((cw (max 100.0 (node-rect-w container))))
                      (signal-set! ratio-sig (max 0.12 (min 0.88 (+ base-ratio (/ dx cw)))))))
                  #f
                  (lambda (dragging)
                    `(box (width 6 radius 3.0
                           bg ,(lambda () (if (signal-get dragging)
                                              (theme-token 'accent)
                                              (theme-token 'border)))))))
               (box (flex ,(lambda () (- 1.0 (signal-get ratio-sig))) flex-basis 0.0 min-width 0 clip #t direction column)
                 ,right-child))))
        (node-prop-set! (cadr (node-children container)) 'cursor 'ew-resize)
        container))

    (define (ui-tree-view tree-nodes on-select)
      (let ((selected-sig (make-signal "")))
        (define (render-node item depth)
          (let ((label (car item))
                (kids (if (pair? (cdr item)) (cadr item) '()))
                (open-sig (make-signal #t)))
            `(box (direction column)
               ,(pressable
                  (lambda (_)
                    (if (not (null? kids)) (signal-update! open-sig not))
                    (signal-set! selected-sig label)
                    (if on-select (on-select label)))
                  (lambda (hovered _a _f)
                    `(box (padding (4 8) radius 4.0 direction row align center gap 4
                           bg ,(lambda ()
                                 (cond
                                   ((string=? (signal-get selected-sig) label) (theme-token 'selection))
                                   ((signal-get hovered) (theme-token 'surface-hover))
                                   (else 0))))
                       (box (width ,(* depth 14)))
                       ,(if (null? kids)
                            (mount-vnode `(box (width 14 height 14)))
                            (ui-icon (if (signal-get open-sig) 3 1) 14
                                     (lambda () (theme-token 'text-muted))))
                       (text (font-size 13.0 color ,(lambda () (theme-token 'text)))
                             ,label))))
               ,(ui-show open-sig
                  (lambda ()
                    `(box (direction column)
                       ,@(map (lambda (k) (render-node k (+ depth 1))) kids)))))))
        `(box (direction column gap 2)
           ,@(map (lambda (n) (render-node n 0)) tree-nodes))))

    ;; Sortable virtualized data table
    (define (ui-data-table columns rows-sig . opt-height)
      (let* ((vh (if (null? opt-height) 320.0 (car opt-height)))
             (sort-col-sig (make-signal -1))
             (sort-asc-sig (make-signal #t))
             (selected-idx-sig (make-signal -1))
             (sorted-rows
              (make-computed
                (lambda ()
                  (let* ((raw (signal-get rows-sig))
                         (rows (if (vector? raw) (vector->list raw) raw))
                         (col (signal-get sort-col-sig))
                         (asc? (signal-get sort-asc-sig)))
                    (if (< col 0)
                        rows
                        ;; Simple insertion sort for table rows
                        (let insert-all ((xs rows) (acc '()))
                          (if (null? xs)
                              acc
                              (let ((x (car xs)))
                                (define (ins lst)
                                  (cond
                                    ((null? lst) (list x))
                                    ((let ((a (list-ref x col))
                                           (b (list-ref (car lst) col)))
                                       (if asc? (string<? a b) (string>? a b)))
                                     (cons x lst))
                                    (else (cons (car lst) (ins (cdr lst))))))
                                (insert-all (cdr xs) (ins acc)))))))))))
        `(box (direction column flex 1
               border-width 1.0
               border-color ,(lambda () (theme-token 'border))
               radius 6.0)
           (box (direction row padding (8 12) gap 8
                 bg ,(lambda () (theme-token 'surface-alt)))
             ,@(let loop ((cs columns) (i 0) (acc '()))
                 (if (null? cs)
                     (reverse acc)
                     (let ((col-idx i) (col (car cs)))
                       (loop (cdr cs) (+ i 1)
                             (cons
                               `(box (width ,(cadr col) direction row align center gap 4
                                      on-click ,(lambda (_)
                                                  (if (= (untrack (lambda () (signal-get sort-col-sig))) col-idx)
                                                      (signal-update! sort-asc-sig not)
                                                      (batch (lambda ()
                                                               (signal-set! sort-col-sig col-idx)
                                                               (signal-set! sort-asc-sig #t))))
                                                  'stop))
                                  (text (weight 700 font-size 13.0
                                         color ,(lambda () (theme-token 'text)))
                                        ,(car col))
                                  ,(ui-icon (lambda ()
                                              (if (signal-get sort-asc-sig) 2 3))
                                            12
                                            (lambda ()
                                              (if (= (signal-get sort-col-sig) col-idx)
                                                  (theme-token 'text)
                                                  #x00000000))))
                               acc))))))
           ,(virtual-list sorted-rows 30.0 vh
              (lambda (idx row)
                `(box (direction row padding (6 12) gap 8 flex 1
                       bg ,(lambda ()
                             (cond
                               ((= (signal-get selected-idx-sig) idx) (theme-token 'selection))
                               ((= (modulo idx 2) 0) (theme-token 'surface))
                               (else (theme-token 'surface-alt))))
                       on-click ,(lambda (_) (signal-set! selected-idx-sig idx) 'stop))
                   ,@(let loop ((cs columns) (vs row) (acc '()))
                       (if (or (null? cs) (null? vs))
                           (reverse acc)
                           (loop (cdr cs) (cdr vs)
                                 (cons `(box (width ,(cadr (car cs)))
                                          (text (font-size 13.0
                                                 color ,(lambda () (theme-token 'text)))
                                                ,(car vs)))
                                       acc))))))))))

    ;; items: list of '--- (separator), (label . on-click), or (label shortcut . on-click)
    (define (ui-menu items . opt-on-close)
      (let ((on-close (if (null? opt-on-close) #f (car opt-on-close))))
        `(box (direction column gap 2 padding 6 radius 8.0
               bg ,(lambda () (theme-token 'surface))
               border-width 1.0
               border-color ,(lambda () (theme-token 'border))
               shadow-color #x00000055
               shadow-blur 12.0
               on-key-down ,(lambda (ev)
                              (if (and (= (car ev) KEY-ESCAPE) on-close)
                                  (begin (on-close) 'stop)
                                  #f)))
           ,@(map (lambda (it)
                    (cond
                      ((eq? it '---)
                       `(box (height 1 margin (4 0) bg ,(lambda () (theme-token 'border)))))
                      ((and (pair? (cdr it)) (string? (cadr it)))
                       (pressable (cddr it)
                         (lambda (hovered _a _f)
                           `(box (direction row justify space-between padding (6 10) radius 4.0
                                  bg ,(lambda () (if (signal-get hovered) (theme-token 'surface-hover) 0)))
                              (text (font-size 13.0 color ,(lambda () (theme-token 'text))) ,(car it))
                              (text (font-size 12.0 color ,(lambda () (theme-token 'text-muted))) ,(cadr it))))))
                      (else (ui-button (car it) (cdr it) 'ghost))))
                  items))))

    (define (ui-dialog open-sig title body-thunk on-close)
      (ui-show open-sig
        (lambda ()
          (let* ((sz (signal-get window-size-signal))
                 (w (max 480.0 (vector-ref sz 0)))
                 (h (max 320.0 (vector-ref sz 1))))
            (portal 0 0 w h
              (focus-trap
                `(box (flex 1 align center justify center
                       bg #x00000088
                       on-key-down ,(lambda (ev)
                                      (if (and (= (car ev) KEY-ESCAPE) on-close)
                                          (begin (on-close) 'stop)
                                          #f)))
                   (box (width 440 min-height 220 direction column gap 12 padding 20 radius 12.0
                         bg ,(lambda () (theme-token 'surface))
                         border-width 1.0
                         border-color ,(lambda () (theme-token 'border))
                         shadow-color #x00000099
                         shadow-blur 24.0)
                     (box (direction row justify space-between align center)
                       (text (font-size 18.0 weight 700
                              color ,(lambda () (theme-token 'text)))
                             ,title)
                       ,(pressable
                          (lambda (_) (if on-close (on-close)))
                          (lambda (hovered _a _focused)
                            `(box (width 28 height 28 radius 6.0
                                   align center justify center
                                   bg ,(lambda ()
                                          (if (signal-get hovered)
                                              (theme-token 'surface-hover)
                                              0)))
                               ,(ui-icon 8 16
                                         (lambda () (theme-token 'text)))))))
                     (box (flex 1 direction column) ,(body-thunk))))))))))

    (define (ui-toast message-sig . opt-variant)
      (let* ((variant (if (null? opt-variant) 'info (car opt-variant)))
             (icon-id (cond ((eq? variant 'success) 23)
                            ((eq? variant 'warning) 21)
                            ((eq? variant 'error) 22)
                            (else 20)))
             (tone (cond ((eq? variant 'success) 'success)
                         ((eq? variant 'warning) 'warning)
                         ((eq? variant 'error) 'danger)
                         (else 'accent))))
        (let* ((sz (signal-get window-size-signal))
               (w (max 360.0 (vector-ref sz 0)))
               (h (max 120.0 (vector-ref sz 1)))
               (toast
                (mount-vnode
                  (portal (- w 360.0) (- h 70.0) 340 46
                    `(box (direction row align center gap 10
                           padding (10 14) radius 8.0
                           bg ,(lambda () (theme-token 'surface))
                           border-width 1.0
                           border-color ,(lambda () (theme-token 'border))
                           shadow-color #x00000066
                           shadow-blur 12.0)
                       (box (width 3 height 26 radius 2.0
                              bg ,(lambda () (theme-token tone))))
                       ,(ui-icon icon-id 16 (lambda () (theme-token tone)))
                       (text (font-size 14.0 flex 1
                              color ,(lambda () (theme-token 'text)))
                             ,message-sig)
                       ,(pressable
                          (lambda (_) (signal-set! message-sig ""))
                          (lambda (hovered _a _focused)
                            `(box (width 24 height 24 radius 5.0
                                   align center justify center
                                   bg ,(lambda ()
                                          (if (signal-get hovered)
                                              (theme-token 'surface-hover)
                                              0)))
                               ,(ui-icon 8 14
                                         (lambda () (theme-token 'text-muted)))))))))))
          ;; The portal is always mounted so the spring animation owns a
          ;; stable C node id.  Show/hide flips the layout `hidden` flag.
          (node-transform-set! toast 0.0 18.0 1.0 1.0 0.0)
          (create-effect
            (lambda ()
              (let ((sz (signal-get window-size-signal)))
                (node-prop-set! toast 'x (max 0.0 (- (vector-ref sz 0) 360.0)))
                (node-prop-set! toast 'y (max 0.0 (- (vector-ref sz 1) 70.0))))))
          (create-effect
            (lambda ()
              (let ((msg (signal-get message-sig)))
                (if (> (string-length msg) 0)
                    (begin
                      (node-transform-set! toast 0.0 0.0 1.0 1.0 0.0)
                      (invalidate-paint-subtree! toast)
                      (node-animate-spring! toast ANIM-OPACITY 1.0 320.0 26.0))
                    (node-transform-set! toast 0.0 18.0 1.0 1.0 0.0)))))
          toast)))

)

)
