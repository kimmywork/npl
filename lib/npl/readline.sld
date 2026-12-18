;; (npl readline) — Pure-NPL Interactive Line Editor over thin C termios wrapper.
;;
;; Supports cursor movement (arrows, Ctrl-A/E/B/F), editing (Backspace, Delete,
;; Ctrl-K/U/W/Y, Ctrl-L), history navigation & persistence, tab completion,
;; testable stream-based editing (readline-edit), and automatic non-TTY fallback.
(define-library (npl readline)
  (export readline
          readline-edit
          readline-tty?
          readline-terminal-columns
          readline-history
          readline-add-history!
          readline-clear-history!
          readline-load-history!
          readline-save-history!
          readline-set-completer!
          readline-completer)
  (import (scheme base)
          (scheme file)
          (scheme write)
          (scheme case-lambda)
          (npl ffi))
  (begin
    (native-package "npl_readline")

    (define-c-primitive (%rl-isatty (fd any)) any "npl_rl_isatty")
    (define-c-primitive (%rl-raw-enter (fd any)) any "npl_rl_raw_enter")
    (define-c-primitive (%rl-raw-leave (fd any)) any "npl_rl_raw_leave")
    (define-c-primitive (%rl-read-byte (fd any)) any "npl_rl_read_byte")
    (define-c-primitive (%rl-terminal-cols (fd any)) any "npl_rl_terminal_cols")

    (define *rl-history* '())       ; newest-first list of strings
    (define *rl-max-history* 500)
    (define *rl-completer* #f)
    (define *rl-kill-ring* "")

    (define (readline-tty?)
      (and (%rl-isatty 0) (%rl-isatty 1) #t))

    (define (readline-terminal-columns)
      (%rl-terminal-cols 1))

    (define (readline-history)
      (reverse *rl-history*))

    (define (readline-clear-history!)
      (set! *rl-history* '()))

    (define (readline-add-history! line)
      (when (and (string? line) (> (string-length line) 0)
                 (or (null? *rl-history*)
                     (not (string=? (car *rl-history*) line))))
        (set! *rl-history* (cons line *rl-history*))
        (when (> (length *rl-history*) *rl-max-history*)
          (set! *rl-history*
                (let loop ((xs *rl-history*) (k *rl-max-history*) (acc '()))
                  (if (or (= k 0) (null? xs))
                      (reverse acc)
                      (loop (cdr xs) (- k 1) (cons (car xs) acc))))))))

    (define RL-BACKSLASH (integer->char 92))

    (define (rl-encode-history-line s)
      (let ((n (string-length s))
            (out (open-output-string)))
        (let loop ((i 0))
          (if (>= i n)
              (get-output-string out)
              (let ((ch (string-ref s i)))
                (cond
                  ((char=? ch RL-BACKSLASH)
                   (write-char RL-BACKSLASH out)
                   (write-char RL-BACKSLASH out))
                  ((char=? ch #\newline)
                   (write-char RL-BACKSLASH out)
                   (write-char #\n out))
                  ((char=? ch #\return)
                   (write-char RL-BACKSLASH out)
                   (write-char #\r out))
                  (else (write-char ch out)))
                (loop (+ i 1)))))))

    (define (rl-decode-history-line s)
      (let ((n (string-length s))
            (out (open-output-string)))
        (let loop ((i 0))
          (if (>= i n)
              (get-output-string out)
              (let ((ch (string-ref s i)))
                (if (and (char=? ch RL-BACKSLASH) (< (+ i 1) n))
                    (let ((next (string-ref s (+ i 1))))
                      (cond
                        ((char=? next #\n) (write-char #\newline out))
                        ((char=? next #\r) (write-char #\return out))
                        ((char=? next RL-BACKSLASH) (write-char RL-BACKSLASH out))
                        (else (write-char RL-BACKSLASH out) (write-char next out)))
                      (loop (+ i 2)))
                    (begin
                      (write-char ch out)
                      (loop (+ i 1)))))))))

    (define (readline-load-history! path)
      (when (file-exists? path)
        (call-with-input-file path
          (lambda (p)
            (let loop ()
              (let ((line (read-line p)))
                (unless (eof-object? line)
                  (readline-add-history! (rl-decode-history-line line))
                  (loop))))))))

    (define (readline-save-history! path)
      (call-with-output-file path
        (lambda (p)
          (for-each (lambda (line)
                      (write-string (rl-encode-history-line line) p)
                      (newline p))
                    (readline-history)))))

    (define (readline-set-completer! proc)
      (unless (or (not proc) (procedure? proc))
        (error 'readline-set-completer! "expected procedure or #f" proc))
      (set! *rl-completer* proc))

    (define (readline-completer)
      *rl-completer*)

    ;; ---- Longest common prefix helper for Tab completion ----
    (define (rl-common-prefix strings)
      (if (null? strings)
          ""
          (let loop ((prefix (car strings)) (rest (cdr strings)))
            (if (null? rest)
                prefix
                (let* ((s (car rest))
                       (lim (min (string-length prefix) (string-length s))))
                  (let cloop ((i 0))
                    (if (and (< i lim)
                             (char=? (string-ref prefix i) (string-ref s i)))
                        (cloop (+ i 1))
                        (loop (substring prefix 0 i) (cdr rest)))))))))

    ;; ---- Line buffer manipulation ----
    (define (rl-insert-str buf pos s)
      (string-append (substring buf 0 pos) s (substring buf pos (string-length buf))))

    (define (rl-delete-range buf start end)
      (string-append (substring buf 0 start) (substring buf end (string-length buf))))

    (define (rl-word-start buf pos)
      (let skip-sp ((i pos))
        (if (and (> i 0) (char=? (string-ref buf (- i 1)) #\space))
            (skip-sp (- i 1))
            (let skip-w ((j i))
              (if (and (> j 0) (not (char=? (string-ref buf (- j 1)) #\space)))
                  (skip-w (- j 1))
                  j)))))

    (define (rl-completion-delimiter? ch)
      (or (char=? ch #\space)
          (char=? ch #\tab)
          (char=? ch #\()
          (char=? ch #\))
          (char=? ch #\[)
          (char=? ch #\])
          (char=? ch #\')
          (char=? ch #\`)
          (char=? ch #\,)
          (char=? ch #\")))

    (define (rl-completion-word-start buf pos)
      (let loop ((i pos))
        (if (and (> i 0)
                 (not (rl-completion-delimiter? (string-ref buf (- i 1)))))
            (loop (- i 1))
            i)))

    (define (rl-display-buffer buf)
      (let ((n (string-length buf))
            (out (open-output-string)))
        (let loop ((i 0))
          (if (>= i n)
              (get-output-string out)
              (let ((ch (string-ref buf i)))
                (write-char (if (or (char=? ch #\newline) (char=? ch #\return))
                                #\space
                                ch)
                            out)
                (loop (+ i 1)))))))

    (define (rl-refresh out prompt buf pos)
      (write-string "\r" out)
      (write-string prompt out)
      (write-string (rl-display-buffer buf) out)
      (write-string "\x1b;[0K" out)
      (let ((target (+ (string-length prompt) pos)))
        (write-string "\r" out)
        (when (> target 0)
          (write-string (string-append "\x1b;[" (number->string target) "C") out)))
      (flush-output-port out))

    ;; ---- Core stream-based line editor (directly unit-testable) ----
    (define (readline-edit prompt read-byte-fn out-port)
      (let ((hist-vec (list->vector (cons "" *rl-history*)))
            (hist-idx 0)
            (buf "")
            (pos 0))
        (rl-refresh out-port prompt buf pos)
        (let loop ()
          (let ((b (read-byte-fn)))
            (cond
              ((or (not b) (eof-object? b))
               (if (= (string-length buf) 0) (eof-object) buf))
              ((or (= b 13) (= b 10)) ; Enter
               (write-string "\r\n" out-port)
               (flush-output-port out-port)
               buf)
              ((= b 3) ; Ctrl-C -> cancel line (#f distinguishes cancel from blank "")
               (write-string "^C\r\n" out-port)
               (flush-output-port out-port)
               #f)
              ((= b 4) ; Ctrl-D -> EOF if empty, else delete char under cursor
               (if (= (string-length buf) 0)
                   (begin (write-string "\r\n" out-port)
                          (flush-output-port out-port)
                          (eof-object))
                   (begin
                     (when (< pos (string-length buf))
                       (set! buf (rl-delete-range buf pos (+ pos 1))))
                     (rl-refresh out-port prompt buf pos)
                     (loop))))
              ((= b 1) ; Ctrl-A (Home)
               (set! pos 0)
               (rl-refresh out-port prompt buf pos)
               (loop))
              ((= b 5) ; Ctrl-E (End)
               (set! pos (string-length buf))
               (rl-refresh out-port prompt buf pos)
               (loop))
              ((= b 2) ; Ctrl-B (Left)
               (when (> pos 0) (set! pos (- pos 1)))
               (rl-refresh out-port prompt buf pos)
               (loop))
              ((= b 6) ; Ctrl-F (Right)
               (when (< pos (string-length buf)) (set! pos (+ pos 1)))
               (rl-refresh out-port prompt buf pos)
               (loop))
              ((or (= b 127) (= b 8)) ; Backspace
               (when (> pos 0)
                 (set! buf (rl-delete-range buf (- pos 1) pos))
                 (set! pos (- pos 1)))
               (rl-refresh out-port prompt buf pos)
               (loop))
              ((= b 11) ; Ctrl-K (kill to EOL)
               (set! *rl-kill-ring* (substring buf pos (string-length buf)))
               (set! buf (substring buf 0 pos))
               (rl-refresh out-port prompt buf pos)
               (loop))
              ((= b 21) ; Ctrl-U (kill to BOL)
               (set! *rl-kill-ring* (substring buf 0 pos))
               (set! buf (substring buf pos (string-length buf)))
               (set! pos 0)
               (rl-refresh out-port prompt buf pos)
               (loop))
              ((= b 23) ; Ctrl-W (kill previous word)
               (let ((ws (rl-word-start buf pos)))
                 (set! *rl-kill-ring* (substring buf ws pos))
                 (set! buf (rl-delete-range buf ws pos))
                 (set! pos ws))
               (rl-refresh out-port prompt buf pos)
               (loop))
              ((= b 25) ; Ctrl-Y (yank)
               (when (> (string-length *rl-kill-ring*) 0)
                 (set! buf (rl-insert-str buf pos *rl-kill-ring*))
                 (set! pos (+ pos (string-length *rl-kill-ring*))))
               (rl-refresh out-port prompt buf pos)
               (loop))
              ((= b 12) ; Ctrl-L (clear screen)
               (write-string "\x1b;[H\x1b;[2J" out-port)
               (rl-refresh out-port prompt buf pos)
               (loop))
              ((= b 16) ; Ctrl-P (history prev)
               (when (< (+ hist-idx 1) (vector-length hist-vec))
                 (vector-set! hist-vec hist-idx buf)
                 (set! hist-idx (+ hist-idx 1))
                 (set! buf (vector-ref hist-vec hist-idx))
                 (set! pos (string-length buf)))
               (rl-refresh out-port prompt buf pos)
               (loop))
              ((= b 14) ; Ctrl-N (history next)
               (when (> hist-idx 0)
                 (vector-set! hist-vec hist-idx buf)
                 (set! hist-idx (- hist-idx 1))
                 (set! buf (vector-ref hist-vec hist-idx))
                 (set! pos (string-length buf)))
               (rl-refresh out-port prompt buf pos)
               (loop))
              ((= b 9) ; Tab completion (scoped to current word)
               (when *rl-completer*
                 (let* ((ws (rl-completion-word-start buf pos))
                        (prefix (substring buf ws pos))
                        (before (substring buf 0 ws))
                        (after (substring buf pos (string-length buf)))
                        (matches (*rl-completer* prefix)))
                   (cond
                     ((null? matches) #f)
                     ((null? (cdr matches))
                      (let ((m (car matches)))
                        (set! buf (string-append before m after))
                        (set! pos (+ ws (string-length m)))))
                     (else
                      (let ((cp (rl-common-prefix matches)))
                        (if (> (string-length cp) (string-length prefix))
                            (begin
                              (set! buf (string-append before cp after))
                              (set! pos (+ ws (string-length cp))))
                            (begin
                              (write-string "\r\n" out-port)
                              (for-each (lambda (m)
                                          (write-string m out-port)
                                          (write-string "  " out-port))
                                        matches)
                              (write-string "\r\n" out-port))))))))
               (rl-refresh out-port prompt buf pos)
               (loop))
              ((= b 27) ; ESC sequence
               (let ((b1 (read-byte-fn)))
                 (when (and b1 (= b1 91)) ; '['
                   (let ((b2 (read-byte-fn)))
                     (cond
                       ((eqv? b2 65) ; Up
                        (when (< (+ hist-idx 1) (vector-length hist-vec))
                          (vector-set! hist-vec hist-idx buf)
                          (set! hist-idx (+ hist-idx 1))
                          (set! buf (vector-ref hist-vec hist-idx))
                          (set! pos (string-length buf))))
                       ((eqv? b2 66) ; Down
                        (when (> hist-idx 0)
                          (vector-set! hist-vec hist-idx buf)
                          (set! hist-idx (- hist-idx 1))
                          (set! buf (vector-ref hist-vec hist-idx))
                          (set! pos (string-length buf))))
                       ((eqv? b2 67) ; Right
                        (when (< pos (string-length buf)) (set! pos (+ pos 1))))
                       ((eqv? b2 68) ; Left
                        (when (> pos 0) (set! pos (- pos 1))))
                       ((eqv? b2 72) ; Home
                        (set! pos 0))
                       ((eqv? b2 70) ; End
                        (set! pos (string-length buf)))
                       ((eqv? b2 51) ; Delete (ESC [ 3 ~)
                        (let ((b3 (read-byte-fn)))
                          (when (and (eqv? b3 126) (< pos (string-length buf)))
                            (set! buf (rl-delete-range buf pos (+ pos 1))))))))))
               (rl-refresh out-port prompt buf pos)
               (loop))
              ((>= b 32) ; Printable ASCII or UTF-8 byte sequence
               (let ((ch-str
                      (if (< b #x80)
                          (string (integer->char b))
                          (let ((need (cond ((<= #xC2 b #xDF) 1)
                                            ((<= #xE0 b #xEF) 2)
                                            ((<= #xF0 b #xF4) 3)
                                            (else 0))))
                            (if (= need 0)
                                ""
                                (let ((bv (make-bytevector (+ need 1) 0)))
                                  (bytevector-u8-set! bv 0 b)
                                  (let uloop ((k 1))
                                    (if (> k need)
                                        (guard (e (else ""))
                                          (utf8->string bv))
                                        (let ((bk (read-byte-fn)))
                                          (if (and (integer? bk)
                                                   (<= #x80 bk #xBF))
                                              (begin
                                                (bytevector-u8-set! bv k bk)
                                                (uloop (+ k 1)))
                                              ""))))))))))
                 (when (> (string-length ch-str) 0)
                   (set! buf (rl-insert-str buf pos ch-str))
                   (set! pos (+ pos (string-length ch-str)))
                   (rl-refresh out-port prompt buf pos))
                 (loop)))
              (else (loop)))))))

    ;; ---- Public readline entry point ----
    (define readline
      (case-lambda
        (() (readline ""))
        ((prompt)
         (if (not (readline-tty?))
             (begin
               (when (> (string-length prompt) 0)
                 (display prompt)
                 (flush-output-port (current-output-port)))
               (read-line (current-input-port)))
             (if (%rl-raw-enter 0)
                 (dynamic-wind
                   (lambda () #f)
                   (lambda ()
                     (readline-edit prompt
                                    (lambda () (%rl-read-byte 0))
                                    (current-output-port)))
                   (lambda () (%rl-raw-leave 0)))
                 (read-line (current-input-port)))))))))
