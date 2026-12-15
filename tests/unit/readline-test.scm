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
  (begin (readline-set-completer!
    (lambda (prefix)
      (if (string=? prefix "def")
          '("define" "define-syntax")
          '())))
  (let* ((out (open-output-string))
         ;; Type "def", Tab -> completes common prefix "define", Enter
         (seq (bytevector 100 101 102 9 13))
         (line (readline-edit "> " (make-byte-feeder seq) out))
         (has-comp (procedure? (readline-completer)))
         (cols (readline-terminal-columns))
         (is-tty (boolean? (readline-tty?))))
    (readline-set-completer! #f)
    (and (string=? line "define")
         has-comp
         (>= cols 1)
         is-tty))))

(test-assert "non-tty-readline-fallback"
  (let ((got (parameterize ((current-input-port (open-input-string "hello repl\n"))
                            (current-output-port (open-output-string)))
               (readline "> "))))
    (string=? got "hello repl")))

(test-end "npl-readline")
(finish-tests "npl-readline")
