;; Unit tests for (npl readline).
(import (scheme base)
        (scheme file)
        (npl test)
        (npl readline))

(test-begin "npl-readline")

(define (make-byte-feeder bytes)
  (let ((idx 0) (n (bytevector-length bytes)))
    (lambda ()
      (if (>= idx n)
          #f
          (let ((b (bytevector-u8-ref bytes idx)))
            (set! idx (+ idx 1))
            b)))))

(test-assert "line-editing-cursor-kill-yank"
  (let* ((out (open-output-string))
         ;; Type "ab", Left, insert "X" -> "aXb", Ctrl-E, "c" -> "aXbc",
         ;; Backspace -> "aXb", Ctrl-A, Ctrl-F, Ctrl-K (kills "Xb"), Ctrl-Y -> "aXb", Enter
         (seq (bytevector
                97 98           ; "ab"
                27 91 68        ; Left
                88              ; 'X'
                5               ; Ctrl-E
                99              ; 'c'
                127             ; Backspace
                1               ; Ctrl-A
                6               ; Ctrl-F
                11              ; Ctrl-K
                25              ; Ctrl-Y
                13))            ; Enter
         (line (readline-edit "> " (make-byte-feeder seq) out)))
    (string=? line "aXb")))

(test-assert "history-and-persistence"
  (let ((tmp "/tmp/npl-readline-test-history.txt"))
    (when (file-exists? tmp) (delete-file tmp))
    (readline-clear-history!)
    (readline-add-history! "(+ 1 2)")
    (readline-add-history! "(+ 1 2)") ; dedup
    (readline-add-history! "(* 6 7)")
    (let* ((h1 (readline-history))
           ;; Up arrow once -> "(* 6 7)", Up again -> "(+ 1 2)", Down -> "(* 6 7)", Enter
           (out (open-output-string))
           (seq (bytevector 27 91 65 27 91 65 27 91 66 13))
           (picked (readline-edit "> " (make-byte-feeder seq) out)))
      (readline-save-history! tmp)
      (readline-clear-history!)
      (readline-load-history! tmp)
      (let ((h2 (readline-history)))
        (delete-file tmp)
        (and (equal? h1 '("(+ 1 2)" "(* 6 7)"))
             (string=? picked "(* 6 7)")
             (equal? h2 h1))))))

(test-assert "tab-completion-and-tty-queries"
  (begin
    (readline-set-completer!
      (lambda (prefix)
        (if (string=? prefix "def")
            '("define" "define-syntax")
            '())))
    (let* ((out (open-output-string))
           ;; Type "def", Tab -> completes common prefix "define", Enter
           (seq (bytevector 100 101 102 9 13))
           (line (readline-edit "> " (make-byte-feeder seq) out))
           ;; Word-scoped completion: "foo def" + Tab -> "foo define"
           (out2 (open-output-string))
           (seq2 (bytevector 102 111 111 32 100 101 102 9 13))
           (line2 (readline-edit "> " (make-byte-feeder seq2) out2))
           (has-comp (procedure? (readline-completer)))
           (cols (readline-terminal-columns))
           (is-tty (boolean? (readline-tty?))))
      (readline-set-completer! #f)
      (and (string=? line "define")
           (string=? line2 "foo define")
           has-comp
           (>= cols 1)
           is-tty))))

(test-assert "utf8-invalid-and-truncated-bytes"
  (let* ((out (open-output-string))
         ;; Valid "a", invalid lead #x80, #xFF, truncated 2-byte #xC3 + ASCII 'b',
         ;; valid UTF-8 "中" (#xE4 #xB8 #xAD), Enter
         (seq (bytevector 97 #x80 #xFF #xC3 98 #xE4 #xB8 #xAD 13))
         (line (readline-edit "> " (make-byte-feeder seq) out))
         ;; Truncated UTF-8 at EOF: "x" + #xC3 + EOF -> "x" (no NUL inserted)
         (out2 (open-output-string))
         (seq2 (bytevector 120 #xC3))
         (line2 (readline-edit "> " (make-byte-feeder seq2) out2)))
    (and (string=? line "a中")
         (string=? line2 "x"))))

(test-assert "non-tty-readline-fallback"
  (let ((got (parameterize ((current-input-port (open-input-string "hello repl\n"))
                            (current-output-port (open-output-string)))
               (readline "> "))))
    (string=? got "hello repl")))


(test-assert "readline-ctrl-u-ctrl-w-delete-and-eof"
  (let* ((out-w (open-output-string))
         ;; "hello world" + Ctrl-W deletes "world", leaving "hello ".
         (seq-w (bytevector 104 101 108 108 111 32 119 111 114 108 100 23 13))
         (line-w (readline-edit "> " (make-byte-feeder seq-w) out-w))
         (out-u (open-output-string))
         ;; "hello " + Ctrl-U clears the line, then "ok" + Enter.
         (seq-u (bytevector 104 101 108 108 111 32 21 111 107 13))
         (line-u (readline-edit "> " (make-byte-feeder seq-u) out-u))
         ;; "abcd", Left, Left, Delete (ESC[3~) -> "abd", Enter
         (out2 (open-output-string))
         (seq2 (bytevector 97 98 99 100 27 91 68 27 91 68 27 91 51 126 13))
         (line2 (readline-edit "> " (make-byte-feeder seq2) out2))
         ;; Ctrl-D on an empty line is EOF. Trailing "ok" + Enter must not be
         ;; read; a no-op handler would return that text instead.
         (out3 (open-output-string))
         (seq3 (bytevector 4 111 107 13))
         (line3 (readline-edit "> " (make-byte-feeder seq3) out3)))
    (and (string=? line-w "hello ")
         (string=? line-u "ok")
         (string=? line2 "abd")
         (eof-object? line3))))

(test-assert "readline-empty-history-navigation"
  (begin
    (readline-clear-history!)
    (let* ((out (open-output-string))
           ;; Up, Down, Enter on empty history -> ""
           (seq (bytevector 27 91 65 27 91 66 13))
           (line (readline-edit "> " (make-byte-feeder seq) out)))
      (and (null? (readline-history))
           (string=? line "")))))

(test-end "npl-readline")
(finish-tests "npl-readline")
