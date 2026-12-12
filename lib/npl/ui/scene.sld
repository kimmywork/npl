; (npl ui scene) — Retained Scene Node Tree, Dirty Flags, Layout Bridge,
; Hit-Testing, Focus & Event Dispatch, and Flat DrawCmd Emission.
;
; Dirty bitflags per node:
;   DIRTY-LAYOUT    (1): geometry/style/text changed -> bubbles up to layout-boundary
;   DIRTY-PAINT     (2): color/border/shadow/radius changed -> skips layout!
;   DIRTY-TRANSFORM (4): scroll/translation offset changed -> skips layout & rebuild!
(define-library (npl ui scene)
  (export DIRTY-CLEAN DIRTY-LAYOUT DIRTY-PAINT DIRTY-TRANSFORM
          make-scene-node scene-node?
          node-kind node-id node-parent node-children
          node-dirty node-mark-dirty!
          node-prop-ref node-prop-set!
          node-append-child! node-remove-child! node-replace-children!
          node-rect-x node-rect-y node-rect-w node-rect-h
          node-scroll-x node-scroll-y node-scroll-set!
          node-focused? node-hovered? node-active?
          node-focused-set! node-hovered-set! node-active-set!
          make-scene-root scene-root? scene-root-node
          scene-root-focused scene-root-focus!
          scene-root-hovered
          scene-root-capture! scene-root-captured
          scene-layout! scene-paint!
          scene-hit-test scene-dispatch-mouse! scene-dispatch-wheel!
          scene-dispatch-key! scene-dispatch-char! scene-dispatch-ime!
          scene-focus-next! scene-node-count
          scene-dirty? scene-dirty-set! scene-sync-transforms!
          node-animate-spring! node-animate-spring-vel!
          node-oscillate! node-oscillate-stop!
          scene-corner-style!
          window-size-signal
          node-absolute-xy
          node-translate-x node-translate-y node-scale-x node-scale-y
          node-translate-y-set! node-opacity-set! node-transform-set!
          invalidate-paint-subtree!
          node-rotate node-opacity
          ANIM-TX ANIM-TY ANIM-SCALE ANIM-OPACITY)
  (import (scheme base)
          (npl list)
          (npl hashtable)
          (npl ui native)
          (npl ui draw)
          (npl ui signal)
          (npl ui async)
          (npl thread virtual))
  (begin
    ;; Logical window size (vector width height), updated by the run loop.
    (define window-size-signal (make-signal (vector 0.0 0.0)))
    (define DIRTY-CLEAN 0)
    (define DIRTY-LAYOUT 1)
    (define DIRTY-PAINT 2)
    (define DIRTY-TRANSFORM 4)

    (define next-node-id 1)
    (define (alloc-node-id)
      (let ((id next-node-id))
        (set! next-node-id (+ id 1))
        id))

    ;; Dirty flags are the three low bits (CLEAN/LAYOUT/PAINT/TRANSFORM), so
    ;; the masks stay in 0..7.  Keep this O(1) and allocation-free; the old
    ;; recursive per-bit loops ran on every node mutation.
    (define (bit-and a b)
      (+ (if (and (odd? a) (odd? b)) 1 0)
         (if (and (odd? (quotient a 2)) (odd? (quotient b 2))) 2 0)
         (if (and (odd? (quotient a 4)) (odd? (quotient b 4))) 4 0)))

    (define (bit-or a b)
      (+ (if (or (odd? a) (odd? b)) 1 0)
         (if (or (odd? (quotient a 2)) (odd? (quotient b 2))) 2 0)
         (if (or (odd? (quotient a 4)) (odd? (quotient b 4))) 4 0)))

    ;; A frame-level dirty flag lets the driver skip layout/paint/submit
    ;; entirely when nothing changed.  Node mutations set it; the frame loop
    ;; clears it before laying out and checks it again after events.
    (define scene-dirty #t)
    (define (scene-dirty?) scene-dirty)
    (define (scene-dirty-set! value) (set! scene-dirty value))

    ;; C-owned spring channels.
    (define ANIM-TX 0)
    (define ANIM-TY 1)
    (define ANIM-SCALE 2)
    (define ANIM-OPACITY 3)

    (define-record-type <scene-node>
      (%make-scene-node id kind parent children props dirty
                        rx ry rw rh scroll-x scroll-y
                        tx ty sx sy rot opacity
                        hovered? active? focused? layout-boundary?)
      scene-node?
      (id node-id)
      (kind node-kind)
      (parent node-parent node-parent-set!)
      (children node-children node-children-set!)
      (props node-props node-props-set!)
      (dirty node-dirty node-dirty-set!)
      (rx node-rect-x node-rect-x-set!)
      (ry node-rect-y node-rect-y-set!)
      (rw node-rect-w node-rect-w-set!)
      (rh node-rect-h node-rect-h-set!)
      (scroll-x node-scroll-x node-scroll-x-set!)
      (scroll-y node-scroll-y node-scroll-y-set!)
      (tx node-translate-x node-translate-x-set!)
      (ty node-translate-y node-translate-y-set!)
      (sx node-scale-x node-scale-x-set!)
      (sy node-scale-y node-scale-y-set!)
      (rot node-rotate node-rotate-set!)
      (opacity node-opacity node-opacity-set!)
      (hovered? node-hovered? node-hovered-set!)
      (active? node-active? node-active-set!)
      (focused? node-focused? node-focused-set!)
      (layout-boundary? node-layout-boundary? node-layout-boundary-set!))

    (define (kind-code kind)
      (cond
        ((eq? kind 'text) 1)
        ((eq? kind 'portal) 2)
        ((eq? kind 'scroll-view) 3)
        ((eq? kind 'fragment) 4)
        (else 0)))

    (define node-table (make-hash-table eq?))
    (define layout-spec-buf (make-bytevector 100 0))
    (define scene-style-buf (make-bytevector 76 0))
    (define scene-paint-buf (make-bytevector (* 1024 1024) 0))
    (define scene-paint-dirty #t)
    (define scene-custom-dl (make-draw-list 65536))

    ; Layout rects are absolute root coordinates; ancestors only contribute
    ; their translation minus scroll offset (the same rule paint uses).
    (define (node-absolute-xy node)
      (let loop ((n (node-parent node))
                 (x (node-translate-x node))
                 (y (node-translate-y node)))
        (if n
            (loop (node-parent n)
                  (+ (- x (node-scroll-x n)) (node-translate-x n))
                  (+ (- y (node-scroll-y n)) (node-translate-y n)))
            (values (+ x (node-rect-x node))
                    (+ y (node-rect-y node))))))

    (define (make-scene-node kind)
      (let* ((id (alloc-node-id))
             (node (%make-scene-node id kind #f '() '()
                                     (bit-or DIRTY-LAYOUT DIRTY-PAINT)
                                     0.0 0.0 0.0 0.0 0.0 0.0
                                     0.0 0.0 1.0 1.0 0.0 1.0
                                     #f #f #f #f)))
        (hash-table-set! node-table id node)
        (set! scene-dirty #t)
        (set! scene-paint-dirty #t)
        (if (ui-native-available?)
            (ui-scene-node-create id (kind-code kind)))
        node))

    (define (node-animate-spring! node channel target stiffness damping)
      (if (ui-native-available?)
          (ui-scene-animate-spring (node-id node) channel target
                                   stiffness damping)))

    (define (node-animate-spring-vel! node channel pos vel target stiffness damping)
      (if (ui-native-available?)
          (ui-scene-animate-spring-vel (node-id node) channel pos vel target
                                       stiffness damping)))

    ;; Continuous sine motion owned by C, so it keeps running while the native
    ;; resize loop blocks Scheme (positive base/amp/freq in logical units).
    (define (node-oscillate! node channel base amp freq phase)
      (if (ui-native-available?)
          (begin
            (ui-scene-oscillate (node-id node) channel base amp freq phase)
            (set! scene-dirty #t)
            (set! scene-paint-dirty #t))))

    (define (node-oscillate-stop! node channel)
      (if (ui-native-available?)
          (ui-scene-oscillate-stop (node-id node) channel)))

    ;; Force cached custom draws in a subtree to rebuild at current absolute
    ;; coordinates (used when a portal is repositioned or shown).
    (define (invalidate-paint-subtree! node)
      (node-mark-dirty! node DIRTY-PAINT)
      (for-each invalidate-paint-subtree! (node-children node)))

    ;; Push a transform/opacity directly into the C retained scene (needed
    ;; before starting a spring from a non-default start value).
    (define (node-transform-set! node tx ty sx sy op)
      (node-translate-x-set! node tx)
      (node-translate-y-set! node ty)
      (node-scale-x-set! node sx)
      (node-scale-y-set! node sy)
      (node-opacity-set! node op)
      (if (ui-native-available?)
          (ui-scene-node-set-transform (node-id node) tx ty sx sy op))
      (node-mark-dirty! node DIRTY-TRANSFORM))

    ;; Scene-global corner shape default: 'circular or 'continuous (squircle).
    ;; Per-node `corner-style` props override this.
    (define (scene-corner-style! style)
      (let ((v (if (eq? style 'continuous) 1 0)))
        (if (ui-native-available?)
            (ui-scene-set-corner-style v))
        (set! scene-paint-dirty #t)
        (set! scene-dirty #t)))

    (define (node-mark-dirty! node flag)
      (set! scene-dirty #t)
      (if (> (bit-and flag DIRTY-PAINT) 0)
          (set! scene-paint-dirty #t))
      (node-dirty-set! node (bit-or (node-dirty node) flag))
      (if (and (> (bit-and flag DIRTY-LAYOUT) 0)
               (not (node-layout-boundary? node)))
          (let ((p (node-parent node)))
            (if p (node-mark-dirty! p DIRTY-LAYOUT)))))

    (define (node-prop-ref node key default)
      (let ((pair (assq key (node-props node))))
        (if pair (cdr pair) default)))

    (define (layout-affecting-prop? key)
      (and (memq key '(width height min-width min-height max-width max-height
                       direction justify align align-self flex flex-grow
                       flex-shrink flex-basis gap padding margin grid-cols
                       position x y hidden text font-size weight))
           #t))

    (define (prop-dirty-flag key)
      (cond
        ((eq? key 'text) (bit-or DIRTY-LAYOUT DIRTY-PAINT))
        ((layout-affecting-prop? key) DIRTY-LAYOUT)
        (else DIRTY-PAINT)))

    (define (node-prop-set! node key val)
      (let ((pair (assq key (node-props node))))
        (if pair
            (if (not (equal? (cdr pair) val))
                (begin
                  (set-cdr! pair val)
                  (if (and (node-prop-ref node 'width #f)
                           (node-prop-ref node 'height #f))
                      (node-layout-boundary-set! node #t))
                  (if (eq? key 'clip) (sync-meta! node))
                  (node-mark-dirty! node
                    (prop-dirty-flag key))))
            (begin
              (node-props-set! node (cons (cons key val) (node-props node)))
              (if (and (node-prop-ref node 'width #f)
                       (node-prop-ref node 'height #f))
                  (node-layout-boundary-set! node #t))
              (if (eq? key 'clip) (sync-meta! node))
              (node-mark-dirty! node
                (prop-dirty-flag key))))))

    (define (sync-meta! node)
      (if (ui-native-available?)
          (ui-scene-node-set-meta (node-id node) (kind-code (node-kind node))
                                  (if (node-prop-ref node 'clip #f) 1 0)
                                  (inexact (node-scroll-x node))
                                  (inexact (node-scroll-y node)))))

    (define (sync-style! node)
      (if (ui-native-available?)
          (let ((b scene-style-buf)
                (fs (node-prop-ref node 'font-size 14.0)))
            (bv-set-f32-le! b 0 (inexact (node-prop-ref node 'radius 0.0)))
            (bv-set-f32-le! b 4 (inexact (node-prop-ref node 'border-width 0.0)))
            (bv-set-f32-le! b 8 (inexact (node-prop-ref node 'shadow-blur 0.0)))
            (bv-set-u32-le! b 12 (node-prop-ref node 'bg 0))
            (bv-set-u32-le! b 16 (node-prop-ref node 'bg2 0))
            (bv-set-u32-le! b 20 (node-prop-ref node 'border-color 0))
            (bv-set-u32-le! b 24 (node-prop-ref node 'shadow-color 0))
            (bv-set-f32-le! b 28 (inexact fs))
            (bv-set-i32-le! b 32 (node-prop-ref node 'weight 400))
            (bv-set-u32-le! b 36 (node-prop-ref node 'color #xFFFFFFFF))
            (bv-set-i32-le! b 40
                            (if (eq? (node-prop-ref node 'wrap 'word) 'none) 2 0))
            (bv-set-i32-le! b 44
                            (if (eq? (node-prop-ref node 'font-family 'sans) 'mono)
                                1 0))
            (bv-set-f32-le! b 48 (inexact (node-prop-ref node 'glass-strength 0.0)))
            (bv-set-f32-le! b 52 (inexact (node-prop-ref node 'glass-edge 24.0)))
            (bv-set-f32-le! b 56 (inexact (node-prop-ref node 'glass-dispersion 0.5)))
            (bv-set-u32-le! b 60 (node-prop-ref node 'glass-tint #xFFFFFF26))
            (bv-set-u32-le! b 64 (node-prop-ref node 'glass-rim #xFFFFFFFF))
            (bv-set-i32-le! b 68 (if (node-prop-ref node 'glass #f) 1 0))
            (bv-set-i32-le! b 72
                            (let ((cs (node-prop-ref node 'corner-style #f)))
                              (cond ((eq? cs 'continuous) 1)
                                    ((eq? cs 'circular) 0)
                                    (else -1))))
            (ui-scene-node-set-style (node-id node) scene-style-buf)
            (if (eq? (node-kind node) 'text)
                (ui-scene-node-set-text
                  (node-id node)
                  (string->utf8 (node-prop-ref node 'text "")))))))

    (define (children->bv children)
      (let* ((n (length children))
             (bv (make-bytevector (* n 4) 0)))
        (let loop ((rest children) (off 0))
          (if (null? rest)
              bv
              (begin
                (bv-set-i32-le! bv off (node-id (car rest)))
                (loop (cdr rest) (+ off 4)))))))

    (define (node-append-child! parent child)
      (node-parent-set! child parent)
      (node-children-set! parent (append (node-children parent) (list child)))
      (if (ui-native-available?)
          (begin
            (ui-scene-node-add-child (node-id parent) (node-id child))
            (sync-meta! child)))
      (node-mark-dirty! parent DIRTY-LAYOUT))

    (define (remove-child-now! parent child)
      (node-parent-set! child #f)
      (node-children-set! parent (delete child (node-children parent) eq?))
      (if (ui-native-available?)
          (begin
            (ui-scene-node-remove-child (node-id parent) (node-id child))
            (ui-scene-node-destroy (node-id child))))
      (node-mark-dirty! parent DIRTY-LAYOUT))

    (define (node-remove-child! parent child)
      (let ((exit (node-prop-ref child 'exit #f)))
        (if (and exit (not (node-prop-ref child 'motion-exiting #f)))
            (begin
              ;; EXITING: keep the node in the tree while the C spring plays
              ;; the exit animation, then detach and release the slot.
              (node-prop-set! child 'motion-exiting #t)
              (node-animate-spring! child ANIM-OPACITY 0.0 380.0 28.0)
              (node-animate-spring! child ANIM-SCALE 0.97 380.0 28.0)
              (ui-spawn-async
                (lambda ()
                  (virtual-thread-sleep! 0.25)
                  (ui-enqueue-main!
                    (lambda () (remove-child-now! parent child))))
                #f))
            (remove-child-now! parent child))))

    (define (node-replace-children! parent new-children)
      (let ((old (node-children parent)))
        (for-each (lambda (c) (node-parent-set! c #f)) old)
        (for-each (lambda (c) (node-parent-set! c parent)) new-children)
        (node-children-set! parent new-children)
        (if (ui-native-available?)
            (begin
              (ui-scene-node-set-children (node-id parent)
                                          (children->bv new-children))
              (for-each
                (lambda (c)
                  (if (not (memq c new-children))
                      (begin
                        (hash-table-delete! node-table (node-id c))
                        (ui-scene-node-destroy (node-id c)))))
                old)))
        (node-mark-dirty! parent DIRTY-LAYOUT)))

    ;; Custom draws bake absolute coordinates when they are rebuilt.  A scroll
    ;; offset only changes the C transform, so canvases/scrollbars would keep
    ;; stale coordinates until the next unrelated repaint.  Rebuild them when
    ;; an ancestor scroll changes.
    (define (mark-canvas-subtree! node)
      (for-each
        (lambda (c)
          (if (node-prop-ref c 'on-paint #f)
              (node-mark-dirty! c DIRTY-PAINT))
          (mark-canvas-subtree! c))
        (node-children node)))

    (define (node-scroll-set! node sx sy)
      (let ((changed (or (not (= sx (node-scroll-x node)))
                         (not (= sy (node-scroll-y node))))))
        (node-scroll-x-set! node sx)
        (node-scroll-y-set! node sy)
        (if (ui-native-available?)
            (sync-meta! node))
        (if changed (mark-canvas-subtree! node))
        (node-mark-dirty! node DIRTY-TRANSFORM)))

    (define-record-type <scene-root>
      (%make-scene-root root focused hovered captured nodes-buf rects-buf
                        xf-buf last-w last-h)
      scene-root?
      (root scene-root-node)
      (focused scene-root-focused scene-root-focused-set!)
      (hovered scene-root-hovered scene-root-hovered-set!)
      (captured scene-root-captured scene-root-capture!)
      (nodes-buf sr-nodes-buf sr-nodes-buf-set!)
      (rects-buf sr-rects-buf sr-rects-buf-set!)
      (xf-buf sr-xf-buf sr-xf-buf-set!)
      (last-w sr-last-w sr-last-w-set!)
      (last-h sr-last-h sr-last-h-set!))

    (define (make-scene-root root-node)
      (%make-scene-root root-node #f #f #f
                        (make-bytevector (* 256 100) 0)
                        (make-bytevector (* 256 16) 0)
                        (make-bytevector (* 256 32) 0)
                        0.0 0.0))

    (define (scene-root-focus! sr node)
      (let ((prev (scene-root-focused sr)))
        (if (not (eq? prev node))
            (begin
              (if prev
                  (begin
                    (node-focused-set! prev #f)
                    (node-mark-dirty! prev DIRTY-PAINT)
                    (let ((cb (node-prop-ref prev 'on-blur #f)))
                      (if cb (cb prev)))))
              (scene-root-focused-set! sr node)
              (if node
                  (begin
                    (node-focused-set! node #t)
                    (node-mark-dirty! node DIRTY-PAINT)
                    (let ((cb (node-prop-ref node 'on-focus #f)))
                      (if cb (cb node)))))))))

    ;; Flatten tree into a parallel vector for the C99 layout solver.
    ;; Pre-order with a counter keeps this O(N) (the old append was O(N^2)).
    (define (flatten-tree root)
      (let ((nodes '())
            (next-idx 0))
        (define (visit n parent-idx)
          (let ((my-idx next-idx))
            (set! next-idx (+ next-idx 1))
            (set! nodes (cons (cons n parent-idx) nodes))
            (for-each (lambda (c) (visit c my-idx)) (node-children n))))
        (visit root -1)
        (list->vector (reverse nodes))))

    (define (scene-node-count root)
      (let loop ((n root))
        (+ 1 (let sum ((cs (node-children n)) (acc 0))
               (if (null? cs) acc (sum (cdr cs) (+ acc (loop (car cs)))))))))

    (define (encode-padding v)
      (cond
        ((number? v) (values (inexact v) (inexact v) (inexact v) (inexact v)))
        ((and (list? v) (= (length v) 2))
         (values (inexact (cadr v)) (inexact (car v))
                 (inexact (cadr v)) (inexact (car v))))
        ((and (list? v) (= (length v) 4))
         (values (inexact (list-ref v 3)) (inexact (list-ref v 0))
                 (inexact (list-ref v 1)) (inexact (list-ref v 2))))
        (else (values 0.0 0.0 0.0 0.0))))

    (define (justify->bits j)
      (cond
        ((eq? j 'center) 1)
        ((eq? j 'end) 2)
        ((eq? j 'space-between) 3)
        ((eq? j 'space-around) 4)
        (else 0)))

    (define (align->bits a)
      (cond
        ((eq? a 'start) 1)
        ((eq? a 'center) 2)
        ((eq? a 'end) 3)
        (else 0)))

    (define (encode-layout-node! bv idx node parent-idx)
      (let* ((o (* idx 100))
             (dir (if (eq? (node-prop-ref node 'direction 'column) 'column) 1 0))
             (just (justify->bits (node-prop-ref node 'justify 'start)))
             (aln (align->bits (node-prop-ref node 'align 'stretch)))
             (aself-sym (node-prop-ref node 'align-self #f))
             (aself (if aself-sym (+ 1 (align->bits aself-sym)) 0))
             (grid-cols (node-prop-ref node 'grid-cols 0))
             (is-grid (if (> grid-cols 0) 1024 0))
             (is-abs (if (eq? (node-prop-ref node 'position 'relative) 'absolute) 2048 0))
             (is-hid (if (node-prop-ref node 'hidden #f) 4096 0))
             (flags (+ dir (* just 2) (* aln 16) (* aself 128) is-grid is-abs is-hid))
             (w (node-prop-ref node 'width -1.0))
             (h (node-prop-ref node 'height -1.0))
             (min-w (node-prop-ref node 'min-width -1.0))
             (min-h (node-prop-ref node 'min-height -1.0))
             (max-w (node-prop-ref node 'max-width -1.0))
             (max-h (node-prop-ref node 'max-height -1.0))
             (flex (node-prop-ref node 'flex #f))
             (grow (node-prop-ref node 'flex-grow (if flex flex 0.0)))
             (shrink (node-prop-ref node 'flex-shrink 1.0))
             (basis (node-prop-ref node 'flex-basis -1.0))
             (gap (node-prop-ref node 'gap 0.0))
             (px (node-prop-ref node 'x 0.0))
             (py (node-prop-ref node 'y 0.0)))
        (let-values (((pl pt pr pb) (encode-padding (node-prop-ref node 'padding 0)))
                     ((ml mt mr mb) (encode-padding (node-prop-ref node 'margin 0))))
          (let-values (((cw ch)
                        (if (eq? (node-kind node) 'text)
                            (let ((txt (node-prop-ref node 'text ""))
                                  (fs (node-prop-ref node 'font-size 14.0))
                                  (wt (node-prop-ref node 'weight 400))
                                  (wrap (node-prop-ref node 'wrap 'word))
                                  (mw (node-prop-ref node 'width -1.0))
                                  (fam (if (eq? (node-prop-ref node 'font-family 'sans)
                                                'mono) 1 0)))
                              (if (ui-native-available?)
                                  (let-values (((tw th _a _d)
                                                (ui-text-measure txt fs wt
                                                  (if (or (eq? wrap 'none)
                                                          (<= mw 0.0))
                                                      0.0 mw)
                                                  fam)))
                                    (values tw th))
                                  (values (* (string-length txt) fs 0.6) (* fs 1.38))))
                            (values 0.0 0.0))))
            (bv-set-i32-le! bv (+ o 0) parent-idx)
            (bv-set-u32-le! bv (+ o 4) flags)
            (bv-set-i32-le! bv (+ o 8) grid-cols)
            (bv-set-f32-le! bv (+ o 12) (inexact w))
            (bv-set-f32-le! bv (+ o 16) (inexact h))
            (bv-set-f32-le! bv (+ o 20) (inexact min-w))
            (bv-set-f32-le! bv (+ o 24) (inexact min-h))
            (bv-set-f32-le! bv (+ o 28) (inexact max-w))
            (bv-set-f32-le! bv (+ o 32) (inexact max-h))
            (bv-set-f32-le! bv (+ o 36) (inexact grow))
            (bv-set-f32-le! bv (+ o 40) (inexact shrink))
            (bv-set-f32-le! bv (+ o 44) (inexact basis))
            (bv-set-f32-le! bv (+ o 48) (inexact gap))
            (bv-set-f32-le! bv (+ o 52) pl)
            (bv-set-f32-le! bv (+ o 56) pt)
            (bv-set-f32-le! bv (+ o 60) pr)
            (bv-set-f32-le! bv (+ o 64) pb)
            (bv-set-f32-le! bv (+ o 68) ml)
            (bv-set-f32-le! bv (+ o 72) mt)
            (bv-set-f32-le! bv (+ o 76) mr)
            (bv-set-f32-le! bv (+ o 80) mb)
            (bv-set-f32-le! bv (+ o 84) cw)
            (bv-set-f32-le! bv (+ o 88) ch)
            (bv-set-f32-le! bv (+ o 92) (inexact px))
            (bv-set-f32-le! bv (+ o 96) (inexact py))))))

    ;; FLIP: layout-id nodes start at their previous rectangle and spring to
    ;; the new one.  C owns the spring; no Scheme callback runs per frame.
    (define flip-rect-table (make-hash-table equal?))

    (define (apply-layout-flip! flat n rbuf)
      (let loop ((i 0))
        (if (< i n)
            (let* ((node (car (vector-ref flat i)))
                   (lid (node-prop-ref node 'layout-id #f)))
              (if lid
                  (let* ((ro (* i 16))
                         (nx (bv-ref-f32-le rbuf ro))
                         (ny (bv-ref-f32-le rbuf (+ ro 4)))
                         (nw (bv-ref-f32-le rbuf (+ ro 8)))
                         (nh (bv-ref-f32-le rbuf (+ ro 12)))
                         (old (hash-table-ref/default
                                flip-rect-table (node-id node) #f)))
                    (if old
                        (let* ((dx (- (car old) nx))
                               (dy (- (cadr old) ny))
                               (sx0 (/ (list-ref old 2) (max 1.0 nw)))
                               (sy0 (/ (list-ref old 3) (max 1.0 nh)))
                               (tx (node-translate-x node))
                               (ty (node-translate-y node))
                               (sx (node-scale-x node))
                               (sy (node-scale-y node))
                               (op (node-opacity node)))
                          (if (or (not (= dx 0.0)) (not (= dy 0.0))
                                  (not (= sx0 1.0)) (not (= sy0 1.0)))
                              (begin
                                (ui-scene-node-set-transform
                                  (node-id node) (+ tx dx) (+ ty dy)
                                  (* sx sx0) (* sy sy0) op)
                                (node-animate-spring-vel!
                                  node 0 (+ tx dx) 0.0 tx 380.0 28.0)
                                (node-animate-spring-vel!
                                  node 1 (+ ty dy) 0.0 ty 380.0 28.0)
                                (node-animate-spring-vel!
                                  node 2 (* sx sx0) 0.0 sx 380.0 28.0)
                                (set! scene-paint-dirty #t)))))
                    (hash-table-set! flip-rect-table (node-id node)
                                     (list nx ny nw nh))))
              (loop (+ i 1))))))

    (define (scene-layout! sr width height)
      (let* ((root (scene-root-node sr))
             (need-layout?
              (or (> (bit-and (node-dirty root) DIRTY-LAYOUT) 0)
                  (not (= width (sr-last-w sr)))
                  (not (= height (sr-last-h sr))))))
        (if need-layout?
            (let* ((flat (flatten-tree root))
                   (n (vector-length flat))
                   (hb (if (not (= (* n 4)
                                   (bytevector-length (sr-nodes-buf sr))))
                           (begin
                             (sr-nodes-buf-set! sr (make-bytevector (* n 4) 0))
                             (sr-nodes-buf sr))
                           (sr-nodes-buf sr)))
                   (rbuf (if (> (* n 16) (bytevector-length (sr-rects-buf sr)))
                             (begin
                               (sr-rects-buf-set! sr (make-bytevector (* n 16) 0))
                               (sr-rects-buf sr))
                             (sr-rects-buf sr)))
                   (xfb (if (> (* n 32) (bytevector-length (sr-xf-buf sr)))
                            (begin
                              (sr-xf-buf-set! sr (make-bytevector (* n 32) 0))
                              (sr-xf-buf sr))
                            (sr-xf-buf sr))))
              (let loop ((i 0))
                (if (< i n)
                    (begin
                      (bv-set-i32-le! hb (* i 4)
                                      (node-id (car (vector-ref flat i))))
                      (loop (+ i 1)))))
              (if (ui-native-available?)
                  (begin
                    (if need-layout?
                        (let loop ((i 0))
                          (if (< i n)
                              (let ((entry (vector-ref flat i)))
                                (if (> (bit-and (node-dirty (car entry))
                                                DIRTY-LAYOUT) 0)
                                    (begin
                                      (encode-layout-node! layout-spec-buf 0
                                                           (car entry) (cdr entry))
                                      (ui-scene-node-set-layout
                                        (node-id (car entry)) layout-spec-buf)
                                      (sync-meta! (car entry))))
                                (loop (+ i 1))))))
                    (ui-scene-layout (node-id root) width height hb rbuf xfb)))
              (let loop ((i 0))
                (if (< i n)
                    (let* ((node (car (vector-ref flat i)))
                           (ro (* i 16))
                           (xo (* i 32)))
                      (if need-layout?
                          (begin
                            (node-rect-x-set! node (bv-ref-f32-le rbuf ro))
                            (node-rect-y-set! node (bv-ref-f32-le rbuf (+ ro 4)))
                            (node-rect-w-set! node (bv-ref-f32-le rbuf (+ ro 8)))
                            (node-rect-h-set! node (bv-ref-f32-le rbuf (+ ro 12)))
                            ;; Rect/size changes invalidate cached custom
                            ;; draws (canvas, scrollbars, carets).  Set the
                            ;; global paint flag too: node-dirty-set! alone
                            ;; does not make native-paint! rebuild them.
                            (set! scene-paint-dirty #t)
                            (node-dirty-set! node
                              (bit-or DIRTY-PAINT
                                      (bit-and (node-dirty node)
                                               DIRTY-TRANSFORM)))))
                      (if (ui-native-available?)
                          (begin
                            (node-translate-x-set! node (bv-ref-f32-le xfb xo))
                            (node-translate-y-set! node (bv-ref-f32-le xfb (+ xo 4)))
                            (node-scale-x-set! node (bv-ref-f32-le xfb (+ xo 8)))
                            (node-scale-y-set! node (bv-ref-f32-le xfb (+ xo 12)))
                            (node-rotate-set! node (bv-ref-f32-le xfb (+ xo 16)))
                            (node-opacity-set! node (bv-ref-f32-le xfb (+ xo 20)))))
                      (loop (+ i 1)))))
              (if need-layout? (apply-layout-flip! flat n rbuf))
              (if need-layout?
                  (begin
                    (sr-last-w-set! sr width)
                    (sr-last-h-set! sr height)))))))


    (define (scale-color-alpha color opacity)
      (if (>= opacity 0.999)
          color
          (let* ((a (modulo color 256))
                 (na (exact (round (* a opacity)))))
            (+ (- color a) na))))

    (define (paint-node! dl node ox oy portals-box . opt-opacity)
      (let ((inherited (if (null? opt-opacity) 1.0 (car opt-opacity))))
        (if (not (node-prop-ref node 'hidden #f))
            (if (and portals-box (eq? (node-kind node) 'portal))
                (set-car! portals-box (cons node (car portals-box)))
                (let* ((op (* inherited (node-opacity node)))
                       (tx (node-translate-x node))
                       (ty (node-translate-y node))
                       (sx (node-scale-x node))
                       (sy (node-scale-y node))
                       (x (+ (node-rect-x node) ox tx))
                       (y (+ (node-rect-y node) oy ty))
                       (w (* (node-rect-w node) sx))
                       (h (* (node-rect-h node) sy))
                       (bg (scale-color-alpha (node-prop-ref node 'bg 0) op))
                       (bg2 (scale-color-alpha (node-prop-ref node 'bg2 0) op))
                       (radius (node-prop-ref node 'radius 0.0))
                       (border-color
                        (scale-color-alpha (node-prop-ref node 'border-color 0) op))
                       (border-width (node-prop-ref node 'border-width 0.0))
                       (shadow-color
                        (scale-color-alpha (node-prop-ref node 'shadow-color 0) op))
                       (shadow-blur (node-prop-ref node 'shadow-blur 0.0))
                       (clip? (or (node-prop-ref node 'clip #f)
                                  (eq? (node-kind node) 'scroll-view))))
                  (if (> op 0.0)
                      (begin
                        (if (or (not (= bg 0)) (> border-width 0.0)
                                (> shadow-blur 0.0))
                            (draw-quad! dl x y w h bg
                                        (inexact radius) (inexact radius)
                                        (inexact radius) (inexact radius)
                                        bg2 border-color (inexact border-width)
                                        shadow-color (inexact shadow-blur)
                                        0.0 2.0))
                        (if (eq? (node-kind node) 'text)
                            (let* ((txt (node-prop-ref node 'text ""))
                                   (fs (node-prop-ref node 'font-size 14.0))
                                   (wt (node-prop-ref node 'weight 400))
                                   (col (scale-color-alpha
                                          (node-prop-ref node 'color #xFFFFFFFF) op))
                                   (wrap (node-prop-ref node 'wrap 'word))
                                   (parent (node-parent node))
                                   (maxw
                                    (if (and (eq? wrap 'none) parent)
                                        (min w (max 0.0
                                                    (- (+ (node-rect-x parent)
                                                          (node-rect-w parent))
                                                       (node-rect-x node))))
                                        w)))
                              (if (ui-native-available?)
                                  (let ((fam (if (eq? (node-prop-ref node
                                                                     'font-family
                                                                     'sans)
                                                     'mono) 1 0)))
                                    (if (eq? wrap 'none)
                                        (draw-text-line! dl txt x y (inexact fs)
                                                         wt col (inexact maxw)
                                                         fam)
                                        (draw-text! dl txt x y (inexact fs)
                                                    wt col (inexact maxw) 0
                                                    fam))))))
                        (let ((custom (node-prop-ref node 'on-paint #f)))
                          (if custom (custom dl x y w h)))
                        (if clip? (draw-push-clip! dl x y w h))
                        (let ((cx (+ (- ox (node-scroll-x node)) tx))
                              (cy (+ (- oy (node-scroll-y node)) ty)))
                          (for-each (lambda (c)
                                      (paint-node! dl c cx cy portals-box op))
                                    (node-children node)))
                        (if clip? (draw-pop-clip! dl))))
                  (node-dirty-set! node DIRTY-CLEAN))))))

    (define (scene-sync-transforms! sr)
      (let ((root (scene-root-node sr)))
        (node-mark-dirty! root DIRTY-LAYOUT)
        (scene-layout! sr (sr-last-w sr) (sr-last-h sr))))

    (define (paint-scheme! sr dl bg-r bg-g bg-b)
      (let ((portals (list '())))
        (draw-list-reset! dl)
        (draw-clear! dl bg-r bg-g bg-b 1.0)
        (paint-node! dl (scene-root-node sr) 0.0 0.0 portals 1.0)
        ;; Paint deferred portals in top overlay layer outside all scroll clips
        (for-each
          (lambda (p) (paint-node! dl p 0.0 0.0 #f 1.0))
          (reverse (car portals)))))

    (define (native-paint! sr dl bg-r bg-g bg-b)
      (let ((root (scene-root-node sr)))
        (if scene-paint-dirty
            (let* ((flat (flatten-tree root))
                   (n (vector-length flat)))
              (let loop ((i 0))
                (if (< i n)
                    (let ((node (car (vector-ref flat i))))
                      (if (> (bit-and (node-dirty node) DIRTY-PAINT) 0)
                          (begin
                            (sync-style! node)
                            (let ((custom (node-prop-ref node 'on-paint #f)))
                              (if custom
                                  (let-values (((ax ay) (node-absolute-xy node)))
                                    (draw-list-reset! scene-custom-dl)
                                    (custom scene-custom-dl ax ay
                                            (node-rect-w node) (node-rect-h node))
                                    (ui-scene-node-set-custom-draw
                                      (node-id node)
                                      (bytevector-copy
                                        (draw-list-bytes scene-custom-dl)
                                        0 (draw-list-length scene-custom-dl))))
                                  (ui-scene-node-set-custom-draw
                                    (node-id node) (make-bytevector 0 0))))
                            (node-dirty-set! node
                                             (bit-and (node-dirty node)
                                                      DIRTY-LAYOUT))))
                      (loop (+ i 1)))))
              (set! scene-paint-dirty #f)))
        (let loop ((buf scene-paint-buf))
          (let ((n (ui-scene-paint (node-id root) bg-r bg-g bg-b
                                   (ui-scale-factor) buf)))
            (cond
              ((>= n 0) (draw-list-replace! dl buf n))
              ((< (bytevector-length buf) (* 64 1024 1024))
               (let ((nb (make-bytevector (* 2 (bytevector-length buf)) 0)))
                 (set! scene-paint-buf nb)
                 (loop nb)))
              (else (error "native-paint!: draw list exceeds 64 MiB")))))))

    (define (scene-paint! sr dl bg-r bg-g bg-b)
      (if (ui-native-available?)
          (native-paint! sr dl bg-r bg-g bg-b)
          (paint-scheme! sr dl bg-r bg-g bg-b)))

    ;; Hit-testing (reverse paint order so topmost child wins)
    (define (point-in-node? node mx my ox oy)
      (let ((x (+ (node-rect-x node) ox))
            (y (+ (node-rect-y node) oy)))
        (and (>= mx x) (<= mx (+ x (node-rect-w node)))
             (>= my y) (<= my (+ y (node-rect-h node))))))

    (define (hit-test-node node mx my ox oy portals?)
      (if (node-prop-ref node 'hidden #f)
          #f
          (if (if (not portals?) (eq? (node-kind node) 'portal) #f)
              #f
              (let ((inside? (point-in-node? node mx my ox oy))
                    (clip? (or (node-prop-ref node 'clip #f)
                               (eq? (node-kind node) 'scroll-view))))
                (if (and clip? (not inside?))
                    #f
                    (let ((cx (- ox (node-scroll-x node)))
                          (cy (- oy (node-scroll-y node))))
                      (let loop ((cs (reverse (node-children node))))
                        (if (null? cs)
                            (if inside? node #f)
                            (let ((hit (hit-test-node (car cs) mx my cx cy portals?)))
                              (if hit hit (loop (cdr cs))))))))))))

    ;; Portals are painted in a separate top layer; collect them in paint order
    ;; so hit-testing can walk the topmost overlay first.
    (define (collect-portals node acc)
      (if (eq? (node-kind node) 'portal)
          (cons node acc)
          (let loop ((cs (node-children node)) (a acc))
            (if (null? cs)
                a
                (loop (cdr cs) (collect-portals (car cs) a))))))

    (define (scene-hit-test sr mx my)
      (if (ui-native-available?)
          (let ((id (ui-scene-hit-test (node-id (scene-root-node sr)) mx my)))
            (if (> id 0)
                (hash-table-ref/default node-table id #f)
                #f))
          ;; Scheme fallback for environments without libnpl_ui.
          (let loop ((ps (collect-portals (scene-root-node sr) '())))
            (if (null? ps)
                (hit-test-node (scene-root-node sr) mx my 0.0 0.0 #f)
                (let ((hit (hit-test-node (car ps) mx my 0.0 0.0 #t)))
                  (if hit hit (loop (cdr ps))))))))

    (define (find-focusable node)
      (let loop ((cur node))
        (if cur
            (if (node-prop-ref cur 'focusable #f)
                cur
                (loop (node-parent cur)))
            #f)))

    (define (bubble-event node prop-key ev)
      (let loop ((cur node))
        (if cur
            (let ((cb (node-prop-ref cur prop-key #f)))
              (if (and cb (eq? (cb ev) 'stop))
                  #t
                  (loop (node-parent cur))))
            #f)))

    (define (scene-dispatch-mouse! sr type button mx my mods)
      (let* ((cap (scene-root-captured sr))
             (hit (if cap cap (scene-hit-test sr mx my))))
        (cond
          ((= type EVT-MOUSE-MOVE)
           (if (not cap)
               (let ((prev (scene-root-hovered sr)))
                 (if (not (eq? prev hit))
                     (begin
                       (if prev
                           (begin
                             (node-hovered-set! prev #f)
                             (let ((cb (node-prop-ref prev 'on-hover-change #f)))
                               (if cb (cb #f)))))
                       (scene-root-hovered-set! sr hit)
                       (if hit
                           (begin
                             (node-hovered-set! hit #t)
                             (let ((cb (node-prop-ref hit 'on-hover-change #f)))
                               (if cb (cb #t)))))))))
           (if hit (bubble-event hit 'on-mouse-move (list mx my mods))))
          ((= type EVT-MOUSE-DOWN)
           (if hit
               (begin
                 ;; A leaf (e.g. the text inside an input) is not focusable
                 ;; itself; focus the nearest focusable ancestor.
                 (let ((focus (find-focusable hit)))
                   (if (not (eq? focus (scene-root-focused sr)))
                       (scene-root-focus! sr focus)))
                 (if (node-prop-ref hit 'capture-pointer #f)
                     (scene-root-capture! sr hit))
                 (node-active-set! hit #t)
                 (bubble-event hit 'on-mouse-down (list button mx my mods)))
               (scene-root-focus! sr #f)))
          ((= type EVT-MOUSE-UP)
           (if cap (scene-root-capture! sr #f))
           (if hit
               (begin
                 (node-active-set! hit #f)
                 (bubble-event hit 'on-mouse-up (list button mx my mods))
                 (if (not cap)
                     (bubble-event hit 'on-click (list button mx my mods)))))))))

    (define (scene-dispatch-wheel! sr mx my dx dy mods)
      (let ((hit (scene-hit-test sr mx my)))
        (if hit (bubble-event hit 'on-wheel (list dx dy mods)))))

    (define (scene-dispatch-key! sr type keycode scancode mods)
      (let ((foc (scene-root-focused sr)))
        (if foc
            (bubble-event foc
                          (if (= type EVT-KEY-DOWN) 'on-key-down 'on-key-up)
                          (list keycode scancode mods)))))

    (define (scene-dispatch-char! sr codepoint mods)
      (let ((foc (scene-root-focused sr)))
        (if foc (bubble-event foc 'on-char (list codepoint mods)))))

    (define (scene-dispatch-ime! sr type text cursor)
      (let ((foc (scene-root-focused sr)))
        (if foc (bubble-event foc 'on-ime (list type text cursor)))))

    (define (collect-focusables node)
      (define (visit n acc)
        (if (node-prop-ref n 'hidden #f)
            acc
            (let ((acc1 (if (node-prop-ref n 'focusable #f) (cons n acc) acc)))
              (let loop ((cs (node-children n)) (a acc1))
                (if (null? cs)
                    a
                    (loop (cdr cs) (visit (car cs) a)))))))
      (reverse (visit node '())))

    (define (find-focus-trap node)
      (let loop ((cur node))
        (cond
          ((not cur) #f)
          ((node-prop-ref cur 'focus-trap #f) cur)
          (else (loop (node-parent cur))))))

    (define (scene-focus-next! sr reverse?)
      (let* ((cur (scene-root-focused sr))
             (trap (if cur (find-focus-trap cur) #f))
             (scope (if trap trap (scene-root-node sr)))
             (focs (collect-focusables scope)))
        (if (not (null? focs))
            (let ((ordered (if reverse? (reverse focs) focs)))
              (let loop ((lst ordered))
                (cond
                  ((null? lst) (scene-root-focus! sr (car ordered)))
                  ((eq? (car lst) cur)
                   (scene-root-focus! sr (if (null? (cdr lst)) (car ordered) (cadr lst))))
                  (else (loop (cdr lst))))))))))
)
