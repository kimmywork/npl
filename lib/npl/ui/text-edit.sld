; (npl ui text-edit) — Single-line & Multi-line Text Editor Model.
;
; Supports Unicode character cursor & selection, native IME preedit/commit
; composition, clipboard copy/cut/paste helpers, undo/redo history stack,
; and line/column queries for code/Markdown editing.
(define-library (npl ui text-edit)
  (export make-text-buffer text-buffer?
          text-buffer-text text-buffer-text-sig
          text-buffer-cursor text-buffer-anchor
          text-buffer-preedit text-buffer-preedit-sig
          text-buffer-set!
          text-buffer-insert! text-buffer-backspace! text-buffer-delete!
          text-buffer-move! text-buffer-select-all!
          text-buffer-selected-text text-buffer-delete-selection!
          text-buffer-ime-preedit! text-buffer-ime-commit! text-buffer-ime-clear!
          text-buffer-undo! text-buffer-redo!
          text-buffer-lines text-buffer-cursor-line-col
          text-x-for-col text-col-for-x text-buffer-line-start
          text-buffer-handle-key! text-buffer-handle-char! text-buffer-handle-ime!)
  (import (scheme base)
          (npl ui native)
          (npl ui signal))
  (begin
    (define-record-type <text-buffer>
      (%make-text-buffer text-sig cursor-sig anchor-sig preedit-sig
                         preedit-cursor-sig undo-stack redo-stack multiline?)
      text-buffer?
      (text-sig tb-text-sig)
      (cursor-sig tb-cursor-sig)
      (anchor-sig tb-anchor-sig)
      (preedit-sig tb-preedit-sig)
      (preedit-cursor-sig tb-preedit-cursor-sig)
      (undo-stack tb-undo tb-undo-set!)
      (redo-stack tb-redo tb-redo-set!)
      (multiline? tb-multiline?))

    (define (make-text-buffer initial . opt-multiline)
      (let ((s (if (string? initial) initial ""))
            (ml (if (null? opt-multiline) #f (car opt-multiline))))
        (%make-text-buffer (make-signal s)
                           (make-signal (string-length s))
                           (make-signal (string-length s))
                           (make-signal "")
                           (make-signal 0)
                           '() '() ml)))

    (define (text-buffer-text tb) (signal-get (tb-text-sig tb)))
    (define (text-buffer-text-sig tb) (tb-text-sig tb))
    (define (text-buffer-cursor tb) (signal-get (tb-cursor-sig tb)))
    (define (text-buffer-anchor tb) (signal-get (tb-anchor-sig tb)))
    (define (text-buffer-preedit tb) (signal-get (tb-preedit-sig tb)))
    (define (text-buffer-preedit-sig tb) (tb-preedit-sig tb))

    (define (clamp-idx idx len)
      (cond ((< idx 0) 0) ((> idx len) len) (else idx)))

    (define (push-undo! tb)
      (let ((s (untrack (lambda () (signal-get (tb-text-sig tb)))))
            (c (untrack (lambda () (signal-get (tb-cursor-sig tb))))))
        (tb-undo-set! tb (cons (cons s c) (tb-undo tb)))
        (tb-redo-set! tb '())))

    (define (selection-range tb)
      (let ((c (untrack (lambda () (signal-get (tb-cursor-sig tb)))))
            (a (untrack (lambda () (signal-get (tb-anchor-sig tb))))))
        (if (<= c a) (values c a) (values a c))))

    (define (text-buffer-selected-text tb)
      (let ((s (untrack (lambda () (signal-get (tb-text-sig tb))))))
        (let-values (((lo hi) (selection-range tb)))
          (substring s lo hi))))

    (define (text-buffer-set! tb str)
      (let ((len (string-length str)))
        (batch
          (lambda ()
            (signal-set! (tb-text-sig tb) str)
            (signal-set! (tb-cursor-sig tb) len)
            (signal-set! (tb-anchor-sig tb) len)
            (signal-set! (tb-preedit-sig tb) "")))))

    (define (text-buffer-delete-selection! tb)
      (let-values (((lo hi) (selection-range tb)))
        (if (< lo hi)
            (let* ((s (untrack (lambda () (signal-get (tb-text-sig tb)))))
                   (ns (string-append (substring s 0 lo)
                                      (substring s hi (string-length s)))))
              (push-undo! tb)
              (batch
                (lambda ()
                  (signal-set! (tb-text-sig tb) ns)
                  (signal-set! (tb-cursor-sig tb) lo)
                  (signal-set! (tb-anchor-sig tb) lo)))
              #t)
            #f)))

    (define (text-buffer-insert! tb ins)
      (if (> (string-length ins) 0)
          (let* ((s (untrack (lambda () (signal-get (tb-text-sig tb)))))
                 (len (string-length s)))
            (push-undo! tb)
            (let-values (((lo hi) (selection-range tb)))
              (let ((ns (string-append (substring s 0 lo) ins (substring s hi len)))
                    (nc (+ lo (string-length ins))))
                (batch
                  (lambda ()
                    (signal-set! (tb-text-sig tb) ns)
                    (signal-set! (tb-cursor-sig tb) nc)
                    (signal-set! (tb-anchor-sig tb) nc))))))))

    (define (text-buffer-backspace! tb)
      (if (not (text-buffer-delete-selection! tb))
          (let ((c (untrack (lambda () (signal-get (tb-cursor-sig tb))))))
            (if (> c 0)
                (let* ((s (untrack (lambda () (signal-get (tb-text-sig tb)))))
                       (ns (string-append (substring s 0 (- c 1))
                                          (substring s c (string-length s)))))
                  (push-undo! tb)
                  (batch
                    (lambda ()
                      (signal-set! (tb-text-sig tb) ns)
                      (signal-set! (tb-cursor-sig tb) (- c 1))
                      (signal-set! (tb-anchor-sig tb) (- c 1)))))))))

    (define (text-buffer-delete! tb)
      (if (not (text-buffer-delete-selection! tb))
          (let* ((s (untrack (lambda () (signal-get (tb-text-sig tb)))))
                 (len (string-length s))
                 (c (untrack (lambda () (signal-get (tb-cursor-sig tb))))))
            (if (< c len)
                (let ((ns (string-append (substring s 0 c)
                                         (substring s (+ c 1) len))))
                  (push-undo! tb)
                  (signal-set! (tb-text-sig tb) ns))))))

    (define (text-buffer-move! tb new-pos keep-selection?)
      (let* ((len (string-length (untrack (lambda () (signal-get (tb-text-sig tb))))))
             (p (clamp-idx new-pos len)))
        (batch
          (lambda ()
            (signal-set! (tb-cursor-sig tb) p)
            (if (not keep-selection?)
                (signal-set! (tb-anchor-sig tb) p))))))

    (define (text-buffer-select-all! tb)
      (let ((len (string-length (untrack (lambda () (signal-get (tb-text-sig tb)))))))
        (batch
          (lambda ()
            (signal-set! (tb-anchor-sig tb) 0)
            (signal-set! (tb-cursor-sig tb) len)))))

    ;; IME composition state
    (define (text-buffer-ime-preedit! tb text cursor)
      (batch
        (lambda ()
          (signal-set! (tb-preedit-sig tb) (if (string? text) text ""))
          (signal-set! (tb-preedit-cursor-sig tb) cursor))))

    (define (text-buffer-ime-commit! tb text)
      (batch
        (lambda ()
          (signal-set! (tb-preedit-sig tb) "")
          (signal-set! (tb-preedit-cursor-sig tb) 0)
          (if (and (string? text) (> (string-length text) 0))
              (text-buffer-insert! tb text)))))

    (define (text-buffer-ime-clear! tb)
      (batch
        (lambda ()
          (signal-set! (tb-preedit-sig tb) "")
          (signal-set! (tb-preedit-cursor-sig tb) 0))))

    (define (text-buffer-undo! tb)
      (let ((u (tb-undo tb)))
        (if (pair? u)
            (let ((cur-s (untrack (lambda () (signal-get (tb-text-sig tb)))))
                  (cur-c (untrack (lambda () (signal-get (tb-cursor-sig tb)))))
                  (prev (car u)))
              (tb-undo-set! tb (cdr u))
              (tb-redo-set! tb (cons (cons cur-s cur-c) (tb-redo tb)))
              (batch
                (lambda ()
                  (signal-set! (tb-text-sig tb) (car prev))
                  (signal-set! (tb-cursor-sig tb) (cdr prev))
                  (signal-set! (tb-anchor-sig tb) (cdr prev))))))))

    (define (text-buffer-redo! tb)
      (let ((r (tb-redo tb)))
        (if (pair? r)
            (let ((cur-s (untrack (lambda () (signal-get (tb-text-sig tb)))))
                  (cur-c (untrack (lambda () (signal-get (tb-cursor-sig tb)))))
                  (nxt (car r)))
              (tb-redo-set! tb (cdr r))
              (tb-undo-set! tb (cons (cons cur-s cur-c) (tb-undo tb)))
              (batch
                (lambda ()
                  (signal-set! (tb-text-sig tb) (car nxt))
                  (signal-set! (tb-cursor-sig tb) (cdr nxt))
                  (signal-set! (tb-anchor-sig tb) (cdr nxt))))))))

    (define (text-buffer-lines tb)
      (let* ((s (text-buffer-text tb))
             (len (string-length s)))
        (let loop ((start 0) (i 0) (acc '()))
          (cond
            ((= i len) (reverse (cons (substring s start i) acc)))
            ((char=? (string-ref s i) #\newline)
             (loop (+ i 1) (+ i 1) (cons (substring s start i) acc)))
            (else (loop start (+ i 1) acc))))))

    (define (text-buffer-cursor-line-col tb)
      (let* ((s (untrack (lambda () (signal-get (tb-text-sig tb)))))
             (c (min (untrack (lambda () (signal-get (tb-cursor-sig tb))))
                     (string-length s))))
        (let loop ((i 0) (line 0) (col 0))
          (cond
            ((= i c) (values line col))
            ((char=? (string-ref s i) #\newline) (loop (+ i 1) (+ line 1) 0))
            (else (loop (+ i 1) line (+ col 1)))))))

    ; Width of the first col characters on one line, using the same text
    ; engine as paint (logical pixels).
    (define (text-x-for-col text col fs . opt-weight)
      (let* ((weight (if (null? opt-weight) 400 (car opt-weight)))
             (n (string-length text))
             (c (max 0 (min col n))))
        (if (= c 0)
            0.0
            (let-values (((w h a d)
                          (ui-text-measure (substring text 0 c) fs weight 0.0)))
              w))))

    (define (text-col-for-x text fs weight x)
      (let ((n (string-length text)))
        (let loop ((i 0) (last 0.0))
          (if (>= i n)
              n
              (let ((w (text-x-for-col text (+ i 1) fs weight)))
                (if (> w x)
                    (if (< (- x last) (- w x)) i (+ i 1))
                    (loop (+ i 1) w)))))))

    ; Character index of the start of a line, clamped to the text length.
    (define (text-buffer-line-start tb line)
      (let* ((s (text-buffer-text tb))
             (len (string-length s)))
        (let loop ((i 0) (ln 0))
          (cond
            ((>= ln line) (min i len))
            ((>= i len) len)
            ((char=? (string-ref s i) #\newline) (loop (+ i 1) (+ ln 1)))
            (else (loop (+ i 1) ln))))))

    (define (has-mod? mods mask)
      (= (modulo (quotient mods mask) 2) 1))

    (define (text-buffer-handle-key! tb keycode mods . opt-win-handle)
      (let* ((win (if (null? opt-win-handle) #f (car opt-win-handle)))
             (shift? (has-mod? mods MOD-SHIFT))
             (ctrl? (or (has-mod? mods MOD-CTRL) (has-mod? mods MOD-SUPER)))
             (cur (untrack (lambda () (signal-get (tb-cursor-sig tb))))))
        (cond
          ((= keycode KEY-BACKSPACE) (text-buffer-backspace! tb) 'stop)
          ((= keycode KEY-DELETE) (text-buffer-delete! tb) 'stop)
          ((= keycode KEY-LEFT) (text-buffer-move! tb (- cur 1) shift?) 'stop)
          ((= keycode KEY-RIGHT) (text-buffer-move! tb (+ cur 1) shift?) 'stop)
          ((= keycode KEY-HOME) (text-buffer-move! tb 0 shift?) 'stop)
          ((= keycode KEY-END)
           (text-buffer-move! tb (string-length (untrack (lambda () (text-buffer-text tb)))) shift?)
           'stop)
          ((and (= keycode KEY-ENTER) (tb-multiline? tb))
           (text-buffer-insert! tb "\n") 'stop)
          ((and ctrl? (= keycode 65)) (text-buffer-select-all! tb) 'stop) ;; Ctrl+A
          ((and ctrl? (= keycode 90)) (text-buffer-undo! tb) 'stop)       ;; Ctrl+Z
          ((and ctrl? (= keycode 89)) (text-buffer-redo! tb) 'stop)       ;; Ctrl+Y
          ((and ctrl? (= keycode 67) win)                                 ;; Ctrl+C
           (let ((sel (text-buffer-selected-text tb)))
             (if (> (string-length sel) 0) (ui-clipboard-set win sel)))
           'stop)
          ((and ctrl? (= keycode 88) win)                                 ;; Ctrl+X
           (let ((sel (text-buffer-selected-text tb)))
             (if (> (string-length sel) 0)
                 (begin (ui-clipboard-set win sel)
                        (text-buffer-delete-selection! tb))))
           'stop)
          ((and ctrl? (= keycode 86) win)                                 ;; Ctrl+V
           (let ((clip (ui-clipboard-get win)))
             (if (> (string-length clip) 0) (text-buffer-insert! tb clip)))
           'stop)
          (else #f))))

    (define (text-buffer-handle-char! tb codepoint mods)
      (if (and (not (has-mod? mods MOD-CTRL))
               (not (has-mod? mods MOD-SUPER))
               (>= codepoint 32)
               (not (= codepoint 127)))
          (begin
            (text-buffer-insert! tb (string (integer->char codepoint)))
            'stop)
          #f))

    (define (text-buffer-handle-ime! tb type text cursor)
      (cond
        ((= type EVT-IME-PREEDIT) (text-buffer-ime-preedit! tb text cursor) 'stop)
        ((= type EVT-IME-COMMIT) (text-buffer-ime-commit! tb text) 'stop)
        ((= type EVT-IME-END) (text-buffer-ime-clear! tb) 'stop)
        (else #f)))))
