;; Two-phase paren-imbalance pinpointing, verified auto-fix, and Rust-style ANSI formatting.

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

(define-record-type <rainbow-frame>
  (make-rainbow-frame open-char close-char line col offset head)
  rainbow-frame?
  (open-char rainbow-frame-open-char)
  (close-char rainbow-frame-close-char)
  (line rainbow-frame-line)
  (col rainbow-frame-col)
  (offset rainbow-frame-offset)
  (head rainbow-frame-head set-rainbow-frame-head!))

(define *rainbow-boundary-heads*
  '("define" "define-library" "define-syntax" "define-record-type"
    "define-values" "import" "export" "begin"
    "test-begin" "test-end" "test-equal" "test-assert" "test-error" "test-group"))

(define (rainbow-check-tokens-balanced? tokens)
  (let loop ((rest tokens) (stack '()))
    (if (null? rest)
        (null? stack)
        (let ((tok (car rest)))
          (cond
            ((eq? (rainbow-token-kind tok) 'open)
             (loop (cdr rest)
                   (cons (rainbow-matching-close (string-ref (rainbow-token-text tok) 0)) stack)))
            ((eq? (rainbow-token-kind tok) 'close)
             (let ((ch (string-ref (rainbow-token-text tok) 0)))
               (if (and (pair? stack) (char=? (car stack) ch))
                   (loop (cdr rest) (cdr stack))
                   #f)))
            (else
             (loop (cdr rest) stack)))))))

(define (rainbow-text-balanced? path text)
  (let-values (((tokens _last lex-err) (rainbow-tokenize path text)))
    (and (not lex-err)
         (rainbow-check-tokens-balanced? tokens))))

(define (rainbow-frame-label frame)
  (let ((open-str (string (rainbow-frame-open-char frame)))
        (head (rainbow-frame-head frame)))
    (if head
        (string-append open-str head " ...)")
        open-str)))

(define (rainbow-stack-has-closer? stack ch)
  (any (lambda (f) (char=? (rainbow-frame-close-char f) ch)) stack))

(define (rainbow-retract-matching tentatives ch)
  (let loop ((rest tentatives) (skipped '()))
    (cond
      ((null? rest) (values #f tentatives))
      ((char=? (string-ref (rainbow-issue-expected (car rest)) 0) ch)
       (values #t (append (reverse skipped) (cdr rest))))
      (else
       (loop (cdr rest) (cons (car rest) skipped))))))

(define (rainbow-dedent-confidence cur-col frame next-head)
  (cond
    ((= cur-col 1) 'high)
    ((> (rainbow-frame-col frame) cur-col) 'high)
    ((and next-head (member next-head *rainbow-boundary-heads*)) 'high)
    (else 'medium)))

(define (rainbow-peek-head tokens)
  (and (pair? tokens)
       (eq? (rainbow-token-kind (car tokens)) 'open)
       (pair? (cdr tokens))
       (eq? (rainbow-token-kind (cadr tokens)) 'atom)
       (rainbow-token-text (cadr tokens))))

(define (rainbow-analyze-text path text)
  (let-values (((tokens last-code-pos lex-err) (rainbow-tokenize path text)))
    (cond
      (lex-err (list lex-err))
      ((rainbow-check-tokens-balanced? tokens) '())
      (else
       (let loop ((rest tokens)
                  (stack '())
                  (tentatives '())
                  (confirmed '())
                  (expect-head? #f))
         (if (null? rest)
             (let* ((eof-pos (or last-code-pos (list (string-length text) 1 1)))
                    (eof-off (car eof-pos))
                    (eof-ln (cadr eof-pos))
                    (eof-cl (caddr eof-pos))
                    (eof-issues
                      (map (lambda (frame)
                             (let ((exp-str (string (rainbow-frame-close-char frame))))
                               (make-rainbow-issue
                                 path 'missing-close 'error eof-ln eof-cl eof-off
                                 exp-str
                                 (rainbow-frame-line frame)
                                 (rainbow-frame-col frame)
                                 (rainbow-frame-head frame)
                                 'high
                                 (string-append
                                   "missing '" exp-str "' for "
                                   (rainbow-frame-label frame)
                                   " opened at "
                                   (number->string (rainbow-frame-line frame)) ":"
                                   (number->string (rainbow-frame-col frame))
                                   " (reached end of file)"))))
                           stack)))
               (rainbow-sort-issues (append (reverse confirmed) (reverse tentatives) eof-issues)))
             (let* ((tok (car rest))
                    (kind (rainbow-token-kind tok))
                    (tok-ln (rainbow-token-line tok))
                    (tok-cl (rainbow-token-col tok))
                    (tok-off (rainbow-token-offset tok)))
               (let-values (((stack1 tent1)
                             (if (and (rainbow-token-first-on-line? tok)
                                      (not (eq? kind 'close)))
                                 (let ((next-head (rainbow-peek-head rest))
                                       (ins-pos (or (rainbow-token-prev-code-end tok)
                                                    (list tok-off tok-ln tok-cl))))
                                   (let pop-dedent ((st stack) (tents tentatives))
                                     (if (and (pair? st)
                                              (< (rainbow-frame-line (car st)) tok-ln)
                                              (>= (rainbow-frame-col (car st)) tok-cl))
                                         (let* ((frame (car st))
                                                (exp-str (string (rainbow-frame-close-char frame)))
                                                (conf (rainbow-dedent-confidence tok-cl frame next-head))
                                                (ins-off (car ins-pos))
                                                (ins-ln (cadr ins-pos))
                                                (ins-cl (caddr ins-pos))
                                                (iss (make-rainbow-issue
                                                       path 'missing-close 'error
                                                       ins-ln ins-cl ins-off
                                                       exp-str
                                                       (rainbow-frame-line frame)
                                                       (rainbow-frame-col frame)
                                                       (rainbow-frame-head frame)
                                                       conf
                                                       (string-append
                                                         "missing '" exp-str "' for "
                                                         (rainbow-frame-label frame)
                                                         " opened at "
                                                         (number->string (rainbow-frame-line frame)) ":"
                                                         (number->string (rainbow-frame-col frame))
                                                         " (before "
                                                         (if next-head
                                                             (string-append "(" next-head " ...) ")
                                                             "")
                                                         "at "
                                                         (number->string tok-ln) ":"
                                                         (number->string tok-cl) ")"))))
                                           (pop-dedent (cdr st) (cons iss tents)))
                                         (values st tents))))
                                 (values stack tentatives))))
                 (cond
                   ((eq? kind 'open)
                    (let* ((och (string-ref (rainbow-token-text tok) 0))
                           (cch (rainbow-matching-close och))
                           (frame (make-rainbow-frame och cch tok-ln tok-cl tok-off #f)))
                      (loop (cdr rest) (cons frame stack1) tent1 confirmed #t)))
                   ((eq? kind 'close)
                    (let ((cch (string-ref (rainbow-token-text tok) 0)))
                      (cond
                        ((and (pair? stack1)
                              (char=? (rainbow-frame-close-char (car stack1)) cch))
                         (loop (cdr rest) (cdr stack1) tent1 confirmed #f))
                        ((and (pair? stack1)
                              (rainbow-stack-has-closer? (cdr stack1) cch))
                         (let* ((top (car stack1))
                                (exp-str (string (rainbow-frame-close-char top)))
                                (iss (make-rainbow-issue
                                       path 'missing-close 'error
                                       tok-ln tok-cl tok-off
                                       exp-str
                                       (rainbow-frame-line top)
                                       (rainbow-frame-col top)
                                       (rainbow-frame-head top)
                                       'high
                                       (string-append
                                         "missing '" exp-str "' for "
                                         (rainbow-frame-label top)
                                         " opened at "
                                         (number->string (rainbow-frame-line top)) ":"
                                         (number->string (rainbow-frame-col top))
                                         " before '" (string cch) "'"))))
                           (loop rest (cdr stack1) tent1 (cons iss confirmed) #f)))
                        ((pair? stack1)
                         (let* ((top (car stack1))
                                (exp-str (string (rainbow-frame-close-char top)))
                                (iss (make-rainbow-issue
                                       path 'mismatch 'error
                                       tok-ln tok-cl tok-off
                                       exp-str
                                       (rainbow-frame-line top)
                                       (rainbow-frame-col top)
                                       (rainbow-frame-head top)
                                       'high
                                       (string-append
                                         "mismatched '" (string cch) "': expected '"
                                         exp-str "' to close "
                                         (rainbow-frame-label top)
                                         " opened at "
                                         (number->string (rainbow-frame-line top)) ":"
                                         (number->string (rainbow-frame-col top))))))
                           (loop (cdr rest) (cdr stack1) tent1 (cons iss confirmed) #f)))
                        (else
                         (let-values (((retracted? tent2) (rainbow-retract-matching tent1 cch)))
                           (if retracted?
                               (loop (cdr rest) stack1 tent2 confirmed #f)
                               (let ((iss (make-rainbow-issue
                                            path 'extra-close 'error
                                            tok-ln tok-cl tok-off
                                            #f #f #f #f 'high
                                            (string-append "unexpected extra '"
                                                           (string cch) "'"))))
                                 (loop (cdr rest) stack1 tent1 (cons iss confirmed) #f))))))))
                   (else
                    (when (and expect-head? (eq? kind 'atom) (pair? stack1))
                      (set-rainbow-frame-head! (car stack1) (rainbow-token-text tok)))
                    (loop (cdr rest) stack1 tent1 confirmed #f)))))))))))

(define (rainbow-issue<? a b)
  (let ((pa (rainbow-issue-path a))
        (pb (rainbow-issue-path b)))
    (cond
      ((string<? pa pb) #t)
      ((string>? pa pb) #f)
      ((< (rainbow-issue-offset a) (rainbow-issue-offset b)) #t)
      ((> (rainbow-issue-offset a) (rainbow-issue-offset b)) #f)
      ((< (rainbow-issue-line a) (rainbow-issue-line b)) #t)
      ((> (rainbow-issue-line a) (rainbow-issue-line b)) #f)
      (else (< (rainbow-issue-col a) (rainbow-issue-col b))))))

(define (rainbow-sort-issues issues)
  (list-sort rainbow-issue<? issues))

;; --- Verified Auto-Fix ---

(define (rainbow-fixable-issue? iss)
  (and (memq (rainbow-issue-kind iss) '(missing-close extra-close mismatch)) #t))

(define (rainbow-apply-edits text issues)
  (let* ((fixable (filter rainbow-fixable-issue? issues))
         (indexed (let loop ((xs fixable) (idx 0) (acc '()))
                    (if (null? xs)
                        (reverse acc)
                        (loop (cdr xs) (+ idx 1) (cons (cons idx (car xs)) acc)))))
         (ordered (list-sort
                    (lambda (a b)
                      (let ((oa (rainbow-issue-offset (cdr a)))
                            (ob (rainbow-issue-offset (cdr b))))
                        (if (= oa ob)
                            (> (car a) (car b))
                            (> oa ob))))
                    indexed)))
    (let loop ((rest ordered) (buf text))
      (if (null? rest)
          buf
          (let* ((iss (cdar rest))
                 (kind (rainbow-issue-kind iss))
                 (off (rainbow-issue-offset iss))
                 (blen (string-length buf)))
            (cond
              ((eq? kind 'missing-close)
               (let ((ins (rainbow-issue-expected iss)))
                 (loop (cdr rest)
                       (string-append (substring buf 0 off)
                                      ins
                                      (substring buf off blen)))))
              ((eq? kind 'extra-close)
               (loop (cdr rest)
                     (string-append (substring buf 0 off)
                                    (substring buf (min blen (+ off 1)) blen))))
              ((eq? kind 'mismatch)
               (let ((rep (rainbow-issue-expected iss)))
                 (loop (cdr rest)
                       (string-append (substring buf 0 off)
                                      rep
                                      (substring buf (min blen (+ off 1)) blen)))))
              (else (loop (cdr rest) buf))))))))

(define (rainbow-fix-text path text)
  (let ((issues (rainbow-analyze-text path text)))
    (cond
      ((null? issues) (values #t text '()))
      ((not (every rainbow-fixable-issue? issues))
       (values #f text issues))
      (else
       (let ((patched (rainbow-apply-edits text issues)))
         (if (rainbow-text-balanced? path patched)
             (values #t patched issues)
             (values #f text issues)))))))

;; --- ANSI Rainbow Depth Coloring & Rust-Style Diagnostic Rendering ---

(define *ansi-esc* (string (integer->char 27)))
(define *ansi-reset* (string-append *ansi-esc* "[0m"))
(define *ansi-bold-red* (string-append *ansi-esc* "[1;31m"))
(define *ansi-bold-green* (string-append *ansi-esc* "[1;32m"))
(define *ansi-bold-blue* (string-append *ansi-esc* "[1;34m"))
(define *ansi-bold-cyan* (string-append *ansi-esc* "[1;36m"))
(define *ansi-bold* (string-append *ansi-esc* "[1m"))

(define *rainbow-depth-colors*
  (vector
    (string-append *ansi-esc* "[1;36m")  ; depth 0: bright cyan
    (string-append *ansi-esc* "[1;33m")  ; depth 1: bold yellow
    (string-append *ansi-esc* "[1;35m")  ; depth 2: bold magenta
    (string-append *ansi-esc* "[1;32m")  ; depth 3: bold green
    (string-append *ansi-esc* "[1;34m")  ; depth 4: bold blue
    (string-append *ansi-esc* "[36m")))  ; depth 5: cyan

(define (rainbow-wrap-ansi color? code text)
  (if color?
      (string-append code text *ansi-reset*)
      text))

(define (rainbow-depth-code depth)
  (vector-ref *rainbow-depth-colors*
              (modulo (max 0 depth) (vector-length *rainbow-depth-colors*))))

(define (rainbow-compute-bracket-depths path text)
  ;; Returns alist: ((line . ((col . depth-or-err) ...)) ...)
  ;; depth-or-err is an exact integer >= 0 for normal depth, or 'error for unmatched closer.
  (let-values (((tokens _last _err) (rainbow-tokenize path text)))
    (let loop ((rest tokens) (stack '()) (by-line '()))
      (define (add-mark! ln cl val)
        (let ((p (assv ln by-line)))
          (if p
              (begin (set-cdr! p (cons (cons cl val) (cdr p))) by-line)
              (cons (cons ln (list (cons cl val))) by-line))))
      (if (null? rest)
          by-line
          (let ((tok (car rest)))
            (cond
              ((eq? (rainbow-token-kind tok) 'open)
               (let* ((d (length stack))
                      (cch (rainbow-matching-close (string-ref (rainbow-token-text tok) 0))))
                 (loop (cdr rest)
                       (cons (cons cch d) stack)
                       (add-mark! (rainbow-token-line tok) (rainbow-token-col tok) d))))
              ((eq? (rainbow-token-kind tok) 'close)
               (let ((ch (string-ref (rainbow-token-text tok) 0)))
                 (if (and (pair? stack) (char=? (caar stack) ch))
                     (loop (cdr rest)
                           (cdr stack)
                           (add-mark! (rainbow-token-line tok)
                                      (rainbow-token-col tok)
                                      (cdar stack)))
                     (loop (cdr rest)
                           stack
                           (add-mark! (rainbow-token-line tok)
                                      (rainbow-token-col tok)
                                      'error)))))
              (else
               (loop (cdr rest) stack by-line))))))))

(define (rainbow-colorize-line line-text line-marks color?)
  (if (or (not color?) (null? line-marks))
      line-text
      (let ((len (string-length line-text)))
        (let loop ((i 0) (acc '()))
          (if (>= i len)
              (apply string-append (reverse acc))
              (let* ((col (+ i 1))
                     (mark (assv col line-marks))
                     (ch-str (substring line-text i (+ i 1))))
                (if mark
                    (let ((code (if (eq? (cdr mark) 'error)
                                    *ansi-bold-red*
                                    (rainbow-depth-code (cdr mark)))))
                      (loop (+ i 1) (cons (rainbow-wrap-ansi #t code ch-str) acc)))
                    (loop (+ i 1) (cons ch-str acc)))))))))

(define (rainbow-split-lines text)
  (let ((len (string-length text)))
    (let loop ((i 0) (start 0) (acc '()))
      (cond
        ((>= i len) (list->vector (reverse (cons (substring text start len) acc))))
        ((char=? (string-ref text i) #\newline)
         (let ((end (if (and (> i start) (char=? (string-ref text (- i 1)) #\return))
                        (- i 1)
                        i)))
           (loop (+ i 1) (+ i 1) (cons (substring text start end) acc))))
        (else (loop (+ i 1) start acc))))))

(define (rainbow-pad-left str width)
  (let ((len (string-length str)))
    (if (>= len width)
        str
        (string-append (make-string (- width len) #\space) str))))

(define (rainbow-format-issue-text iss lines-vec depths-alist color?)
  (let* ((kind (rainbow-issue-kind iss))
         (ln (rainbow-issue-line iss))
         (cl (rainbow-issue-col iss))
         (open-ln (rainbow-issue-open-line iss))
         (open-cl (rainbow-issue-open-col iss))
         (tag (string-append (symbol->string (rainbow-issue-severity iss))
                             "[rainbow/" (symbol->string kind) "]"))
         (header (string-append
                   (rainbow-wrap-ansi color? *ansi-bold-red* tag)
                   (rainbow-wrap-ansi color? *ansi-bold* (string-append ": " (rainbow-issue-message iss)))))
         (max-ln (max ln (or open-ln 1)))
         (gutter-w (max 2 (string-length (number->string max-ln))))
         (blank-gutter (string-append (make-string gutter-w #\space) " "
                                      (rainbow-wrap-ansi color? *ansi-bold-blue* "|")))
         (arrow-line (string-append
                       (make-string gutter-w #\space)
                       (rainbow-wrap-ansi color? *ansi-bold-blue* "--> ")
                       (rainbow-issue-path iss) ":"
                       (number->string ln) ":" (number->string cl))))
    (define (line-marks n)
      (let ((p (assv n depths-alist))) (if p (cdr p) '())))
    (define (render-src-line n)
      (let* ((raw (if (and lines-vec (> n 0) (<= n (vector-length lines-vec)))
                      (vector-ref lines-vec (- n 1))
                      ""))
             (colored (rainbow-colorize-line raw (line-marks n) color?)))
        (string-append
          (rainbow-wrap-ansi color? *ansi-bold-blue* (rainbow-pad-left (number->string n) gutter-w))
          " "
          (rainbow-wrap-ansi color? *ansi-bold-blue* "| ")
          colored)))
    (if (not lines-vec)
        (string-append header "\n" arrow-line)
        (let* ((show-open? (and open-ln open-cl (not (= open-ln ln))
                                (> open-ln 0) (<= open-ln (vector-length lines-vec))))
               (open-block
                 (if show-open?
                     (let* ((open-caret (string-append
                                          blank-gutter " "
                                          (make-string (max 0 (- open-cl 1)) #\space)
                                          (rainbow-wrap-ansi color? *ansi-bold-cyan*
                                                             "^ unclosed opener here")))
                            (gap (if (> (- ln open-ln) 1)
                                     (list (rainbow-wrap-ansi color? *ansi-bold-blue*
                                                              (string-append (rainbow-pad-left "..." gutter-w) " |")))
                                     '())))
                       (append (list (render-src-line open-ln) open-caret) gap))
                     '()))
               (hint-text
                 (cond
                   ((and (eq? kind 'missing-close) (rainbow-issue-expected iss))
                    (rainbow-wrap-ansi color? *ansi-bold-green*
                                       (string-append "^ insert '" (rainbow-issue-expected iss) "' here")))
                   ((and (eq? kind 'mismatch) (rainbow-issue-expected iss))
                    (rainbow-wrap-ansi color? *ansi-bold-red*
                                       (string-append "^ expected '" (rainbow-issue-expected iss) "'")))
                   ((eq? kind 'extra-close)
                    (rainbow-wrap-ansi color? *ansi-bold-red* "^ unexpected closing bracket"))
                   (else
                    (rainbow-wrap-ansi color? *ansi-bold-red* "^"))))
               (caret-line (string-append
                             blank-gutter " "
                             (make-string (max 0 (- cl 1)) #\space)
                             hint-text))
               (parts (append (list header arrow-line blank-gutter)
                              open-block
                              (list (render-src-line ln) caret-line blank-gutter))))
          (string-join parts "\n")))))

(define (rainbow-format-text issues source-map color?)
  ;; source-map: alist of (path . (lines-vec . depths-alist))
  (if (null? issues)
      ""
      (string-append
        (string-join
          (map (lambda (iss)
                 (let ((entry (assoc (rainbow-issue-path iss) source-map)))
                   (rainbow-format-issue-text
                     iss
                     (and entry (cadr entry))
                     (if entry (cddr entry) '())
                     color?)))
               issues)
          "\n")
        "\n")))

(define (rainbow-issue->json-obj iss)
  `((path . ,(rainbow-issue-path iss))
    (line . ,(rainbow-issue-line iss))
    (col . ,(rainbow-issue-col iss))
    (offset . ,(rainbow-issue-offset iss))
    (kind . ,(symbol->string (rainbow-issue-kind iss)))
    (severity . ,(symbol->string (rainbow-issue-severity iss)))
    (confidence . ,(symbol->string (rainbow-issue-confidence iss)))
    (expected . ,(or (rainbow-issue-expected iss) (json-null)))
    (open-line . ,(or (rainbow-issue-open-line iss) (json-null)))
    (open-col . ,(or (rainbow-issue-open-col iss) (json-null)))
    (open-head . ,(or (rainbow-issue-open-head iss) (json-null)))
    (message . ,(rainbow-issue-message iss))))

(define (rainbow-format-json issues)
  (string-append
    (json->string
      `((version . 1)
        (issues . ,(list->vector (map rainbow-issue->json-obj issues)))))
    "\n"))
