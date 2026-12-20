;; Lexical scanner for (npl rainbow).
;;
;; Follows NPL / R7RS lexical rules matching (scheme internal frontend):
;;   - `;` line comments
;;   - `#| ... |#` nested block comments
;;   - `"..."` string literals with `\` escapes
;;   - `|...|` escaped symbol identifiers with `\` escapes
;;   - `#\...` character literals (e.g. #\(, #\), #\\, #\newline)
;;   - `( )`, `[ ]`, `{ }` brackets
;;
;; Returns `(values tokens last-code-pos lex-error)` where:
;;   - tokens: list of <rainbow-token> in source order
;;   - last-code-pos: (offset line col) right after the last code token (or #f)
;;   - lex-error: #f or <rainbow-issue> for unclosed string / block comment / bar symbol

(define-record-type <rainbow-token>
  (make-rainbow-token kind text offset end-offset line col first-on-line? prev-code-end)
  rainbow-token?
  (kind rainbow-token-kind)
  (text rainbow-token-text)
  (offset rainbow-token-offset)
  (end-offset rainbow-token-end-offset)
  (line rainbow-token-line)
  (col rainbow-token-col)
  (first-on-line? rainbow-token-first-on-line?)
  (prev-code-end rainbow-token-prev-code-end))

(define-record-type <rainbow-issue>
  (make-rainbow-issue path kind severity line col offset
                      expected open-line open-col open-head confidence message)
  rainbow-issue?
  (path rainbow-issue-path)
  (kind rainbow-issue-kind)
  (severity rainbow-issue-severity)
  (line rainbow-issue-line)
  (col rainbow-issue-col)
  (offset rainbow-issue-offset)
  (expected rainbow-issue-expected)
  (open-line rainbow-issue-open-line)
  (open-col rainbow-issue-open-col)
  (open-head rainbow-issue-open-head)
  (confidence rainbow-issue-confidence)
  (message rainbow-issue-message))

(define (rainbow-open-char? ch)
  (or (char=? ch #\() (char=? ch #\[) (char=? ch #\{)))

(define (rainbow-close-char? ch)
  (or (char=? ch #\)) (char=? ch #\]) (char=? ch #\})))

(define (rainbow-matching-close ch)
  (cond
    ((char=? ch #\() #\))
    ((char=? ch #\[) #\])
    ((char=? ch #\{) #\})
    (else #\))))

(define (rainbow-delimiter? ch)
  (or (char-whitespace? ch)
      (char=? ch #\;)
      (char=? ch #\")
      (char=? ch #\|)
      (rainbow-open-char? ch)
      (rainbow-close-char? ch)))

(define (rainbow-scan-string text i len line col)
  ;; Starts right after opening `"`
  (let loop ((idx i) (ln line) (cl col))
    (cond
      ((>= idx len) (values #f idx ln cl))
      ((char=? (string-ref text idx) #\\)
       (if (< (+ idx 1) len)
           (if (char=? (string-ref text (+ idx 1)) #\newline)
               (loop (+ idx 2) (+ ln 1) 1)
               (loop (+ idx 2) ln (+ cl 2)))
           (values #f (+ idx 1) ln (+ cl 1))))
      ((char=? (string-ref text idx) #\")
       (values #t (+ idx 1) ln (+ cl 1)))
      ((char=? (string-ref text idx) #\newline)
       (loop (+ idx 1) (+ ln 1) 1))
      (else
       (loop (+ idx 1) ln (+ cl 1))))))

(define (rainbow-scan-bar-symbol text i len line col)
  ;; Starts right after opening `|`
  (let loop ((idx i) (ln line) (cl col))
    (cond
      ((>= idx len) (values #f idx ln cl))
      ((char=? (string-ref text idx) #\\)
       (if (< (+ idx 1) len)
           (if (char=? (string-ref text (+ idx 1)) #\newline)
               (loop (+ idx 2) (+ ln 1) 1)
               (loop (+ idx 2) ln (+ cl 2)))
           (values #f (+ idx 1) ln (+ cl 1))))
      ((char=? (string-ref text idx) #\|)
       (values #t (+ idx 1) ln (+ cl 1)))
      ((char=? (string-ref text idx) #\newline)
       (loop (+ idx 1) (+ ln 1) 1))
      (else
       (loop (+ idx 1) ln (+ cl 1))))))

(define (rainbow-scan-block-comment text i len line col)
  ;; Starts right after opening `#|`
  (let loop ((idx i) (ln line) (cl col) (depth 1))
    (cond
      ((= depth 0) (values #t idx ln cl))
      ((>= idx len) (values #f idx ln cl))
      ((and (char=? (string-ref text idx) #\#)
            (< (+ idx 1) len)
            (char=? (string-ref text (+ idx 1)) #\|))
       (loop (+ idx 2) ln (+ cl 2) (+ depth 1)))
      ((and (char=? (string-ref text idx) #\|)
            (< (+ idx 1) len)
            (char=? (string-ref text (+ idx 1)) #\#))
       (loop (+ idx 2) ln (+ cl 2) (- depth 1)))
      ((char=? (string-ref text idx) #\newline)
       (loop (+ idx 1) (+ ln 1) 1 depth))
      (else
       (loop (+ idx 1) ln (+ cl 1) depth)))))

(define (rainbow-scan-char-literal text i len line col)
  ;; Starts at `#\` (idx is index of `#`)
  (let ((char-idx (+ i 2)))
    (if (>= char-idx len)
        (values len line (+ col (- len i)))
        (let ((ch (string-ref text char-idx)))
          (if (char=? ch #\newline)
              (values (+ char-idx 1) (+ line 1) 1)
              (if (rainbow-delimiter? ch)
                  (values (+ char-idx 1) line (+ col 3))
                  (let loop ((j (+ char-idx 1)))
                    (if (and (< j len) (not (rainbow-delimiter? (string-ref text j))))
                        (loop (+ j 1))
                        (values j line (+ col (- j i)))))))))))

(define (rainbow-scan-atom text i len line col)
  (let loop ((j i))
    (if (and (< j len) (not (rainbow-delimiter? (string-ref text j))))
        (loop (+ j 1))
        (values j line (+ col (- j i))))))

(define (rainbow-tokenize path text)
  (let ((len (string-length text)))
    (let loop ((i 0) (line 1) (col 1) (seen-on-line? #f) (last-code-end #f) (acc '()))
      (if (>= i len)
          (values (reverse acc) last-code-end #f)
          (let ((ch (string-ref text i)))
            (cond
              ((char=? ch #\newline)
               (loop (+ i 1) (+ line 1) 1 #f last-code-end acc))
              ((char-whitespace? ch)
               (loop (+ i 1) line (+ col 1) seen-on-line? last-code-end acc))
              ((and (char=? ch #\#) (< (+ i 1) len) (char=? (string-ref text (+ i 1)) #\;))
               (loop (+ i 2) line (+ col 2) seen-on-line? last-code-end acc))
              ((char=? ch #\;)
               ;; Line comment: skip until newline
               (let skip ((j (+ i 1)) (c (+ col 1)))
                 (if (or (>= j len) (char=? (string-ref text j) #\newline))
                     (loop j line c seen-on-line? last-code-end acc)
                     (skip (+ j 1) (+ c 1)))))
              ((and (char=? ch #\#) (< (+ i 1) len) (char=? (string-ref text (+ i 1)) #\|))
               (let-values (((ok? next-i next-ln next-cl)
                             (rainbow-scan-block-comment text (+ i 2) len line (+ col 2))))
                 (if ok?
                     (loop next-i next-ln next-cl
                           (if (= next-ln line) seen-on-line? #f)
                           last-code-end acc)
                     (values (reverse acc) last-code-end
                             (make-rainbow-issue
                               path 'unclosed-comment 'error line col i
                               #f line col "#|" 'high
                               (string-append "unclosed block comment #| opened at "
                                              (number->string line) ":" (number->string col)))))))
              ((char=? ch #\")
               (let-values (((ok? next-i next-ln next-cl)
                             (rainbow-scan-string text (+ i 1) len line (+ col 1))))
                 (if ok?
                     (let* ((end-pos (list next-i next-ln next-cl))
                            (tok (make-rainbow-token 'string "\"" i next-i line col
                                                     (not seen-on-line?) last-code-end)))
                       (loop next-i next-ln next-cl #t end-pos (cons tok acc)))
                     (values (reverse acc) last-code-end
                             (make-rainbow-issue
                               path 'unclosed-string 'error line col i
                               #f line col "\"" 'high
                               (string-append "unclosed string literal opened at "
                                              (number->string line) ":" (number->string col)))))))
              ((char=? ch #\|)
               (let-values (((ok? next-i next-ln next-cl)
                             (rainbow-scan-bar-symbol text (+ i 1) len line (+ col 1))))
                 (if ok?
                     (let* ((end-pos (list next-i next-ln next-cl))
                            (tok (make-rainbow-token 'atom (substring text i next-i)
                                                     i next-i line col
                                                     (not seen-on-line?) last-code-end)))
                       (loop next-i next-ln next-cl #t end-pos (cons tok acc)))
                     (values (reverse acc) last-code-end
                             (make-rainbow-issue
                               path 'unclosed-symbol 'error line col i
                               #f line col "|" 'high
                               (string-append "unclosed |...| symbol opened at "
                                              (number->string line) ":" (number->string col)))))))
              ((and (char=? ch #\#) (< (+ i 1) len) (char=? (string-ref text (+ i 1)) #\\))
               (let-values (((next-i next-ln next-cl)
                             (rainbow-scan-char-literal text i len line col)))
                 (let* ((end-pos (list next-i next-ln next-cl))
                        (tok (make-rainbow-token 'char (substring text i next-i)
                                                 i next-i line col
                                                 (not seen-on-line?) last-code-end)))
                   (loop next-i next-ln next-cl #t end-pos (cons tok acc)))))
              ((rainbow-open-char? ch)
               (let* ((next-i (+ i 1))
                      (next-cl (+ col 1))
                      (end-pos (list next-i line next-cl))
                      (tok (make-rainbow-token 'open (string ch) i next-i line col
                                               (not seen-on-line?) last-code-end)))
                 (loop next-i line next-cl #t end-pos (cons tok acc))))
              ((rainbow-close-char? ch)
               (let* ((next-i (+ i 1))
                      (next-cl (+ col 1))
                      (end-pos (list next-i line next-cl))
                      (tok (make-rainbow-token 'close (string ch) i next-i line col
                                               (not seen-on-line?) last-code-end)))
                 (loop next-i line next-cl #t end-pos (cons tok acc))))
              (else
               (let-values (((next-i next-ln next-cl)
                             (rainbow-scan-atom text i len line col)))
                 (let* ((end-pos (list next-i next-ln next-cl))
                        (tok (make-rainbow-token 'atom (substring text i next-i)
                                                 i next-i line col
                                                 (not seen-on-line?) last-code-end)))
                   (loop next-i next-ln next-cl #t end-pos (cons tok acc)))))))))))
