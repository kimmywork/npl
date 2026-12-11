;; Phase 5 Showcase App 2: Multi-Tab Code / Markdown Editor
;;
;; Demonstrates ui-tree-view + multi-tab workspace + multi-line IME buffers,
;; undo/redo, live metrics, split preview and toast notifications.

(import (scheme base)
        (scheme char)
        (scheme file)
        (scheme process-context)
        (scheme write)
        (npl ui)
        (npl ui text-edit))

(define (code-editor-app)
  (let* ((active-tab (make-signal 0))
         (buf-main
          (make-text-buffer
            "(import (npl ui))\n\n(define (greet name)\n  (string-append \"你好, \" name \"!\"))\n\n;; 120Hz GPU UI in pure NPL Scheme"
            #t))
         (buf-readme
          (make-text-buffer
            "# NPL GPU UI Framework\n\n- Zero-VDOM Push-Pull Signals (SRFI 226)\n- Lean 4 Verified Glitch-Free DAG\n- wgpu-native 2D SDF Uber-Shader\n- Native Win32 / X11 / AppKit + CJK IME"
            #t))
         (active-buf
          (make-computed
            (lambda ()
              (if (= (signal-get active-tab) 0) buf-main buf-readme))))
         (toast-msg (make-signal ""))
         (files '(("lib" (("npl/ui.sld") ("npl/ui/signal.sld") ("npl/ui/scene.sld")))
                  ("examples" (("log_viewer.scm") ("code_editor.scm")))
                  ("docs" (("README.md")))))
         (explorer
          `(box (direction column gap 8 padding (12 10) flex 1
                 bg ,(lambda () (theme-token 'surface)))
             (text (font-size 11.0 weight 700
                    color ,(lambda () (theme-token 'text-muted)))
                   "EXPLORER")
             ,(ui-tree-view files
                (lambda (name)
                  (if (string=? name "README.md")
                      (signal-set! active-tab 1)
                      (signal-set! active-tab 0))))))
         (preview
          `(box (direction column gap 8 padding 14 flex 1
                 bg ,(lambda () (theme-token 'surface)))
             (text (font-size 12.0 weight 700
                    color ,(lambda () (theme-token 'accent)))
                   "LIVE BUFFER METRICS")
             (text (font-size 12.0 wrap none
                    color ,(lambda () (theme-token 'text)))
                   ,(lambda ()
                      (let* ((tb (signal-get active-buf))
                             (lines (text-buffer-lines tb)))
                        (string-append "Lines " (number->string (length lines))
                                       " · Chars "
                                       (number->string
                                         (string-length (text-buffer-text tb)))))))
             (box (padding 10 radius 6.0 flex 1 clip #t
                    bg ,(lambda () (theme-token 'surface-alt)))
               (text (font-size 12.0 color ,(lambda () (theme-token 'text)))
                     ,(lambda () (text-buffer-text (signal-get active-buf)))))
             (text (font-size 11.0 wrap none
                    color ,(lambda () (theme-token 'text-muted)))
                   "Outline updates as you type · undo/redo is live")))
         (editor
          (ui-tabs
            (list
              (cons "main.scm"
                    (lambda () (ui-text-area buf-main "Write NPL Scheme...")))
              (cons "README.md"
                    (lambda () (ui-text-area buf-readme "Write Markdown..."))))
            active-tab))
         (editor-preview
          (ui-split-pane editor preview 0.62))
         (workspace
          (ui-split-pane explorer editor-preview 0.22)))

    `(box (direction column flex 1 bg ,(lambda () (theme-token 'bg)))

       ;; Immersive title bar.
       (box (height 54 direction row align center gap 12 padding (0 14)
              bg ,(lambda () (theme-token 'surface-alt))
              border-width 1.0
              border-color ,(lambda () (theme-token 'border)))
         (box (width 28 height 28 radius 8 align center justify center
                bg ,(lambda () (theme-token 'accent)))
           (text (font-size 14.0 weight 800 color #xFFFFFFFF) "C"))
         (box (direction column gap 1)
           (text (font-size 15.0 weight 700 wrap none
                  color ,(lambda () (theme-token 'text)))
                 "Code & Markdown Editor")
           (text (font-size 11.0 wrap none
                  color ,(lambda () (theme-token 'text-muted)))
                 "NPL · UTF-8 · IME ready"))
         (box (flex 1))
         ,(ui-button "Undo"
                     (lambda (_)
                       (text-buffer-undo! (untrack (lambda () (signal-get active-buf)))))
                     'secondary 'sm)
         ,(ui-button "Redo"
                     (lambda (_)
                       (text-buffer-redo! (untrack (lambda () (signal-get active-buf)))))
                     'secondary 'sm)
         ,(ui-button "Save"
                     (lambda (_) (signal-set! toast-msg "Saved buffer successfully!"))
                     'primary 'sm)
         ,(ui-button "Theme" (lambda (_) (toggle-theme!)) 'secondary 'sm))

       ;; Seamless split workspace (no nested card borders).
       (box (flex 1 direction row clip #t)
         ,workspace)

       ;; Status bar.
       (box (height 26 direction row align center gap 10 padding (0 14)
              bg ,(lambda () (theme-token 'surface-alt))
              border-width 1.0
              border-color ,(lambda () (theme-token 'border)))
         (box (width 6 height 6 radius 3
                bg ,(lambda () (theme-token 'success))))
         (text (font-size 11.0 wrap none
                color ,(lambda () (theme-token 'text-muted)))
               ,(lambda ()
                  (let ((tb (signal-get active-buf)))
                    (let-values (((ln col) (text-buffer-cursor-line-col tb)))
                      (string-append "Ln " (number->string (+ ln 1))
                                     ", Col " (number->string (+ col 1))
                                     " · UTF-8 · IME ready")))))
         (box (flex 1))
         (text (font-size 11.0 wrap none
                color ,(lambda () (theme-token 'success)))
               "wgpu-native · 120Hz"))

       ,(ui-toast toast-msg))))

(let ((args (command-line)))
  (if (and (pair? (cdr args))
           (or (string=? (cadr args) "--headless-ppm")
               (string=? (cadr args) "--headless-ppm-2x")))
      (let* ((scale (if (string=? (cadr args) "--headless-ppm-2x") 2 1))
             (out-path (if (pair? (cddr args)) (list-ref args 2) "code_editor.ppm"))
             (pw (* 1024 scale))
             (ph (* 640 scale))
             (rgba (ui-run-headless-frame 1024 640 code-editor-app (inexact scale))))
        (let ((port (open-binary-output-file out-path)))
          (write-bytevector
            (string->utf8 (string-append "P6\n" (number->string pw) " "
                                         (number->string ph) "\n255\n")) port)
          (let ((rgb (make-bytevector (* pw ph 3) 0)))
            (let loop ((i 0) (j 0))
              (if (< i (* pw ph 4))
                  (begin
                    (bytevector-u8-set! rgb j (bytevector-u8-ref rgba i))
                    (bytevector-u8-set! rgb (+ j 1) (bytevector-u8-ref rgba (+ i 1)))
                    (bytevector-u8-set! rgb (+ j 2) (bytevector-u8-ref rgba (+ i 2)))
                    (loop (+ i 4) (+ j 3)))))
            (write-bytevector rgb port))
          (close-port port))
        (display "Wrote headless render to ") (display out-path) (newline))
      (ui-run "NPL Studio — Code & Markdown Editor" 1024 640 code-editor-app)))
