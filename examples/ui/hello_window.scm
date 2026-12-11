;; Minimal interactive npl-ui window; fast start, no big data.
;; Build (Windows):  cd build-win\bin ; .\nplc.exe --native=shared ..\..\examples\ui\hello_window.scm -o hello_window.exe
;; Run:              .\hello_window.exe
(import (scheme base)
        (scheme file)
        (scheme process-context)
        (scheme write)
        (npl ui))

(define (hello-app)
  (let ((count (make-signal 0))
        (name (make-text-buffer "NPL")))
    `(box (flex 1 direction column bg ,(lambda () (theme-token 'bg)))

       ;; Immersive title bar: one solid surface, no nested card borders.
       (box (height 54 direction row align center gap 12 padding (0 16)
              bg ,(lambda () (theme-token 'surface-alt))
              border-width 1.0
              border-color ,(lambda () (theme-token 'border)))
         (box (width 28 height 28 radius 8 align center justify center
                bg ,(lambda () (theme-token 'accent)))
           (text (font-size 15.0 weight 800 color #xFFFFFFFF) "H"))
         (box (direction column gap 1)
           (text (font-size 15.0 weight 700 color ,(lambda () (theme-token 'text)))
                 "Hello Window")
           (text (font-size 11.0 wrap none color ,(lambda () (theme-token 'text-muted)))
                 "wgpu-native · 120Hz · NPL"))
         (box (flex 1))
         ,(ui-button "Toggle theme" (lambda (_) (toggle-theme!)) 'secondary 'sm))

       ;; Seamless content panel.
       (box (flex 1 direction column align center justify center gap 16 padding 24)
         (box (width 440 direction column gap 14 padding 22
                radius ,(lambda () (theme-token 'radius-lg 14.0))
                bg ,(lambda () (theme-token 'surface))
                shadow-color #x00000055 shadow-blur 24.0)
           (text (font-size 28.0 weight 800
                  color ,(lambda () (theme-token 'text)))
                 "Hello, npl-ui")
           (text (font-size 13.0 color ,(lambda () (theme-token 'text-muted)))
                 "Click the button, type a name, switch theme.")

           (text (font-size 44.0 weight 800
                  color ,(lambda () (theme-token 'accent)))
                 ,(lambda () (number->string (signal-get count))))

           (box (direction row gap 10)
             ,(ui-button "Click me"
                         (lambda (_)
                           (signal-update! count (lambda (n) (+ n 1))))
                         'primary)
             ,(ui-button "Reset"
                         (lambda (_) (signal-set! count 0))
                         'secondary)
             ,(ui-button "Theme"
                         (lambda (_) (toggle-theme!))
                         'ghost))

           (box (direction column gap 5)
             (text (font-size 11.0 weight 700
                    color ,(lambda () (theme-token 'text-muted)))
                   "NAME · IME READY")
             ,(ui-text-input name "Type here"))

           (box (width 396.0 direction row align center
                  padding (10 12) radius 8.0
                  bg ,(lambda () (theme-token 'surface-alt)))
             (text (font-size 12.0 color ,(lambda () (theme-token 'text-muted)))
                   "Greeting")
             (box (flex 1))
             (text (font-size 14.0 weight 700
                    color ,(lambda () (theme-token 'accent)))
                   ,(lambda () (string-append "Hello, " (text-buffer-text name) "!")))))

         (text (font-size 11.0 color ,(lambda () (theme-token 'text-muted)))
               "SPACE / ENTER activates · click count updates the frame immediately")))))

(let ((args (command-line)))
  (if (and (pair? (cdr args))
           (or (string=? (cadr args) "--headless-ppm")
               (string=? (cadr args) "--headless-ppm-2x")))
      (let* ((scale (if (string=? (cadr args) "--headless-ppm-2x") 2 1))
             (out-path (if (pair? (cddr args)) (list-ref args 2) "hello_window.ppm"))
             (pw (* 640 scale))
             (ph (* 420 scale))
             (rgba (ui-run-headless-frame 640 420 hello-app (inexact scale))))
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
      (ui-run "NPL Hello Window" 640 420 hello-app)))
