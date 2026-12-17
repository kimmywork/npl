; (npl repl) — Reusable interactive REPL support: multiline S-expression
; completeness detection, line-reader accumulator, Tab completion over
; environment bindings and core syntax, and history path resolution.
(define-library (npl repl)
  (export
    repl-input-complete?
    repl-blank-or-comment?
    repl-read-entry
    repl-core-syntax-names
    repl-make-completer
    repl-default-history-path)
  (import
    (scheme base)
    (scheme process-context)
    (only (npl sort) list-sort))
  (begin
    (define (repl-whitespace? ch)
      (or (char=? ch #\space)
          (char=? ch #\tab)
          (char=? ch #\newline)
          (char=? ch #\return)))

    ; Scan TEXT for lexical balance (parentheses/brackets, string literals,
    ; character literals, line comments, and nested #| ... |# block comments).
    ; Returns (values complete? has-token?).
    ; Note: extra closing delimiters return complete? = #t so the reader
    ; reports the syntax error immediately instead of waiting forever.
    (define (repl-scan-input text)
      (let ((n (string-length text)))
        (let loop ((i 0) (depth 0) (in-string #f) (escape #f)
                   (block-depth 0) (has-token #f))
          (if (>= i n)
              (values (and (<= depth 0) (not in-string) (= block-depth 0))
                      has-token)
              (let ((ch (string-ref text i)))
                (cond
                  ((> block-depth 0)
                   (cond
                     ((and (char=? ch #\#) (< (+ i 1) n)
                           (char=? (string-ref text (+ i 1)) #\|))
                      (loop (+ i 2) depth #f #f (+ block-depth 1) has-token))
                     ((and (char=? ch #\|) (< (+ i 1) n)
                           (char=? (string-ref text (+ i 1)) #\#))
                      (loop (+ i 2) depth #f #f (- block-depth 1) has-token))
                     (else
                      (loop (+ i 1) depth #f #f block-depth has-token))))
                  (in-string
                   (cond
                     (escape
                      (loop (+ i 1) depth #t #f 0 #t))
                     ((char=? ch #\\)
                      (loop (+ i 1) depth #t #t 0 #t))
                     ((char=? ch #\")
                      (loop (+ i 1) depth #f #f 0 #t))
                     (else
                      (loop (+ i 1) depth #t #f 0 #t))))
                  ((char=? ch #\;)
                   (let skip ((j (+ i 1)))
                     (if (or (>= j n) (char=? (string-ref text j) #\newline))
                         (loop (+ j 1) depth #f #f 0 has-token)
                         (skip (+ j 1)))))
                  ((and (char=? ch #\#) (< (+ i 1) n)
                        (char=? (string-ref text (+ i 1)) #\|))
                   (loop (+ i 2) depth #f #f 1 has-token))
                  ((and (char=? ch #\#) (< (+ i 1) n)
                        (char=? (string-ref text (+ i 1)) #\\))
                   ; Character literal: skip #\ and at least one character.
                   (let ((next (if (< (+ i 2) n) (+ i 3) n)))
                     (loop next depth #f #f 0 #t)))
                  ((char=? ch #\")
                   (loop (+ i 1) depth #t #f 0 #t))
                  ((or (char=? ch #\() (char=? ch #\[))
                   (loop (+ i 1) (+ depth 1) #f #f 0 #t))
                  ((or (char=? ch #\)) (char=? ch #\]))
                   (loop (+ i 1) (if (> depth 0) (- depth 1) 0) #f #f 0 #t))
                  ((repl-whitespace? ch)
                   (loop (+ i 1) depth #f #f 0 has-token))
                  (else
                   (loop (+ i 1) depth #f #f 0 #t))))))))

    (define (repl-input-complete? text)
      (call-with-values
        (lambda () (repl-scan-input text))
        (lambda (complete? _has-token?) complete?)))

    (define (repl-blank-or-comment? text)
      (call-with-values
        (lambda () (repl-scan-input text))
        (lambda (complete? has-token?)
          (and complete? (not has-token?)))))

    ; Read one complete (possibly multi-line) REPL entry using READ-LINE-FN.
    ; Returns eof-object on EOF before any non-empty input, or the accumulated
    ; string once balanced (or on EOF after partial input so the reader reports
    ; an unexpected-EOF diagnostic).
    (define (repl-read-entry read-line-fn primary-prompt continuation-prompt)
      (let ((first (read-line-fn primary-prompt)))
        (cond
          ((eof-object? first) first)
          ((repl-input-complete? first) first)
          (else
           (let loop ((acc first))
             (let ((next (read-line-fn continuation-prompt)))
               (if (eof-object? next)
                   acc
                   (let ((combined (string-append acc "\n" next)))
                     (if (repl-input-complete? combined)
                         combined
                         (loop combined))))))))))

    (define (repl-core-syntax-names)
      '("and" "begin" "case" "case-lambda" "cond" "cond-expand"
        "define" "define-library" "define-record-type" "define-syntax"
        "define-values" "delay" "delay-force" "do" "exit" "guard" "if"
        "import" "lambda" "let" "let*" "let*-values" "let-syntax"
        "let-values" "letrec" "letrec*" "letrec-syntax" "match" "or"
        "parameterize" "quasiquote" "quote" "set!" "syntax-rules"
        "unless" "when"))

    (define (repl-string-prefix? prefix text)
      (let ((plen (string-length prefix)))
        (and (<= plen (string-length text))
             (string=? prefix (substring text 0 plen)))))

    ; Build a Tab completer for (npl readline) from a zero-arg thunk returning
    ; candidate identifier strings (e.g. from eval-environment-names).
    (define (repl-make-completer candidates-thunk)
      (lambda (prefix)
        (if (= (string-length prefix) 0)
            '()
            (let ((seen '()))
              (for-each
                (lambda (name)
                  (when (and (string? name)
                             (repl-string-prefix? prefix name)
                             (not (member name seen string=?)))
                    (set! seen (cons name seen))))
                (append (repl-core-syntax-names) (candidates-thunk)))
              (list-sort string<? seen)))))

    ; Resolve REPL history file path:
    ; - NPL_HISTORY_FILE="" disables persistence (#f)
    ; - NPL_HISTORY_FILE=<path> uses that path
    ; - otherwise $HOME/.npli_history when HOME is non-empty
    (define (repl-default-history-path)
      (let ((override (get-environment-variable "NPL_HISTORY_FILE")))
        (cond
          ((string? override)
           (if (> (string-length override) 0) override #f))
          (else
           (let ((home (or (get-environment-variable "HOME")
                           (get-environment-variable "USERPROFILE"))))
             (if (and (string? home) (> (string-length home) 0))
                 (string-append home "/.npli_history")
                 #f))))))))
