;; Minimal interactive npl-ui window; fast start, no big data.
;; Build (Windows):  cd build-win\bin ; .\nplc.exe --native=shared ..\..\examples\ui\hello_window.scm -o hello_window.exe
;; Run:              .\hello_window.exe
(import (scheme base)
        (npl ui))

(define (hello-app)
  (let ((count (make-signal 0))
        (name (make-text-buffer "NPL")))
    `(box (direction column flex 1 padding 24 gap 14
           bg ,(lambda () (theme-token 'bg)))
       (text (font-size 22.0 weight 700 color ,(lambda () (theme-token 'text)))
             "Hello, npl-ui (wgpu-native)")
       (text (font-size 16.0 color ,(lambda () (theme-token 'text-muted)))
             ,(lambda () (string-append "Clicked " (number->string (signal-get count)) " times")))
       (box (direction row gap 10)
         ,(ui-button "Click me" (lambda (_) (signal-update! count (lambda (n) (+ n 1)))))
         ,(ui-button "Reset" (lambda (_) (signal-set! count 0)) 'secondary)
         ,(ui-button "Toggle theme" (lambda (_) (toggle-theme!)) 'secondary))
       (box (width 320) ,(ui-text-input name "Type here (IME works)"))
       (text (font-size 16.0 color ,(lambda () (theme-token 'accent)))
             ,(lambda () (string-append "Hello, " (text-buffer-text name) "!"))))))

(ui-run "NPL Hello Window" 640 400 hello-app)
