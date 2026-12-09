;; Phase 5 Showcase App 2: Multi-Tab Code / Markdown Editor
;;
;; Features demonstrated:
;;   - File explorer tree (ui-tree-view) + multi-tab workspace (ui-tabs)
;;   - Multi-line UTF-8 / CJK / IME text buffer with Undo/Redo & live line:col status
;;   - Reactive live preview pane & Toast notifications (ui-toast)
;;   - Instant Dark/Light Theme switching via SRFI 226 Parameters + Signals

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
                  ("docs" (("README.md"))))))

    `(box (direction column flex 1 padding 12 gap 10
           bg ,(lambda () (theme-token 'bg)))
       ;; Top toolbar
       (box (direction row justify space-between align center
             padding (8 14) radius 8.0
             bg ,(lambda () (theme-token 'surface))
             border-width 1.0 border-color ,(lambda () (theme-token 'border)))
         (text (font-size 17.0 weight 700 color ,(lambda () (theme-token 'text)))
               "NPL Studio — Code & Markdown Editor")
         (box (direction row gap 8)
           ,(ui-button "Undo" (lambda (_) (text-buffer-undo! (untrack (lambda () (signal-get active-buf))))) 'secondary)
           ,(ui-button "Redo" (lambda (_) (text-buffer-redo! (untrack (lambda () (signal-get active-buf))))) 'secondary)
           ,(ui-button "Save" (lambda (_) (signal-set! toast-msg "Saved buffer successfully!")) 'primary)
           ,(ui-button "Theme" (lambda (_) (toggle-theme!)) 'secondary)))

       ;; Split pane: File tree (left) + Tabbed Editor & Preview (right)
       ,(ui-split-pane
          `(box (direction column gap 6 padding 10 radius 8.0 flex 1
                 bg ,(lambda () (theme-token 'surface))
                 border-width 1.0 border-color ,(lambda () (theme-token 'border)))
             (text (font-size 13.0 weight 700 color ,(lambda () (theme-token 'text-muted)))
                   "EXPLORER")
             ,(ui-tree-view files
                (lambda (name)
                  (if (string=? name "README.md")
                      (signal-set! active-tab 1)
                      (signal-set! active-tab 0)))))
          (ui-split-pane
            (ui-tabs
              (list
                (cons "main.scm" (lambda () (ui-text-area buf-main "Write NPL Scheme...")))
                (cons "README.md" (lambda () (ui-text-area buf-readme "Write Markdown..."))))
              active-tab)
            `(box (direction column gap 8 padding 14 radius 8.0 flex 1
                   bg ,(lambda () (theme-token 'surface))
                   border-width 1.0 border-color ,(lambda () (theme-token 'border)))
               (text (font-size 14.0 weight 700 color ,(lambda () (theme-token 'accent)))
                     "Live Outline & Buffer Metrics")
               (text (font-size 13.0 color ,(lambda () (theme-token 'text)))
                     ,(lambda ()
                        (let* ((tb (signal-get active-buf))
                               (lines (text-buffer-lines tb)))
                          (string-append "Lines: " (number->string (length lines))
                                         "   |   Chars: " (number->string (string-length (text-buffer-text tb)))))))
               (box (padding 10 radius 6.0 flex 1
                     bg ,(lambda () (theme-token 'surface-alt)))
                 (text (font-size 13.0 color ,(lambda () (theme-token 'text)))
                       ,(lambda () (text-buffer-text (signal-get active-buf))))))
            0.58)
          0.24)

       ;; Status bar
       (box (direction row justify space-between padding (6 12) radius 6.0
             bg ,(lambda () (theme-token 'surface-alt)))
         (text (font-size 12.0 color ,(lambda () (theme-token 'text-muted)))
               ,(lambda ()
                  (let ((tb (signal-get active-buf)))
                    (let-values (((ln col) (text-buffer-cursor-line-col tb)))
                      (string-append "Ln " (number->string (+ ln 1))
                                     ", Col " (number->string (+ col 1))
                                     "   |   UTF-8   |   IME Ready")))))
         (text (font-size 12.0 color ,(lambda () (theme-token 'success)))
               "wgpu-native 120Hz"))

       ,(ui-toast toast-msg))))

(let ((args (command-line)))
  (if (and (pair? (cdr args)) (string=? (cadr args) "--headless-ppm"))
      (let* ((out-path (if (pair? (cddr args)) (list-ref args 2) "code_editor.ppm"))
             (w 1024) (h 640)
             (rgba (ui-run-headless-frame w h code-editor-app)))
        (let ((port (open-binary-output-file out-path)))
          (write-bytevector (string->utf8 (string-append "P6\n" (number->string w) " "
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
          (close-port port))
        (display "Wrote headless render to ") (display out-path) (newline))
      (ui-run "NPL Studio — Code & Markdown Editor" 1024 640 code-editor-app)))
