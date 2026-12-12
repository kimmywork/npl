; L0 Native Shell & GPU Kernel bindings for (npl ui).
;
; Supports both linked mode (nplc --native=static/shared) and dynamic loading
; (npli) via (npl native), matching the external native package convention.
(define-library (npl ui native)
  (export ui-native-available?
          ui-window-create ui-headless-create ui-headless-set-scale ui-window-destroy
          ui-window-info ui-window-poll ui-window-wake ui-window-set-ime-rect
          ui-window-set-appearance ui-window-set-cursor ui-window-title
          ui-window-bind-scene
          ui-window-unbind-scene
          ui-frame-submit ui-headless-readback
          ui-clipboard-get ui-clipboard-set
          ui-layout-compute ui-text-measure ui-text-shape ui-text-missing-glyphs
          ui-text-begin-frame
          ui-path-tessellate ui-icon-emit
          ui-shader-compile ui-shader-reload! ui-shader-destroy!
          ui-scale-factor
          ui-image-create ui-image-destroy
          ui-scene-node-create ui-scene-node-set-layout
          ui-scene-node-set-meta ui-scene-node-set-transform ui-scene-node-set-style
          ui-scene-node-set-text ui-scene-node-set-custom-draw
          ui-scene-paint ui-scene-node-add-child
          ui-scene-node-remove-child ui-scene-node-set-children
          ui-scene-node-destroy ui-scene-layout ui-scene-hit-test
          ui-scene-animate-spring ui-scene-animate-spring-vel
          ui-scene-oscillate ui-scene-oscillate-stop
          ui-scene-set-corner-style
          ui-scene-tick ui-scene-active-anims
          ui-scene-text-measure-count ui-scene-simulate-resize
          ;; Binary little-endian helpers shared by draw/layout/event layers
          bv-set-u32-le! bv-ref-u32-le
          bv-set-i32-le! bv-ref-i32-le
          bv-set-f32-le! bv-ref-f32-le
          ;; Event constants
          EVT-NONE EVT-CLOSE EVT-RESIZE
          EVT-MOUSE-MOVE EVT-MOUSE-DOWN EVT-MOUSE-UP EVT-MOUSE-WHEEL
          EVT-KEY-DOWN EVT-KEY-UP EVT-CHAR
          EVT-IME-START EVT-IME-PREEDIT EVT-IME-COMMIT EVT-IME-END
          EVT-FOCUS EVT-WAKE
          MOD-SHIFT MOD-CTRL MOD-ALT MOD-SUPER
          KEY-BACKSPACE KEY-TAB KEY-ENTER KEY-ESCAPE KEY-SPACE KEY-DELETE
          KEY-LEFT KEY-RIGHT KEY-UP KEY-DOWN KEY-HOME KEY-END
          KEY-PAGE-UP KEY-PAGE-DOWN)
  (import (scheme base)
          (scheme inexact)
          (npl ffi)
          (npl native))
  (begin
    (native-package "npl_ui")

    ;; Logical-to-physical text scale for the current frame.  The frame loop
    ;; parameterizes this from the window's backing scale so layout and glyph
    ;; shaping stay in logical pixels while rasterization uses physical pixels.
    (define ui-scale-factor (make-parameter 1.0))

    (define EVT-NONE 0)
    (define EVT-CLOSE 1)
    (define EVT-RESIZE 2)
    (define EVT-MOUSE-MOVE 3)
    (define EVT-MOUSE-DOWN 4)
    (define EVT-MOUSE-UP 5)
    (define EVT-MOUSE-WHEEL 6)
    (define EVT-KEY-DOWN 7)
    (define EVT-KEY-UP 8)
    (define EVT-CHAR 9)
    (define EVT-IME-START 10)
    (define EVT-IME-PREEDIT 11)
    (define EVT-IME-COMMIT 12)
    (define EVT-IME-END 13)
    (define EVT-FOCUS 14)
    (define EVT-WAKE 15)

    (define MOD-SHIFT 1)
    (define MOD-CTRL 2)
    (define MOD-ALT 4)
    (define MOD-SUPER 8)

    (define KEY-BACKSPACE 8)
    (define KEY-TAB 9)
    (define KEY-ENTER 13)
    (define KEY-ESCAPE 27)
    (define KEY-SPACE 32)
    (define KEY-DELETE 127)
    (define KEY-LEFT 256)
    (define KEY-RIGHT 257)
    (define KEY-UP 258)
    (define KEY-DOWN 259)
    (define KEY-HOME 260)
    (define KEY-END 261)
    (define KEY-PAGE-UP 262)
    (define KEY-PAGE-DOWN 263)

    (define (bv-set-u32-le! bv off val)
      (let ((v (exact (floor (if (< val 0) (+ val 4294967296) val)))))
        (bytevector-u8-set! bv off (modulo v 256))
        (bytevector-u8-set! bv (+ off 1) (modulo (quotient v 256) 256))
        (bytevector-u8-set! bv (+ off 2) (modulo (quotient v 65536) 256))
        (bytevector-u8-set! bv (+ off 3) (modulo (quotient v 16777216) 256))))

    (define (bv-ref-u32-le bv off)
      (+ (bytevector-u8-ref bv off)
         (* 256 (bytevector-u8-ref bv (+ off 1)))
         (* 65536 (bytevector-u8-ref bv (+ off 2)))
         (* 16777216 (bytevector-u8-ref bv (+ off 3)))))

    (define (bv-set-i32-le! bv off val)
      (bv-set-u32-le! bv off (if (< val 0) (+ val 4294967296) val)))

    (define (bv-ref-i32-le bv off)
      (let ((u (bv-ref-u32-le bv off)))
        (if (>= u 2147483648) (- u 4294967296) u)))

    ;; Pure R7RS fallback for environments without libnpl_ui; the native
    ;; branch below uses a C conversion instead (no log/expt hot path).
    (define (scheme-f32->bits x)
      (let ((xf (inexact x)))
        (cond
          ((= xf 0.0) 0)
          ((not (= xf xf)) #x7fc00000)
          (else
           (let* ((sign (if (< xf 0.0) 1 0))
                  (ax (if (< xf 0.0) (- xf) xf)))
             (if (not (finite? ax))
                 (+ (* sign #x80000000) #x7f800000)
                 (let* ((exp (exact (floor (/ (log ax) (log 2.0)))))
                        (mant (/ ax (expt 2.0 exp))))
                   (let-values (((e m)
                                 (cond
                                   ((>= mant 2.0) (values (+ exp 1) (/ mant 2.0)))
                                   ((< mant 1.0) (values (- exp 1) (* mant 2.0)))
                                   (else (values exp mant)))))
                     (let ((biased (+ e 127)))
                       (cond
                         ((<= biased 0) 0)
                         ((>= biased 255) (+ (* sign #x80000000) #x7f800000))
                         (else
                          (let ((frac (exact (floor (+ (* (- m 1.0) 8388608.0) 0.5)))))
                            (if (= frac 8388608)
                                (+ (* sign #x80000000) (* (+ biased 1) 8388608))
                                (+ (* sign #x80000000) (* biased 8388608) frac))))))))))))))

    (define (scheme-bits->f32 u)
      (let* ((sign (if (>= u #x80000000) -1.0 1.0))
             (exp (modulo (quotient u 8388608) 256))
             (frac (modulo u 8388608)))
        (cond
          ((= exp 0)
           (if (= frac 0) 0.0 (* sign (/ frac 8388608.0) (expt 2.0 -126))))
          ((= exp 255)
           (if (= frac 0) (* sign +inf.0) +nan.0))
          (else
           (* sign (+ 1.0 (/ frac 8388608.0)) (expt 2.0 (- exp 127))))))))

  (cond-expand
    (npl-native-linked
     (begin
       (define-c-primitive (win-create-raw (title string) (w fixnum) (h fixnum))
         fixnum "npl_ui_window_create")
       (define-c-primitive (headless-create-raw (w fixnum) (h fixnum))
         fixnum "npl_ui_headless_create")
       (define-c-primitive (headless-set-scale-raw (h fixnum) (scale real))
         fixnum "npl_ui_headless_set_scale")
       (define-c-primitive (win-destroy-raw (h fixnum))
         fixnum "npl_ui_window_destroy")
       (define-c-primitive (win-info-raw (h fixnum) (out bytevector))
         fixnum "npl_ui_window_info")
       (define-c-primitive (win-poll-raw (h fixnum) (ms fixnum)
                                         (ev bytevector) (tx bytevector))
         fixnum "npl_ui_window_poll")
       (define-c-primitive (win-wake-raw (h fixnum))
         fixnum "npl_ui_window_wake")
       (define-c-primitive (win-ime-raw (h fixnum) (x fixnum) (y fixnum)
                                        (w fixnum) (h2 fixnum))
         fixnum "npl_ui_window_set_ime_rect")
       (define-c-primitive (win-appearance-raw (h fixnum) (mode fixnum))
         fixnum "npl_ui_window_set_appearance")
       (define-c-primitive (win-cursor-raw (h fixnum) (cursor fixnum))
         fixnum "npl_ui_window_set_cursor_ffi")
       (define-c-primitive (win-title-raw (h fixnum) (out bytevector))
         fixnum "npl_ui_window_title")
       (define-c-primitive (win-bind-scene-raw (h fixnum) (root fixnum))
         fixnum "npl_ui_window_bind_scene")
       (define-c-primitive (win-unbind-scene-raw (h fixnum))
         fixnum "npl_ui_window_unbind_scene")
       (define-c-primitive (frame-submit-raw (h fixnum) (cmd bytevector) (len fixnum))
         fixnum "npl_ui_frame_submit")
       (define-c-primitive (readback-raw (h fixnum) (out bytevector))
         fixnum "npl_ui_headless_readback")
       (define-c-primitive (clip-get-raw (h fixnum) (out bytevector))
         fixnum "npl_ui_clipboard_get")
       (define-c-primitive (clip-set-raw (h fixnum) (tx bytevector))
         fixnum "npl_ui_clipboard_set")
       (define-c-primitive (layout-raw (nodes bytevector) (cnt fixnum)
                                       (rw real) (rh real) (out bytevector))
         fixnum "npl_ui_layout_compute")
       (define-c-primitive (scene-node-create-raw (id fixnum) (kind fixnum))
         fixnum "npl_ui_scene_node_create_ffi")
       (define-c-primitive (scene-node-set-layout-raw (id fixnum) (spec bytevector))
         fixnum "npl_ui_scene_node_set_layout_ffi")
       (define-c-primitive (scene-node-set-meta-raw (id fixnum) (kind fixnum)
                                                    (clip fixnum) (sx real) (sy real))
         fixnum "npl_ui_scene_node_set_meta_ffi")
       (define-c-primitive (image-create-raw (w fixnum) (h fixnum) (rgba bytevector))
         fixnum "npl_ui_image_create_ffi")
       (define-c-primitive (image-destroy-raw (id fixnum))
         fixnum "npl_ui_image_destroy_ffi")
       (define-c-primitive (scene-node-set-transform-raw (id fixnum) (tx real)
                                                         (ty real) (sx real)
                                                         (sy real) (op real))
         fixnum "npl_ui_scene_node_set_transform_ffi")
       (define-c-primitive (scene-node-set-style-raw (id fixnum) (style bytevector))
         fixnum "npl_ui_scene_node_set_style_ffi")
       (define-c-primitive (scene-node-set-text-raw (id fixnum) (text bytevector))
         fixnum "npl_ui_scene_node_set_text_ffi")
       (define-c-primitive (scene-node-set-custom-raw (id fixnum) (draw bytevector))
         fixnum "npl_ui_scene_node_set_custom_draw_ffi")
       (define-c-primitive (scene-paint-raw (root fixnum) (r real) (g real)
                                            (b real) (scale real) (out bytevector))
         fixnum "npl_ui_scene_paint_ffi")
       (define-c-primitive (scene-node-add-child-raw (p fixnum) (c fixnum))
         fixnum "npl_ui_scene_node_add_child_ffi")
       (define-c-primitive (scene-node-remove-child-raw (p fixnum) (c fixnum))
         fixnum "npl_ui_scene_node_remove_child_ffi")
       (define-c-primitive (scene-node-set-children-raw (p fixnum) (kids bytevector))
         fixnum "npl_ui_scene_node_set_children_ffi")
       (define-c-primitive (scene-node-destroy-raw (id fixnum))
         fixnum "npl_ui_scene_node_destroy_ffi")
       (define-c-primitive (scene-layout-raw (root fixnum) (rw real) (rh real)
                                             (handles bytevector) (rects bytevector)
                                             (xf bytevector))
         fixnum "npl_ui_scene_layout_ffi")
       (define-c-primitive (scene-hit-test-raw (root fixnum) (x real) (y real))
         fixnum "npl_ui_scene_hit_test_ffi")
       (define-c-primitive (scene-spring-raw (id fixnum) (ch fixnum)
                                             (target real) (k real) (d real))
         fixnum "npl_ui_scene_animate_spring_ffi")
       (define-c-primitive (scene-spring-vel-raw (id fixnum) (ch fixnum)
                                                 (pos real) (vel real)
                                                 (target real) (k real) (d real))
         fixnum "npl_ui_scene_animate_spring_vel_ffi")
       (define-c-primitive (scene-osc-raw (id fixnum) (ch fixnum) (base real)
                                          (amp real) (freq real) (phase real))
         fixnum "npl_ui_scene_oscillate_ffi")
       (define-c-primitive (scene-osc-stop-raw (id fixnum) (ch fixnum))
         fixnum "npl_ui_scene_oscillate_stop_ffi")
       (define-c-primitive (scene-corner-style-raw (corner fixnum))
         fixnum "npl_ui_scene_set_corner_style_ffi")
       (define-c-primitive (scene-tick-raw (dt real))
         fixnum "npl_ui_scene_tick_ffi")
       (define-c-primitive (scene-active-anims-raw (dummy fixnum))
         fixnum "npl_ui_scene_active_anims_ffi")
       (define-c-primitive (scene-measure-count-raw (dummy fixnum))
         fixnum "npl_ui_scene_text_measure_count")
       (define-c-primitive (scene-simulate-resize-raw (w fixnum) (h fixnum)
                                                      (scale real))
         fixnum "npl_ui_scene_simulate_resize")
       (define-c-primitive (text-measure-raw (utf8 bytevector) (sz real)
                                             (wt fixnum) (mw real)
                                             (scale real) (family fixnum)
                                             (out bytevector))
         fixnum "npl_ui_text_measure")
       (define-c-primitive (text-shape-raw (utf8 bytevector) (sz real)
                                           (wt fixnum) (mw real)
                                           (scale real) (wrap fixnum)
                                           (family fixnum) (out bytevector))
         fixnum "npl_ui_text_shape")
       (define-c-primitive (text-missing-glyphs-raw (text bytevector)
                                                     (family fixnum))
         fixnum "npl_ui_text_missing_glyphs_ffi")
       (define-c-primitive (text-begin-raw (dummy fixnum))
         fixnum "npl_ui_text_begin_frame")
       (define-c-primitive (path-tess-raw (cmds bytevector) (color fixnum)
                                          (width real) (fill fixnum)
                                          (out bytevector))
         fixnum "npl_ui_path_tessellate")
       (define-c-primitive (icon-emit-raw (id fixnum) (x real) (y real)
                                          (w real) (h real) (color fixnum)
                                          (stroke real) (out bytevector))
         fixnum "npl_ui_icon_emit")
       (define-c-primitive (shader-compile-raw (src string))
         any "npl_ui_shader_compile")
       (define-c-primitive (shader-reload-raw (id fixnum) (src string))
         any "npl_ui_shader_reload")
       (define-c-primitive (shader-destroy-raw (id fixnum))
         fixnum "npl_ui_shader_destroy")
       (define-c-primitive (f32-bits-raw (x real))
         fixnum "npl_ui_f32_bits")
       (define-c-primitive (bits-f32-raw (u fixnum))
         real "npl_ui_bits_f32")
       (define (ui-native-available?) #t)))
    (else
     (begin
       (define loaded? #f)
       (define win-create-raw #f)
       (define headless-create-raw #f)
       (define headless-set-scale-raw #f)
       (define win-destroy-raw #f)
       (define win-info-raw #f)
       (define win-poll-raw #f)
       (define win-wake-raw #f)
       (define win-ime-raw #f)
       (define win-appearance-raw #f)
       (define win-cursor-raw #f)
       (define win-title-raw #f)
       (define win-bind-scene-raw #f)
       (define win-unbind-scene-raw #f)
       (define frame-submit-raw #f)
       (define readback-raw #f)
       (define clip-get-raw #f)
       (define clip-set-raw #f)
       (define layout-raw #f)
       (define scene-node-create-raw #f)
       (define scene-node-set-layout-raw #f)
       (define scene-node-set-meta-raw #f)
       (define image-create-raw #f)
       (define image-destroy-raw #f)
       (define scene-node-set-transform-raw #f)
       (define scene-node-set-style-raw #f)
       (define scene-node-set-text-raw #f)
       (define scene-node-set-custom-raw #f)
       (define scene-paint-raw #f)
       (define scene-node-add-child-raw #f)
       (define scene-node-remove-child-raw #f)
       (define scene-node-set-children-raw #f)
       (define scene-node-destroy-raw #f)
       (define scene-layout-raw #f)
       (define scene-hit-test-raw #f)
       (define scene-spring-raw #f)
       (define scene-spring-vel-raw #f)
       (define scene-osc-raw #f)
       (define scene-osc-stop-raw #f)
       (define scene-corner-style-raw #f)
       (define scene-tick-raw #f)
       (define scene-active-anims-raw #f)
       (define scene-measure-count-raw #f)
       (define scene-simulate-resize-raw #f)
       (define text-measure-raw #f)
       (define text-shape-raw #f)
       (define text-missing-glyphs-raw #f)
       (define text-begin-raw #f)
       (define path-tess-raw #f)
       (define icon-emit-raw #f)
       (define shader-compile-raw #f)
       (define shader-reload-raw #f)
       (define shader-destroy-raw #f)
       (define f32-bits-raw #f)
       (define bits-f32-raw #f)

       (define (ui-native-available?)
         (if loaded?
             #t
             (let ((path (native-library-path "npl_ui")))
               (if (not path)
                   #f
                   (let ((loaded (ffi-load-library path)))
                     (if (string? loaded)
                         #f
                         (begin
                           (set! win-create-raw (ffi-procedure "npl_ui_window_create" 3))
                           (set! headless-create-raw (ffi-procedure "npl_ui_headless_create" 2))
                           (set! headless-set-scale-raw (ffi-procedure "npl_ui_headless_set_scale" 2))
                           (set! win-destroy-raw (ffi-procedure "npl_ui_window_destroy" 1))
                           (set! win-info-raw (ffi-procedure "npl_ui_window_info" 2))
                           (set! win-poll-raw (ffi-procedure "npl_ui_window_poll" 4))
                           (set! win-wake-raw (ffi-procedure "npl_ui_window_wake" 1))
                           (set! win-ime-raw (ffi-procedure "npl_ui_window_set_ime_rect" 5))
                           (set! win-appearance-raw (ffi-procedure "npl_ui_window_set_appearance" 2))
                           (set! win-cursor-raw (ffi-procedure "npl_ui_window_set_cursor_ffi" 2))
                           (set! win-title-raw (ffi-procedure "npl_ui_window_title" 2))
                           (set! win-bind-scene-raw (ffi-procedure "npl_ui_window_bind_scene" 2))
                           (set! win-unbind-scene-raw (ffi-procedure "npl_ui_window_unbind_scene" 1))
                           (set! frame-submit-raw (ffi-procedure "npl_ui_frame_submit" 3))
                           (set! readback-raw (ffi-procedure "npl_ui_headless_readback" 2))
                           (set! clip-get-raw (ffi-procedure "npl_ui_clipboard_get" 2))
                           (set! clip-set-raw (ffi-procedure "npl_ui_clipboard_set" 2))
                           (set! layout-raw (ffi-procedure "npl_ui_layout_compute" 5))
                           (set! scene-node-create-raw (ffi-procedure "npl_ui_scene_node_create_ffi" 2))
                           (set! scene-node-set-layout-raw (ffi-procedure "npl_ui_scene_node_set_layout_ffi" 2))
                           (set! scene-node-set-meta-raw (ffi-procedure "npl_ui_scene_node_set_meta_ffi" 5))
                           (set! image-create-raw (ffi-procedure "npl_ui_image_create_ffi" 3))
                           (set! image-destroy-raw (ffi-procedure "npl_ui_image_destroy_ffi" 1))
                           (set! scene-node-set-transform-raw (ffi-procedure "npl_ui_scene_node_set_transform_ffi" 6))
                           (set! scene-node-set-style-raw (ffi-procedure "npl_ui_scene_node_set_style_ffi" 2))
                           (set! scene-node-set-text-raw (ffi-procedure "npl_ui_scene_node_set_text_ffi" 2))
                           (set! scene-node-set-custom-raw (ffi-procedure "npl_ui_scene_node_set_custom_draw_ffi" 2))
                           (set! scene-paint-raw (ffi-procedure "npl_ui_scene_paint_ffi" 6))
                           (set! scene-node-add-child-raw (ffi-procedure "npl_ui_scene_node_add_child_ffi" 2))
                           (set! scene-node-remove-child-raw (ffi-procedure "npl_ui_scene_node_remove_child_ffi" 2))
                           (set! scene-node-set-children-raw (ffi-procedure "npl_ui_scene_node_set_children_ffi" 2))
                           (set! scene-node-destroy-raw (ffi-procedure "npl_ui_scene_node_destroy_ffi" 1))
                           (set! scene-layout-raw (ffi-procedure "npl_ui_scene_layout_ffi" 6))
                           (set! scene-hit-test-raw (ffi-procedure "npl_ui_scene_hit_test_ffi" 3))
                           (set! scene-spring-raw (ffi-procedure "npl_ui_scene_animate_spring_ffi" 5))
                           (set! scene-spring-vel-raw (ffi-procedure "npl_ui_scene_animate_spring_vel_ffi" 7))
                           (set! scene-osc-raw (ffi-procedure "npl_ui_scene_oscillate_ffi" 6))
                           (set! scene-osc-stop-raw (ffi-procedure "npl_ui_scene_oscillate_stop_ffi" 2))
                           (set! scene-corner-style-raw (ffi-procedure "npl_ui_scene_set_corner_style_ffi" 1))
                           (set! scene-tick-raw (ffi-procedure "npl_ui_scene_tick_ffi" 1))
                           (set! scene-active-anims-raw (ffi-procedure "npl_ui_scene_active_anims_ffi" 1))
                           (set! scene-measure-count-raw (ffi-procedure "npl_ui_scene_text_measure_count" 1))
                           (set! scene-simulate-resize-raw (ffi-procedure "npl_ui_scene_simulate_resize" 3))
                           (set! text-measure-raw (ffi-procedure "npl_ui_text_measure" 7))
                           (set! text-shape-raw (ffi-procedure "npl_ui_text_shape" 8))
                           (set! text-missing-glyphs-raw (ffi-procedure "npl_ui_text_missing_glyphs_ffi" 2))
                           (set! text-begin-raw (ffi-procedure "npl_ui_text_begin_frame" 1))
                           (set! path-tess-raw (ffi-procedure "npl_ui_path_tessellate" 5))
                           (set! icon-emit-raw (ffi-procedure "npl_ui_icon_emit" 8))
                           (set! shader-compile-raw (ffi-procedure "npl_ui_shader_compile" 1))
                           (set! shader-reload-raw (ffi-procedure "npl_ui_shader_reload" 2))
                           (set! shader-destroy-raw (ffi-procedure "npl_ui_shader_destroy" 1))
                           (set! f32-bits-raw (ffi-procedure "npl_ui_f32_bits" 1))
                           (set! bits-f32-raw (ffi-procedure "npl_ui_bits_f32" 1))
                           (set! loaded? (and win-create-raw headless-create-raw
                                              frame-submit-raw layout-raw
                                              win-appearance-raw win-cursor-raw win-title-raw
                                              win-bind-scene-raw win-unbind-scene-raw
                                              text-begin-raw
                                              f32-bits-raw bits-f32-raw
                                              scene-node-create-raw scene-node-set-transform-raw scene-node-set-style-raw
                                              image-create-raw image-destroy-raw
                                              scene-node-set-text-raw scene-node-set-custom-raw
                                              scene-paint-raw
                                              scene-layout-raw scene-simulate-resize-raw
                                              scene-hit-test-raw scene-tick-raw
                                              scene-spring-vel-raw
                                              scene-corner-style-raw
                                              text-measure-raw text-shape-raw
                                              path-tess-raw icon-emit-raw
                                              shader-compile-raw shader-reload-raw
                                              shader-destroy-raw #t))
                           loaded?))))))))))

  (begin
    (define (require-ui-native!)
      (if (not (ui-native-available?))
          (error "npl-ui native library (libnpl_ui) not built or not found")))

    ;; The C branch avoids the log/expt IEEE-754 derivation used for the pure
    ;; fallback.  Keep the wrappers here so they see the cond-expand bindings.
    (define (f32->bits x)
      (if (ui-native-available?)
          (f32-bits-raw x)
          (scheme-f32->bits x)))

    (define (bits->f32 u)
      (if (ui-native-available?)
          (bits-f32-raw u)
          (scheme-bits->f32 u)))

    (define (bv-set-f32-le! bv off x)
      (bv-set-u32-le! bv off (f32->bits x)))

    (define (bv-ref-f32-le bv off)
      (bits->f32 (bv-ref-u32-le bv off)))

    (define (ui-window-create title width height)
      (require-ui-native!)
      (win-create-raw title width height))

    (define (ui-headless-create width height)
      (require-ui-native!)
      (headless-create-raw width height))
    (define (ui-headless-set-scale handle scale)
      (require-ui-native!)
      (headless-set-scale-raw handle scale))

    (define (ui-window-destroy handle)
      (require-ui-native!)
      (win-destroy-raw handle))

    (define (ui-window-info handle out-bv)
      (require-ui-native!)
      (win-info-raw handle out-bv))

    (define (ui-window-poll handle timeout-ms events-bv text-bv)
      (require-ui-native!)
      (win-poll-raw handle timeout-ms events-bv text-bv))

    (define (ui-window-wake handle)
      (require-ui-native!)
      (win-wake-raw handle))

    (define (ui-window-set-ime-rect handle x y w h)
      (require-ui-native!)
      (win-ime-raw handle x y w h))

    (define (ui-window-set-appearance handle mode)
      (require-ui-native!)
      (win-appearance-raw handle mode))

    ;; Cursor protocol: default / pointer / text / ew-resize / ns-resize /
    ;; crosshair.  Symbols are mapped here so callers never pass raw ids.
    (define (cursor-id cursor)
      (cond ((eq? cursor 'default) 0)
            ((eq? cursor 'pointer) 1)
            ((eq? cursor 'text) 2)
            ((eq? cursor 'ew-resize) 3)
            ((eq? cursor 'ns-resize) 4)
            ((eq? cursor 'crosshair) 5)
            (else (error "ui-window-set-cursor: unknown cursor" cursor))))

    (define (ui-window-set-cursor handle cursor)
      (require-ui-native!)
      (win-cursor-raw handle (cursor-id cursor)))

    (define (ui-window-bind-scene handle root)
      (require-ui-native!)
      (win-bind-scene-raw handle root))
    (define (ui-window-unbind-scene handle)
      (require-ui-native!)
      (win-unbind-scene-raw handle))

    (define (ui-window-title handle)
      (require-ui-native!)
      (let ((buf (make-bytevector 1024)))
        (let ((n (win-title-raw handle buf)))
          (if (<= n 0) "" (utf8->string (bytevector-copy buf 0 n))))))

    (define (ui-text-begin-frame)
      (require-ui-native!)
      (text-begin-raw 0))

    ;; Tessellate a path command bytevector into 16-byte path vertices.
    ;; Returns the vertex count, or -1 when the command stream is invalid or
    ;; the caller's output buffer is too small.
    (define (ui-path-tessellate cmds color-rgba stroke-width fill? out-bv)
      (require-ui-native!)
      (path-tess-raw cmds color-rgba stroke-width (if fill? 1 0) out-bv))

    ;; Tessellate a Lucide icon id into path vertices for the given box.
    (define (ui-icon-emit icon-id x y w h color-rgba stroke out-bv)
      (require-ui-native!)
      (icon-emit-raw icon-id x y w h color-rgba stroke out-bv))

    ;; Compile a user fragment `fn npl_material(in: MaterialIn) -> vec4<f32>`.
    ;; Returns a positive material id, or a diagnostic string on failure.
    (define (ui-shader-compile source)
      (require-ui-native!)
      (shader-compile-raw source))

    ;; Rebuild a material with new source.  Returns 0, or a diagnostic string;
    ;; the previous pipeline keeps rendering when compilation fails.
    (define (ui-shader-reload! material-id source)
      (require-ui-native!)
      (shader-reload-raw material-id source))

    (define (ui-shader-destroy! material-id)
      (require-ui-native!)
      (shader-destroy-raw material-id))

    (define (ui-scene-node-create id kind)
      (require-ui-native!)
      (scene-node-create-raw id kind))
    (define (ui-scene-node-set-layout id spec)
      (require-ui-native!)
      (scene-node-set-layout-raw id spec))
    (define (ui-scene-node-set-meta id kind clip sx sy)
      (require-ui-native!)
      (scene-node-set-meta-raw id kind clip sx sy))
    (define (ui-image-create width height rgba)
      (require-ui-native!)
      (image-create-raw width height rgba))
    (define (ui-image-destroy id)
      (require-ui-native!)
      (image-destroy-raw id))
    (define (ui-scene-node-set-transform id tx ty sx sy op)
      (require-ui-native!)
      (scene-node-set-transform-raw id tx ty sx sy op))
    (define (ui-scene-node-set-style id style)
      (require-ui-native!)
      (scene-node-set-style-raw id style))
    (define (ui-scene-node-set-text id text)
      (require-ui-native!)
      (scene-node-set-text-raw id text))
    (define (ui-scene-node-set-custom-draw id draw)
      (require-ui-native!)
      (scene-node-set-custom-raw id draw))
    (define (ui-scene-paint root r g b scale out)
      (require-ui-native!)
      (scene-paint-raw root r g b scale out))
    (define (ui-scene-node-add-child p c)
      (require-ui-native!)
      (scene-node-add-child-raw p c))
    (define (ui-scene-node-remove-child p c)
      (require-ui-native!)
      (scene-node-remove-child-raw p c))
    (define (ui-scene-node-set-children p kids)
      (require-ui-native!)
      (scene-node-set-children-raw p kids))
    (define (ui-scene-node-destroy id)
      (require-ui-native!)
      (scene-node-destroy-raw id))
    (define (ui-scene-layout root w h handles rects xf)
      (require-ui-native!)
      (scene-layout-raw root w h handles rects xf))
    (define (ui-scene-hit-test root x y)
      (require-ui-native!)
      (scene-hit-test-raw root x y))
    (define (ui-scene-animate-spring id ch target k d)
      (require-ui-native!)
      (scene-spring-raw id ch target k d))
    (define (ui-scene-animate-spring-vel id ch pos vel target k d)
      (require-ui-native!)
      (scene-spring-vel-raw id ch pos vel target k d))
    (define (ui-scene-oscillate id ch base amp freq phase)
      (require-ui-native!)
      (scene-osc-raw id ch base amp freq phase))
    (define (ui-scene-oscillate-stop id ch)
      (require-ui-native!)
      (scene-osc-stop-raw id ch))
    (define (ui-scene-set-corner-style corner)
      (require-ui-native!)
      (scene-corner-style-raw corner))
    (define (ui-scene-tick dt)
      (require-ui-native!)
      (scene-tick-raw dt))
    (define (ui-scene-active-anims)
      (require-ui-native!)
      (scene-active-anims-raw 0))
    (define (ui-scene-text-measure-count)
      (require-ui-native!)
      (scene-measure-count-raw 0))
    (define (ui-scene-simulate-resize w h scale)
      (require-ui-native!)
      (scene-simulate-resize-raw w h scale))

    (define (ui-frame-submit handle cmd-bv cmd-len)
      (require-ui-native!)
      (frame-submit-raw handle cmd-bv cmd-len))

    (define (ui-headless-readback handle out-rgba-bv)
      (require-ui-native!)
      (readback-raw handle out-rgba-bv))

    (define (ui-clipboard-get handle)
      (require-ui-native!)
      (let* ((buf (make-bytevector 65536))
             (n (clip-get-raw handle buf)))
        (if (<= n 0) "" (utf8->string (bytevector-copy buf 0 n)))))

    (define (ui-clipboard-set handle text)
      (require-ui-native!)
      (clip-set-raw handle (string->utf8 text)))

    (define (ui-layout-compute nodes-bv count root-w root-h out-rects-bv)
      (require-ui-native!)
      (layout-raw nodes-bv count root-w root-h out-rects-bv))

    (define (ui-text-measure text font-size weight max-width . opt-family)
      (require-ui-native!)
      (let* ((utf8 (if (bytevector? text) text (string->utf8 text)))
             (family (if (null? opt-family) 0 (car opt-family)))
             (out (make-bytevector 16))
             (rc (text-measure-raw utf8 font-size weight max-width
                                   (ui-scale-factor) family out)))
        (if (< rc 0)
            (values 0.0 0.0 0.0 0.0)
            (values (bv-ref-f32-le out 0)
                    (bv-ref-f32-le out 4)
                    (bv-ref-f32-le out 8)
                    (bv-ref-f32-le out 12)))))

    (define (ui-text-missing-glyphs text family)
      (require-ui-native!)
      (text-missing-glyphs-raw
        (if (bytevector? text) text (string->utf8 text)) family))

    (define (ui-text-shape text font-size weight max-width out-glyphs-bv
                           . opt-wrap-mode)
      (require-ui-native!)
      (let* ((utf8 (if (bytevector? text) text (string->utf8 text)))
             (wrap (if (null? opt-wrap-mode) 0 (car opt-wrap-mode)))
             (family (if (and (pair? opt-wrap-mode) (pair? (cdr opt-wrap-mode)))
                         (cadr opt-wrap-mode) 0)))
        (text-shape-raw utf8 font-size weight max-width
                        (ui-scale-factor) wrap family out-glyphs-bv)))))
