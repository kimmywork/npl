(import (scheme base)
        (scheme write)
        (npl ui)
        (npl ui scene)
        (npl ui text-edit))

(define failures 0)
(define (check name cond)
  (if cond
      (begin (display "PASS: ") (display name) (newline))
      (begin
        (set! failures (+ failures 1))
        (display "FAIL: ") (display name) (newline))))

;; 1. Text Editor Buffer: Unicode/CJK, Selection, IME, Undo/Redo, Multiline
(let ((tb (make-text-buffer "Hello" #t)))
  (text-buffer-insert! tb " 世界")
  (check "text insert Unicode/CJK" (string=? (text-buffer-text tb) "Hello 世界"))
  (text-buffer-ime-preedit! tb "zhong" 5)
  (check "IME preedit stored" (string=? (text-buffer-preedit tb) "zhong"))
  (text-buffer-ime-commit! tb "中文")
  (check "IME commit appends and clears preedit"
         (and (string=? (text-buffer-text tb) "Hello 世界中文")
              (string=? (text-buffer-preedit tb) "")))
  (text-buffer-undo! tb)
  (check "undo reverts IME commit" (string=? (text-buffer-text tb) "Hello 世界"))
  (text-buffer-redo! tb)
  (check "redo restores IME commit" (string=? (text-buffer-text tb) "Hello 世界中文"))
  (text-buffer-select-all! tb)
  (check "select-all selects full text"
         (string=? (text-buffer-selected-text tb) "Hello 世界中文"))
  (text-buffer-insert! tb "line1\nline2")
  (check "replace selection + multiline split"
         (equal? (text-buffer-lines tb) '("line1" "line2")))
  (let-values (((line col) (text-buffer-cursor-line-col tb)))
    (check "multiline cursor line=1 col=5" (and (= line 1) (= col 5)))))

;; 2. VirtualList O(visible) mounting for 100,000 rows
(let* ((big-vec (make-vector 100000 "log entry"))
       (items-sig (make-signal big-vec))
       (vl-node #f))
  (define dispose
    (create-root
      (lambda (d-fn)
        (set! vl-node
          (virtual-list items-sig 25.0 250.0
            (lambda (idx item)
              `(text () ,(string-append (number->string idx) ": " item)))))
        d-fn)))
  (let ((n (scene-node-count vl-node)))
    (check "100k virtual-list mounts only O(visible) nodes (< 40)" (< n 40)))
  (dispose))

;; 3. Theme Dark/Light Toggle & Tier 2 Components Full Headless GPU Render
(let* ((checked (make-signal #t))
       (slider-v (make-signal 0.5))
       (sel-v (make-signal "Option A"))
       (tab-v (make-signal 0))
       (dlg-open (make-signal #f))
       (toast-msg (make-signal "Saved!"))
       (insp-open (make-signal #t))
       (stats (make-inspector-stats))
       (rows-sig (make-signal '(("1" "alpha") ("2" "beta"))))
       (tb (make-text-buffer "NPL UI")))
  (check "default theme is dark" (eq? (theme-token 'name) 'dark))
  (toggle-theme!)
  (check "toggle-theme switches to light" (eq? (theme-token 'name) 'light))
  (toggle-theme!)
  (check "toggle-theme switches back to dark" (eq? (theme-token 'name) 'dark))

  (let ((rgba
         (ui-run-headless-frame 320 240
           (lambda ()
             `(box (direction column gap 8 padding 12 flex 1
                    bg ,(lambda () (theme-token 'bg)))
                (box (direction row gap 8)
                  ,(ui-button "Click" (lambda (_) #f))
                  ,(ui-checkbox "Check" checked)
                  ,(ui-switch checked))
                ,(ui-text-input tb "placeholder")
                ,(ui-slider slider-v 0.0 1.0 160.0)
                ,(ui-select '("Option A" "Option B") sel-v)
                ,(ui-data-table '(("ID" 40) ("Name" 120)) rows-sig 60.0)
                ,(ui-toast toast-msg)
                ,(ui-dialog dlg-open "Title" (lambda () '(text () "Body")) (lambda () #f))
                ,(ui-inspector-overlay insp-open stats))))))
    (check "headless full component dashboard rendered 320x240 RGBA"
           (= (bytevector-length rgba) (* 320 240 4)))
    ;; Verify non-zero rendered alpha & color pixels exist
    (let loop ((i 0) (non-zero 0))
      (if (>= i (bytevector-length rgba))
          (check "rendered framebuffer has visible pixels" (> non-zero 1000))
          (loop (+ i 4)
                (if (> (bytevector-u8-ref rgba i) 0) (+ non-zero 1) non-zero))))))

(if (> failures 0)
    (error "ui_l2_test failed" failures)
    (begin (display "ALL L2 TESTS PASSED") (newline)))
