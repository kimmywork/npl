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
    ; barred identifiers |...|, character literals, line comments, nested
    ; #| ... |# block comments, and prefix tokens ' ` , ,@ #; that require a
    ; following datum).  Returns (values complete? has-token?).
    ; Note: extra closing delimiters return complete? = #t so the reader
    ; reports the syntax error immediately instead of waiting forever.
    (define (repl-scan-input text)
      (let ((n (string-length text)))
        (let loop ((i 0) (depth 0) (in-string #f) (in-bar #f) (escape #f)
                   (block-depth 0) (expect-datum #f) (has-token #f))
          (if (>= i n)
              (values (and (<= depth 0) (not in-string) (not in-bar)
                           (= block-depth 0) (not expect-datum))
                      has-token)
              (let ((ch (string-ref text i)))
                (cond
                  ((> block-depth 0)
                   (cond
                     ((and (char=? ch #\#) (< (+ i 1) n)
                           (char=? (string-ref text (+ i 1)) #\|))
                      (loop (+ i 2) depth #f #f #f (+ block-depth 1) expect-datum has-token))
                     ((and (char=? ch #\|) (< (+ i 1) n)
                           (char=? (string-ref text (+ i 1)) #\#))
                      (loop (+ i 2) depth #f #f #f (- block-depth 1) expect-datum has-token))
                     (else
                      (loop (+ i 1) depth #f #f #f block-depth expect-datum has-token))))
                  (in-string
                   (cond
                     (escape
                      (loop (+ i 1) depth #t #f #f 0 #f #t))
                     ((char=? ch #\\)
                      (loop (+ i 1) depth #t #f #t 0 #f #t))
                     ((char=? ch #\")
                      (loop (+ i 1) depth #f #f #f 0 #f #t))
                     (else
                      (loop (+ i 1) depth #t #f #f 0 #f #t))))
                  (in-bar
                   (cond
                     (escape
                      (loop (+ i 1) depth #f #t #f 0 #f #t))
                     ((char=? ch #\\)
                      (loop (+ i 1) depth #f #t #t 0 #f #t))
                     ((char=? ch #\|)
                      (loop (+ i 1) depth #f #f #f 0 #f #t))
                     (else
                      (loop (+ i 1) depth #f #t #f 0 #f #t))))
                  ((char=? ch #\;)
                   (let skip ((j (+ i 1)))
                     (if (or (>= j n) (char=? (string-ref text j) #\newline))
                         (loop (+ j 1) depth #f #f #f 0 expect-datum has-token)
                         (skip (+ j 1)))))
                  ((and (char=? ch #\#) (< (+ i 1) n)
                        (char=? (string-ref text (+ i 1)) #\|))
                   (loop (+ i 2) depth #f #f #f 1 expect-datum has-token))
                  ((and (char=? ch #\#) (< (+ i 1) n)
                        (char=? (string-ref text (+ i 1)) #\;))
                   ; Datum comment #; requires a following datum.
                   (loop (+ i 2) depth #f #f #f 0 #t #t))
                  ((and (char=? ch #\#) (< (+ i 1) n)
                        (char=? (string-ref text (+ i 1)) #\\))
                   ; Character literal: skip #\ and at least one character.
                   (let ((next (if (< (+ i 2) n) (+ i 3) n)))
                     (loop next depth #f #f #f 0 #f #t)))
                  ((char=? ch #\")
                   (loop (+ i 1) depth #t #f #f 0 #f #t))
                  ((char=? ch #\|)
                   (loop (+ i 1) depth #f #t #f 0 #f #t))
                  ((or (char=? ch #\') (char=? ch #\`))
                   (loop (+ i 1) depth #f #f #f 0 #t #t))
                  ((char=? ch #\,)
                   (let ((next (if (and (< (+ i 1) n)
                                        (char=? (string-ref text (+ i 1)) #\@))
                                   (+ i 2) (+ i 1))))
                     (loop next depth #f #f #f 0 #t #t)))
                  ((or (char=? ch #\() (char=? ch #\[))
                   (loop (+ i 1) (+ depth 1) #f #f #f 0 #f #t))
                  ((or (char=? ch #\)) (char=? ch #\]))
                   (loop (+ i 1) (if (> depth 0) (- depth 1) 0) #f #f #f 0 #f #t))
                  ((repl-whitespace? ch)
                   (loop (+ i 1) depth #f #f #f 0 expect-datum has-token))
                  (else
                   (loop (+ i 1) depth #f #f #f 0 #f #t))))))))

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
    ; Returns eof-object on EOF before any non-empty input, "" when cancelled
    ; via Ctrl-C (READ-LINE-FN returning #f), or the accumulated string once
    ; balanced (or on EOF after partial input so the reader reports an
    ; unexpected-EOF diagnostic).
    (define (repl-read-entry read-line-fn primary-prompt continuation-prompt)
      (let ((first (read-line-fn primary-prompt)))
        (cond
          ((not first) "")
          ((eof-object? first) first)
          ((repl-input-complete? first) first)
          (else
           (let loop ((acc first))
             (let ((next (read-line-fn continuation-prompt)))
               (cond
                 ((not next) "")
                 ((eof-object? next) acc)
                 (else
                  (let ((combined (string-append acc "\n" next)))
                    (if (repl-input-complete? combined)
                        combined
                        (loop combined)))))))))))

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
