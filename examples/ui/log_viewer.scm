;; Phase 5 Showcase App 1: Real-Time 100,000-Row Log / JSON Viewer
;;
;; Features demonstrated:
;;   - 100,000 structured JSON log rows in O(visible) virtual-list
;;   - Reactive severity filter (ALL / INFO / WARN / ERROR) + live text search
;;   - Background virtual thread async log stream (ui-spawn-async + ui-window-wake)
;;   - Split-pane detail inspector + Dogfooded DevTools Inspector + Dark/Light theme
;;
;; Interactive run (Windows):
;;   $env:NPL_NATIVE_PATH="build-win\lib\npl\native"
;;   .\build-win\bin\npli.exe --stdlib-root lib examples/ui/log_viewer.scm
;; Interactive run (WSL / Linux):
;;   NPL_NATIVE_PATH=build-wsl/lib/npl/native ./build-wsl/bin/npli --stdlib-root lib examples/ui/log_viewer.scm

(import (scheme base)
        (scheme char)
        (scheme file)
        (scheme process-context)
        (scheme write)
        (npl ui)
        (npl ui text-edit)
        (npl ui inspector)
        (npl ui async))

(define (string-contains-ci? hay needle)
  (let ((hlen (string-length hay))
        (nlen (string-length needle)))
    (cond
      ((= nlen 0) #t)
      ((> nlen hlen) #f)
      (else
       (let loop ((i 0))
         (cond
           ((> (+ i nlen) hlen) #f)
           ((let inner ((j 0))
              (cond
                ((= j nlen) #t)
                ((char=? (char-downcase (string-ref hay (+ i j)))
                         (char-downcase (string-ref needle j)))
                 (inner (+ j 1)))
                (else #f)))
            #t)
           (else (loop (+ i 1)))))))))

(define (make-log-entry seq)
  (let* ((lvl (cond
                ((= (modulo seq 17) 0) "ERROR")
                ((= (modulo seq 5) 0) "WARN ")
                (else "INFO ")))
         (svc (vector-ref #("gpu-submit" "io-poller" "gc-nursery" "http-pool" "layout")
                          (modulo seq 5)))
         (ms (+ 1 (modulo (* seq 7) 14))))
    (list seq lvl svc
          (string-append "{\"seq\":" (number->string seq)
                         ",\"level\":\"" lvl
                         "\",\"service\":\"" svc
                         "\",\"frame_ms\":" (number->string ms) "}"))))

(define (make-initial-logs n)
  (let ((v (make-vector n '())))
    (let loop ((i 0))
      (if (< i n)
          (begin
            (vector-set! v i (make-log-entry i))
            (loop (+ i 1)))))
    v))

(define (level-color lvl)
  (cond
    ((string=? lvl "ERROR") (theme-token 'danger))
    ((string=? lvl "WARN ") (theme-token 'warning))
    (else (theme-token 'success))))

(define (log-viewer-app)
  (let* ((base-logs (make-initial-logs 100000))
         (live-extra (make-signal '()))
         (severity-sig (make-signal "ALL"))
         (filter-buf (make-text-buffer ""))
         (selected-entry (make-signal (vector-ref base-logs 0)))
         (streaming? (make-signal #f))
         (inspector-open (make-signal #t))
         (stats (make-inspector-stats))
         (visible-logs
          (make-computed
            (lambda ()
              (let ((sev (signal-get severity-sig))
                    (q (text-buffer-text filter-buf))
                    (extra (signal-get live-extra)))
                (if (and (string=? sev "ALL") (= (string-length q) 0) (null? extra))
                    base-logs
                    ;; Filter live stream + first 2000 rows for snappy search
                    (let loop ((i 0) (acc extra))
                      (if (>= i 2000)
                          (list->vector (reverse acc))
                          (let* ((e (vector-ref base-logs i))
                                 (lvl (cadr e))
                                 (json (list-ref e 3)))
                            (if (and (or (string=? sev "ALL")
                                         (string-contains-ci? lvl sev))
                                     (string-contains-ci? json q))
                                (loop (+ i 1) (cons e acc))
                                (loop (+ i 1) acc))))))))))
         (seq-counter 100000))

    (define (spawn-stream-tick!)
      (if (untrack (lambda () (signal-get streaming?)))
          (ui-spawn-async
            (lambda ()
              ;; Simulate async background log arrival
              (set! seq-counter (+ seq-counter 1))
              (make-log-entry seq-counter))
            (lambda (entry)
              (signal-update! live-extra (lambda (xs) (cons entry xs)))
              (signal-set! selected-entry entry)))))

    `(box (direction column flex 1 padding 16 gap 10
           bg ,(lambda () (theme-token 'bg)))
       ;; Header bar
       (box (direction row justify space-between align center gap 8
             padding (10 14) radius 8.0
             bg ,(lambda () (theme-token 'surface))
             border-width 1.0 border-color ,(lambda () (theme-token 'border)))
         (box (direction column gap 2)
           (text (font-size 18.0 weight 700 color ,(lambda () (theme-token 'text)))
                 "NPL UI — 100k Real-Time Log / JSON Viewer")
           (text (font-size 12.0 color ,(lambda () (theme-token 'text-muted)))
                 ,(lambda ()
                    (let ((v (signal-get visible-logs)))
                      (string-append "Showing " (number->string (vector-length v))
                                     " rows (VirtualList O(visible) GPU batch)")))))
         (box (direction row gap 8)
           ,(ui-button (lambda () (if (signal-get streaming?) "Stream: ON" "Push Async Log"))
                       (lambda (_)
                         (signal-set! streaming? #t)
                         (spawn-stream-tick!))
                       'primary)
           ,(ui-button "Inspector" (lambda (_) (signal-update! inspector-open not)) 'secondary)
           ,(ui-button "Theme" (lambda (_) (toggle-theme!)) 'secondary)))

       ;; Filter toolbar
       (box (direction row gap 8 align center)
         (box (flex 1) ,(ui-text-input filter-buf "Search JSON payload or service..."))
         ,(ui-button "ALL" (lambda (_) (signal-set! severity-sig "ALL")) 'secondary)
         ,(ui-button "INFO" (lambda (_) (signal-set! severity-sig "INFO")) 'secondary)
         ,(ui-button "WARN" (lambda (_) (signal-set! severity-sig "WARN")) 'secondary)
         ,(ui-button "ERROR" (lambda (_) (signal-set! severity-sig "ERROR")) 'secondary))

       ;; Main split pane: VirtualList (left) + JSON Detail Inspector (right)
       ,(ui-split-pane
          (virtual-list visible-logs 28.0 460.0
            (lambda (idx entry)
              (let ((seq (car entry))
                    (lvl (cadr entry))
                    (svc (list-ref entry 2))
                    (json (list-ref entry 3)))
                `(box (direction row padding (5 10) gap 10 flex 1 align center
                       bg ,(lambda ()
                             (if (= (modulo idx 2) 0)
                                 (theme-token 'surface)
                                 (theme-token 'surface-alt)))
                       on-click ,(lambda (_) (signal-set! selected-entry entry) 'stop))
                   (box (width 64)
                     (text (font-size 12.0 wrap none
                            color ,(lambda () (theme-token 'text-muted)))
                           ,(string-append "#" (number->string seq))))
                   (box (width 64)
                     (text (font-size 12.0 weight 700 wrap none
                            color ,(lambda () (level-color lvl)))
                           ,lvl))
                   (box (width 96)
                     (text (font-size 12.0 wrap none
                            color ,(lambda () (theme-token 'accent)))
                           ,svc))
                   (box (flex 1)
                     (text (font-size 12.0 flex 1 wrap none
                            color ,(lambda () (theme-token 'text)))
                           ,json))))))
          `(box (direction column gap 10 padding 14 radius 8.0 flex 1
                 bg ,(lambda () (theme-token 'surface))
                 border-width 1.0 border-color ,(lambda () (theme-token 'border)))
             (text (font-size 15.0 weight 700 color ,(lambda () (theme-token 'text)))
                   "Selected Event Inspector")
             (text (font-size 13.0 color ,(lambda () (theme-token 'accent)))
                   ,(lambda ()
                      (let ((e (signal-get selected-entry)))
                        (string-append "Service: " (list-ref e 2) "  |  Level: " (cadr e)))))
             (box (padding 10 radius 6.0 flex 1
                   bg ,(lambda () (theme-token 'surface-alt)))
               (text (font-size 13.0 color ,(lambda () (theme-token 'text)))
                     ,(lambda () (list-ref (signal-get selected-entry) 3)))))
          0.68)

       ,(ui-inspector-overlay inspector-open stats))))

(let ((args (command-line)))
  (if (and (pair? (cdr args)) (string=? (cadr args) "--headless-ppm"))
      (let* ((out-path (if (pair? (cddr args)) (list-ref args 2) "log_viewer.ppm"))
             (w 960) (h 640)
             (rgba (ui-run-headless-frame w h log-viewer-app)))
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
      (ui-run "NPL Log Viewer (100k VirtualList)" 960 640 log-viewer-app)))
