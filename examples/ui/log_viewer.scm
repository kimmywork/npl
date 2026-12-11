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
        (npl ui async)
        (npl thread virtual))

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
  (let* ((base-count 100000)
         (live-extra (make-signal '()))
         (severity-sig (make-signal "ALL"))
         (filter-buf (make-text-buffer ""))
         (selected-entry (make-signal (make-log-entry 0)))
         (streaming? (make-signal #f))
         (inspector-open (make-signal #t))
         (stats (make-inspector-stats))
         (matched-sig (make-signal #f))
         (filter-gen (make-signal 0))
         (visible-count
          (make-computed
            (lambda ()
              (let ((m (signal-get matched-sig)))
                (if m (vector-length m)
                    (+ base-count (length (signal-get live-extra))))))))
         (seq-counter 100000)
         (gen-counter 0))

    (define (bump-generation!)
      (set! gen-counter (+ gen-counter 1))
      (signal-set! filter-gen gen-counter)
      gen-counter)

    (define (show-all!)
      (bump-generation!)
      (signal-set! matched-sig #f))

    ;; Background index scan; the UI keeps rendering the lazy view while this
    ;; runs.  Chunks yield so the main loop stays responsive.
    (define (start-filter! sev q)
      (let ((gen (bump-generation!)))
        (signal-set! matched-sig (vector))
        (ui-spawn-async
          (lambda ()
            (let loop ((i 0) (acc '()))
              (if (>= i base-count)
                  (reverse acc)
                  (let* ((e (make-log-entry i))
                         (ok (and (or (string=? sev "ALL")
                                      (string-contains-ci? (cadr e) sev))
                                  (string-contains-ci? (list-ref e 3) q))))
                    (if (= (modulo i 5000) 0) (virtual-thread-yield!))
                    (loop (+ i 1) (if ok (cons i acc) acc))))))
          (lambda (indices)
            (if (= gen (signal-get filter-gen))
                (signal-set! matched-sig (list->vector indices)))))))

    (define (item-at i)
      (let ((m (signal-get matched-sig))
            (extra (signal-get live-extra)))
        (if m
            (if (< i (vector-length m))
                (make-log-entry (vector-ref m i))
                '())
            (if (< i (length extra))
                (list-ref extra i)
                (make-log-entry (- i (length extra)))))))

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

    (create-effect
      (lambda ()
        (let ((sev (signal-get severity-sig))
              (q (text-buffer-text filter-buf)))
          (if (and (string=? sev "ALL") (= (string-length q) 0))
              (show-all!)
              (start-filter! sev q)))))

    `(box (direction column flex 1 bg ,(lambda () (theme-token 'bg)))

       ;; Immersive title bar.
       (box (height 54 direction row align center gap 12 padding (0 14)
              bg ,(lambda () (theme-token 'surface-alt))
              border-width 1.0
              border-color ,(lambda () (theme-token 'border)))
         (box (width 28 height 28 radius 8 align center justify center
                bg ,(lambda () (theme-token 'accent)))
           (text (font-size 14.0 weight 800 color #xFFFFFFFF) "L"))
         (box (direction column gap 1)
           (text (font-size 15.0 weight 700 wrap none
                  color ,(lambda () (theme-token 'text)))
                 "Log / JSON Viewer")
           (text (font-size 11.0 wrap none
                  color ,(lambda () (theme-token 'text-muted)))
                 ,(lambda ()
                    (let ((v (signal-get visible-count)))
                      (string-append "100k rows · showing " (number->string v)
                                     " · virtualized")))))
         (box (flex 1))
         ,(ui-button (lambda () (if (signal-get streaming?) "Stream: ON" "Async log"))
                     (lambda (_)
                       (signal-set! streaming? #t)
                       (spawn-stream-tick!))
                     'primary 'sm)
         ,(ui-button "Inspector"
                     (lambda (_) (signal-update! inspector-open not))
                     'secondary 'sm)
         ,(ui-button "Theme" (lambda (_) (toggle-theme!)) 'secondary 'sm))

       ;; Filter bar, full-bleed under the title bar.
       (box (height 44 direction row gap 8 align center padding (0 14)
              bg ,(lambda () (theme-token 'surface))
              border-width 1.0
              border-color ,(lambda () (theme-token 'border)))
         (box (flex 1) ,(ui-text-input filter-buf "Search service or JSON payload…"))
         ,(ui-button "ALL" (lambda (_) (signal-set! severity-sig "ALL")) 'secondary 'sm)
         ,(ui-button "INFO" (lambda (_) (signal-set! severity-sig "INFO")) 'secondary 'sm)
         ,(ui-button "WARN" (lambda (_) (signal-set! severity-sig "WARN")) 'secondary 'sm)
         ,(ui-button "ERROR" (lambda (_) (signal-set! severity-sig "ERROR")) 'ghost 'sm))

       ;; Seamless split: virtual list + event inspector.
       (box (flex 1 direction row clip #t)
         ,(ui-split-pane
            `(box (flex 1 direction column clip #t)
              ,(virtual-list-lazy visible-count item-at 28.0 460.0
                (lambda (idx entry)
                  (let ((seq (car entry))
                        (lvl (cadr entry))
                        (svc (list-ref entry 2))
                        (json (list-ref entry 3)))
                    `(box (direction row padding (5 14) gap 12 flex 1 align center
                           bg ,(lambda ()
                                 (if (= (modulo idx 2) 0)
                                     (theme-token 'surface)
                                     (theme-token 'surface-alt)))
                           on-click ,(lambda (_)
                                       (signal-set! selected-entry entry)
                                       'stop))
                       (box (width 64)
                         (text (font-size 12.0 wrap none
                                color ,(lambda () (theme-token 'text-muted)))
                               ,(string-append "#" (number->string seq))))
                       (box (width 60)
                         (text (font-size 12.0 weight 700 wrap none
                                color ,(lambda () (level-color lvl)))
                               ,lvl))
                       (box (width 92)
                         (text (font-size 12.0 wrap none
                                color ,(lambda () (theme-token 'accent)))
                               ,svc))
                       (box (flex 1)
                         (text (font-size 12.0 flex 1 wrap none
                                color ,(lambda () (theme-token 'text)))
                               ,json)))))
                (lambda (entry) (car entry)) filter-gen))
            `(box (direction column gap 10 padding 14 flex 1
                   bg ,(lambda () (theme-token 'surface)))
              (box (direction row align center justify between)
                (text (font-size 14.0 weight 700
                       color ,(lambda () (theme-token 'text)))
                      "Event Inspector")
                ,(ui-icon 3 14 (lambda () (theme-token 'text-muted))))
              (text (font-size 12.0 wrap none
                     color ,(lambda () (theme-token 'accent)))
                    ,(lambda ()
                       (let ((e (signal-get selected-entry)))
                         (string-append "Service: " (list-ref e 2)
                                        "  |  Level: " (cadr e)))))
              (box (padding 10 radius 6.0 flex 1
                     bg ,(lambda () (theme-token 'surface-alt)))
                (text (font-size 12.0 color ,(lambda () (theme-token 'text)))
                      ,(lambda () (list-ref (signal-get selected-entry) 3))))
              (box (height 1 bg ,(lambda () (theme-token 'border))))
              (text (font-size 11.0 color ,(lambda () (theme-token 'text-muted)))
                    "Click a row to inspect · Lazy index keeps the loop at 120Hz"))
            0.72))

       ;; Status bar.
       (box (height 26 direction row align center gap 10 padding (0 14)
              bg ,(lambda () (theme-token 'surface-alt))
              border-width 1.0
              border-color ,(lambda () (theme-token 'border)))
         (box (width 6 height 6 radius 3
                bg ,(lambda () (theme-token (if (signal-get streaming?) 'success 'border)))))
         (text (font-size 11.0 wrap none
                color ,(lambda () (theme-token 'text-muted)))
               ,(lambda () (if (signal-get streaming?)
                               "Streaming async log entries"
                               "Idle · press Async log to stream")))
         (box (flex 1))
         (text (font-size 11.0 wrap none
                color ,(lambda () (theme-token 'text-muted)))
               "NPL · virtual-list · 120Hz"))

       ,(ui-inspector-overlay inspector-open stats))))

(let ((args (command-line)))
  (if (and (pair? (cdr args))
           (or (string=? (cadr args) "--headless-ppm")
               (string=? (cadr args) "--headless-ppm-2x")))
      (let* ((scale (if (string=? (cadr args) "--headless-ppm-2x") 2 1))
             (out-path (if (pair? (cddr args)) (list-ref args 2) "log_viewer.ppm"))
             (pw (* 960 scale))
             (ph (* 640 scale))
             (rgba (ui-run-headless-frame 960 640 log-viewer-app (inexact scale))))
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
      (ui-run "NPL Log Viewer (100k VirtualList)" 960 640 log-viewer-app)))
