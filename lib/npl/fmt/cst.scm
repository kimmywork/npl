;;; lib/npl/fmt/cst.scm — Lossless CST / Trivia lexer & parser for NPL R7RS Scheme
;;; Preserves all comments (;, ;;, ;;;, ;;;;, #|...|#, #;), exact tokens,
;;; reader prefixes (', `, ,, ,@, #(, #u8(, #n=), neoteric calls under #!curly-infix,
;;; and source spans (line/col/offset).

(define-record-type <cst-span>
  (make-cst-span start-offset end-offset start-line start-col end-line end-col)
  cst-span?
  (start-offset cst-span-start-offset)
  (end-offset cst-span-end-offset)
  (start-line cst-span-start-line)
  (start-col cst-span-start-col)
  (end-line cst-span-end-line)
  (end-col cst-span-end-col))

(define-record-type <cst-token>
  (make-cst-token kind text span)
  cst-token?
  (kind cst-token-kind)
  (text cst-token-text)
  (span cst-token-span))

;;; CST Node kinds:
;;;   'document       children: list of nodes/trivia
;;;   'list           value: (open . close) where open is "(" | "[" | "{", children: list
;;;   'vector         value: ("#(" . ")"), children: list
;;;   'bytevector     value: ("#u8(" . ")"), children: list
;;;   'neoteric       value: #f, children: (base call1 ...) rendered with zero space
;;;   'prefix         value: "'" | "`" | "," | ",@" | "#;" | "#n=", children: (trivia... target)
;;;   'atom           value: <cst-token> (symbol, number, string, char, boolean, dot, keyword)
;;;   'line-comment   value: string (without trailing \n), span: <cst-span>
;;;   'block-comment  value: string, span: <cst-span>
;;;   'newline        value: count (exact integer >= 1), span: <cst-span>

(define-record-type <cst-node>
  (make-cst-node kind value children span)
  cst-node?
  (kind cst-node-kind)
  (value cst-node-value)
  (children cst-node-children)
  (span cst-node-span))

(define-record-type <cst-error>
  (make-cst-error message line col offset)
  cst-error?
  (message cst-error-message)
  (line cst-error-line)
  (col cst-error-col)
  (offset cst-error-offset))

(define (cst-delimiter? ch)
  (or (char-whitespace? ch)
      (memv ch '(#\( #\) #\[ #\] #\{ #\} #\" #\;))))

;;; Normalize CRLF/CR to LF ONLY outside string literals, barred identifiers, and char literals.
(define (cst-normalize-newlines str)
  (let ((len (string-length str)))
    (let loop ((i 0) (mode 'normal) (acc '()))
      (if (>= i len)
          (list->string (reverse acc))
          (let ((ch (string-ref str i)))
            (cond
              ((eq? mode 'string)
               (cond
                 ((and (char=? ch #\\) (< (+ i 1) len))
                  (loop (+ i 2) 'string (cons (string-ref str (+ i 1)) (cons ch acc))))
                 ((char=? ch #\")
                  (loop (+ i 1) 'normal (cons ch acc)))
                 (else
                  (loop (+ i 1) 'string (cons ch acc)))))
              ((eq? mode 'bar)
               (cond
                 ((and (char=? ch #\\) (< (+ i 1) len))
                  (loop (+ i 2) 'bar (cons (string-ref str (+ i 1)) (cons ch acc))))
                 ((char=? ch #\|)
                  (loop (+ i 1) 'normal (cons ch acc)))
                 (else
                  (loop (+ i 1) 'bar (cons ch acc)))))
              ((eq? mode 'line-comment)
               (if (char=? ch #\return)
                   (if (and (< (+ i 1) len) (char=? (string-ref str (+ i 1)) #\newline))
                       (loop (+ i 2) 'normal (cons #\newline acc))
                       (loop (+ i 1) 'normal (cons #\newline acc)))
                   (if (char=? ch #\newline)
                       (loop (+ i 1) 'normal (cons ch acc))
                       (loop (+ i 1) 'line-comment (cons ch acc)))))
              (else
               (cond
                 ((char=? ch #\")
                  (loop (+ i 1) 'string (cons ch acc)))
                 ((char=? ch #\|)
                  (loop (+ i 1) 'bar (cons ch acc)))
                 ((char=? ch #\;)
                  (loop (+ i 1) 'line-comment (cons ch acc)))
                 ((and (char=? ch #\#) (< (+ i 2) len) (char=? (string-ref str (+ i 1)) #\\))
                  (loop (+ i 3) 'normal
                        (cons (string-ref str (+ i 2))
                              (cons (string-ref str (+ i 1))
                                    (cons ch acc)))))
                 ((char=? ch #\return)
                  (if (and (< (+ i 1) len) (char=? (string-ref str (+ i 1)) #\newline))
                      (loop (+ i 2) 'normal (cons #\newline acc))
                      (loop (+ i 1) 'normal (cons #\newline acc))))
                 (else
                  (loop (+ i 1) 'normal (cons ch acc)))))))))))

(define (cst-ascii-digit? ch)
  (and (char>=? ch #\0) (char<=? ch #\9)))

;;; Tokenize source string into a lossless list of <cst-token>.
;;; Returns (values tokens #f) or (values #f <cst-error>).
(define (cst-tokenize raw-src)
  (let* ((src (cst-normalize-newlines raw-src))
         (len (string-length src)))
    (define (scan-string start line col)
      (let loop ((i (+ start 1)) (l line) (c (+ col 1)))
        (cond
          ((>= i len)
           (values #f (make-cst-error "unterminated string literal" line col start)))
          ((char=? (string-ref src i) #\\)
           (if (>= (+ i 1) len)
               (values #f (make-cst-error "unterminated string escape" l c i))
               (let ((next (string-ref src (+ i 1))))
                 (if (char=? next #\newline)
                     (loop (+ i 2) (+ l 1) 0)
                     (loop (+ i 2) l (+ c 2))))))
          ((char=? (string-ref src i) #\")
           (let ((end (+ i 1)))
             (values (make-cst-token 'string
                                     (substring src start end)
                                     (make-cst-span start end line col l (+ c 1)))
                     end l (+ c 1))))
          ((char=? (string-ref src i) #\newline)
           (loop (+ i 1) (+ l 1) 0))
          (else
           (loop (+ i 1) l (+ c 1))))))

    (define (scan-block-comment start line col)
      (let loop ((i (+ start 2)) (l line) (c (+ col 2)) (depth 1))
        (cond
          ((= depth 0)
           (values (make-cst-token 'block-comment
                                   (substring src start i)
                                   (make-cst-span start i line col l c))
                   i l c))
          ((>= i len)
           (values #f (make-cst-error "unterminated block comment #| ... |#" line col start)))
          ((and (char=? (string-ref src i) #\#)
                (< (+ i 1) len)
                (char=? (string-ref src (+ i 1)) #\|))
           (loop (+ i 2) l (+ c 2) (+ depth 1)))
          ((and (char=? (string-ref src i) #\|)
                (< (+ i 1) len)
                (char=? (string-ref src (+ i 1)) #\#))
           (loop (+ i 2) l (+ c 2) (- depth 1)))
          ((char=? (string-ref src i) #\newline)
           (loop (+ i 1) (+ l 1) 0 depth))
          (else
           (loop (+ i 1) l (+ c 1) depth)))))

    ;;; Scan an identifier/atom that may contain one or more `|...|` barred segments
    ;;; (e.g., `|a b|`, `|a|b`, `foo|b a|bar`).
    (define (scan-identifier start line col)
      (let loop ((i start) (l line) (c col) (in-bar? #f) (saw-bar? #f))
        (cond
          ((>= i len)
           (if in-bar?
               (values #f (make-cst-error "unterminated vertical-bar identifier" line col start))
               (let ((text (substring src start i)))
                 (values (make-cst-token (if saw-bar? 'symbol (classify-atom text))
                                         text
                                         (make-cst-span start i line col l c))
                         i l c))))
          (in-bar?
           (let ((ch (string-ref src i)))
             (cond
               ((char=? ch #\\)
                (if (>= (+ i 1) len)
                    (values #f (make-cst-error "unterminated escape in identifier" l c i))
                    (if (char=? (string-ref src (+ i 1)) #\newline)
                        (loop (+ i 2) (+ l 1) 0 #t #t)
                        (loop (+ i 2) l (+ c 2) #t #t))))
               ((char=? ch #\|)
                (loop (+ i 1) l (+ c 1) #f #t))
               ((char=? ch #\newline)
                (loop (+ i 1) (+ l 1) 0 #t #t))
               (else
                (loop (+ i 1) l (+ c 1) #t #t)))))
          (else
           (let ((ch (string-ref src i)))
             (cond
               ((char=? ch #\|)
                (loop (+ i 1) l (+ c 1) #t #t))
               ((cst-delimiter? ch)
                (let ((text (substring src start i)))
                  (values (make-cst-token (if saw-bar? 'symbol (classify-atom text))
                                          text
                                          (make-cst-span start i line col l c))
                          i l c)))
               (else
                (loop (+ i 1) l (+ c 1) #f saw-bar?))))))))

    (define (classify-atom text)
      (cond
        ((string=? text ".") 'dot)
        ((or (string=? text "#t") (string=? text "#f")
             (string=? text "#true") (string=? text "#false"))
         'boolean)
        ((and (> (string-length text) 1)
              (char=? (string-ref text 0) #\#)
              (char=? (string-ref text 1) #\\))
         'char)
        ((and (> (string-length text) 1)
              (or (char=? (string-ref text (- (string-length text) 1)) #\:)
                  (and (char=? (string-ref text 0) #\#)
                       (char=? (string-ref text 1) #\:))))
         'keyword)
        ((string->number text) 'number)
        (else 'symbol)))

    (let loop ((i 0) (line 0) (col 0) (acc '()))
      (if (>= i len)
          (values (reverse acc) #f)
          (let ((ch (string-ref src i)))
            (cond
              ;; Newline
              ((char=? ch #\newline)
               (let ((tok (make-cst-token 'newline "\n"
                                          (make-cst-span i (+ i 1) line col (+ line 1) 0))))
                 (loop (+ i 1) (+ line 1) 0 (cons tok acc))))
              ;; Horizontal whitespace (spaces/tabs) — skipped as trivia separator
              ((or (char=? ch #\space) (char=? ch #\tab))
               (loop (+ i 1) line (+ col 1) acc))
              ;; Line comment
              ((char=? ch #\;)
               (let cloop ((j i))
                 (if (or (>= j len) (char=? (string-ref src j) #\newline))
                     (let* ((text (substring src i j))
                            (end-col (+ col (- j i)))
                            (tok (make-cst-token 'line-comment text
                                                 (make-cst-span i j line col line end-col))))
                       (loop j line end-col (cons tok acc)))
                     (cloop (+ j 1)))))
              ;; Delimiters
              ((char=? ch #\()
               (loop (+ i 1) line (+ col 1)
                     (cons (make-cst-token 'open-paren "("
                                           (make-cst-span i (+ i 1) line col line (+ col 1)))
                           acc)))
              ((char=? ch #\))
               (loop (+ i 1) line (+ col 1)
                     (cons (make-cst-token 'close-paren ")"
                                           (make-cst-span i (+ i 1) line col line (+ col 1)))
                           acc)))
              ((char=? ch #\[)
               (loop (+ i 1) line (+ col 1)
                     (cons (make-cst-token 'open-bracket "["
                                           (make-cst-span i (+ i 1) line col line (+ col 1)))
                           acc)))
              ((char=? ch #\])
               (loop (+ i 1) line (+ col 1)
                     (cons (make-cst-token 'close-bracket "]"
                                           (make-cst-span i (+ i 1) line col line (+ col 1)))
                           acc)))
              ((char=? ch #\{)
               (loop (+ i 1) line (+ col 1)
                     (cons (make-cst-token 'open-brace "{"
                                           (make-cst-span i (+ i 1) line col line (+ col 1)))
                           acc)))
              ((char=? ch #\})
               (loop (+ i 1) line (+ col 1)
                     (cons (make-cst-token 'close-brace "}"
                                           (make-cst-span i (+ i 1) line col line (+ col 1)))
                           acc)))
              ;; Quote / Quasiquote / Unquote / Unquote-splicing
              ((char=? ch #\')
               (loop (+ i 1) line (+ col 1)
                     (cons (make-cst-token 'prefix "'"
                                           (make-cst-span i (+ i 1) line col line (+ col 1)))
                           acc)))
              ((char=? ch #\`)
               (loop (+ i 1) line (+ col 1)
                     (cons (make-cst-token 'prefix "`"
                                           (make-cst-span i (+ i 1) line col line (+ col 1)))
                           acc)))
              ((char=? ch #\,)
               (if (and (< (+ i 1) len) (char=? (string-ref src (+ i 1)) #\@))
                   (loop (+ i 2) line (+ col 2)
                         (cons (make-cst-token 'prefix ",@"
                                               (make-cst-span i (+ i 2) line col line (+ col 2)))
                               acc))
                   (loop (+ i 1) line (+ col 1)
                         (cons (make-cst-token 'prefix ","
                                               (make-cst-span i (+ i 1) line col line (+ col 1)))
                               acc))))
              ;; String literal
              ((char=? ch #\")
               (call-with-values (lambda () (scan-string i line col))
                 (lambda (tok-or-f . rest)
                   (if (not tok-or-f)
                       (values #f (car rest))
                       (loop (car rest) (cadr rest) (caddr rest) (cons tok-or-f acc))))))
              ;; Pipe-escaped or mixed barred identifier
              ((char=? ch #\|)
               (call-with-values (lambda () (scan-identifier i line col))
                 (lambda (tok-or-f . rest)
                   (if (not tok-or-f)
                       (values #f (car rest))
                       (loop (car rest) (cadr rest) (caddr rest) (cons tok-or-f acc))))))
              ;; Hash dispatch (#|, #;, #(, #u8(, #n=, #n#, #\, #t/#f, etc.)
              ((char=? ch #\#)
               (cond
                 ((and (< (+ i 1) len) (char=? (string-ref src (+ i 1)) #\|))
                  (call-with-values (lambda () (scan-block-comment i line col))
                    (lambda (tok-or-f . rest)
                      (if (not tok-or-f)
                          (values #f (car rest))
                          (loop (car rest) (cadr rest) (caddr rest) (cons tok-or-f acc))))))
                 ((and (< (+ i 1) len) (char=? (string-ref src (+ i 1)) #\;))
                  (loop (+ i 2) line (+ col 2)
                        (cons (make-cst-token 'prefix "#;"
                                              (make-cst-span i (+ i 2) line col line (+ col 2)))
                              acc)))
                 ((and (< (+ i 1) len) (char=? (string-ref src (+ i 1)) #\())
                  (loop (+ i 2) line (+ col 2)
                        (cons (make-cst-token 'open-vector "#("
                                              (make-cst-span i (+ i 2) line col line (+ col 2)))
                              acc)))
                 ((and (<= (+ i 4) len) (string=? (substring src i (+ i 4)) "#u8("))
                  (loop (+ i 4) line (+ col 4)
                        (cons (make-cst-token 'open-bytevector "#u8("
                                              (make-cst-span i (+ i 4) line col line (+ col 4)))
                              acc)))
                 ;; Datum label definition `#n=` or reference `#n#`
                 ((and (< (+ i 1) len) (cst-ascii-digit? (string-ref src (+ i 1))))
                  (let dloop ((j (+ i 1)))
                    (cond
                      ((and (< j len) (cst-ascii-digit? (string-ref src j)))
                       (dloop (+ j 1)))
                      ((and (< j len) (char=? (string-ref src j) #\=))
                       (let* ((end (+ j 1))
                              (text (substring src i end))
                              (end-col (+ col (- end i))))
                         (loop end line end-col
                               (cons (make-cst-token 'prefix text
                                                     (make-cst-span i end line col line end-col))
                                     acc))))
                      ((and (< j len) (char=? (string-ref src j) #\#))
                       (let* ((end (+ j 1))
                              (text (substring src i end))
                              (end-col (+ col (- end i))))
                         (loop end line end-col
                               (cons (make-cst-token 'symbol text
                                                     (make-cst-span i end line col line end-col))
                                     acc))))
                      (else
                       (let aloop ((k j))
                         (if (or (>= k len) (cst-delimiter? (string-ref src k)))
                             (let* ((text (substring src i k))
                                    (end-col (+ col (- k i))))
                               (loop k line end-col
                                     (cons (make-cst-token (classify-atom text) text
                                                           (make-cst-span i k line col line end-col))
                                           acc)))
                             (aloop (+ k 1))))))))
                 ((and (< (+ i 2) len) (char=? (string-ref src (+ i 1)) #\\))
                  ;; Character literal: #\a, #\space, #\(, #\;
                  (let ((c2 (string-ref src (+ i 2))))
                    (if (cst-delimiter? c2)
                        (let ((end (+ i 3)))
                          (loop end line (+ col 3)
                                (cons (make-cst-token 'char
                                                      (substring src i end)
                                                      (make-cst-span i end line col line (+ col 3)))
                                      acc)))
                        (let aloop ((j (+ i 3)))
                          (if (or (>= j len) (cst-delimiter? (string-ref src j)))
                              (let ((end-col (+ col (- j i))))
                                (loop j line end-col
                                      (cons (make-cst-token 'char
                                                            (substring src i j)
                                                            (make-cst-span i j line col line end-col))
                                            acc)))
                              (aloop (+ j 1)))))))
                 (else
                  (let aloop ((j (+ i 1)))
                    (if (or (>= j len) (cst-delimiter? (string-ref src j)))
                        (let* ((text (substring src i j))
                               (end-col (+ col (- j i))))
                          (loop j line end-col
                                (cons (make-cst-token (classify-atom text) text
                                                      (make-cst-span i j line col line end-col))
                                      acc)))
                        (aloop (+ j 1)))))))
              ;; General atom (symbol / number / dot / keyword, possibly containing `|...|`)
              (else
               (call-with-values (lambda () (scan-identifier i line col))
                 (lambda (tok-or-f . rest)
                   (if (not tok-or-f)
                       (values #f (car rest))
                       (loop (car rest) (cadr rest) (caddr rest) (cons tok-or-f acc))))))))))))

(define (merge-spans s1 s2)
  (make-cst-span (cst-span-start-offset s1)
                 (cst-span-end-offset s2)
                 (cst-span-start-line s1)
                 (cst-span-start-col s1)
                 (cst-span-end-line s2)
                 (cst-span-end-col s2)))

(define (cst-trivia-node? node)
  (memq (cst-node-kind node) '(newline line-comment block-comment)))

(define (cst-datum-comment-node? node)
  (and (eq? (cst-node-kind node) 'prefix)
       (string=? (cst-node-value node) "#;")))

(define (cst-dot-node? node)
  (and (eq? (cst-node-kind node) 'atom)
       (eq? (cst-token-kind (cst-node-value node)) 'dot)))

(define (cst-valid-byte? node)
  (and (eq? (cst-node-kind node) 'atom)
       (let* ((tok (cst-node-value node))
              (n (string->number (cst-token-text tok))))
         (and (integer? n) (exact? n) (>= n 0) (<= n 255)))))

;;; Validate datum syntax inside a delimited node without evaluating source.
(define (validate-delimited-children node-kind open-str children)
  (let ((datums (let loop ((cs children) (acc '()))
                  (cond
                    ((null? cs) (reverse acc))
                    ((or (cst-trivia-node? (car cs))
                         (cst-datum-comment-node? (car cs)))
                     (loop (cdr cs) acc))
                    (else (loop (cdr cs) (cons (car cs) acc)))))))
    (cond
      ((eq? node-kind 'bytevector)
       (let loop ((ds datums))
         (cond
           ((null? ds) #f)
           ((not (cst-valid-byte? (car ds)))
            (let ((sp (cst-node-span (car ds))))
              (make-cst-error "invalid bytevector element (expected exact integer 0..255)"
                              (cst-span-start-line sp)
                              (cst-span-start-col sp)
                              (cst-span-start-offset sp))))
           (else (loop (cdr ds))))))
      ((eq? node-kind 'vector)
       (let loop ((ds datums))
         (cond
           ((null? ds) #f)
           ((cst-dot-node? (car ds))
            (let ((sp (cst-node-span (car ds))))
              (make-cst-error "unexpected '.' in vector literal"
                              (cst-span-start-line sp)
                              (cst-span-start-col sp)
                              (cst-span-start-offset sp))))
           (else (loop (cdr ds))))))
      ((and (eq? node-kind 'list) (not (string=? open-str "{")))
       ;; Validate dotted list syntax: '.' cannot be first, cannot be last,
       ;; cannot appear more than once, and must be followed by exactly 1 datum.
       (let loop ((ds datums) (idx 0))
         (cond
           ((null? ds) #f)
           ((cst-dot-node? (car ds))
            (let ((sp (cst-node-span (car ds))))
              (cond
                ((= idx 0)
                 (make-cst-error "unexpected '.' at start of list"
                                 (cst-span-start-line sp)
                                 (cst-span-start-col sp)
                                 (cst-span-start-offset sp)))
                ((or (null? (cdr ds))
                     (not (null? (cddr ds)))
                     (cst-dot-node? (cadr ds)))
                 (make-cst-error "invalid dotted list syntax"
                                 (cst-span-start-line sp)
                                 (cst-span-start-col sp)
                                 (cst-span-start-offset sp)))
                (else #f))))
           (else (loop (cdr ds) (+ idx 1))))))
      (else #f))))

(define (cst-update-curly-state node curly?)
  (if (and (eq? (cst-node-kind node) 'atom)
           (eq? (cst-token-kind (cst-node-value node)) 'symbol))
      (let ((txt (cst-token-text (cst-node-value node))))
        (cond
          ((string=? txt "#!curly-infix") #t)
          ((string=? txt "#!no-curly-infix") #f)
          (else curly?)))
      curly?))

;;; Parse a token stream into a root <cst-node> of kind 'document.
;;; Returns (values doc-node #f) or (values #f <cst-error>).
(define (cst-parse raw-src)
  (call-with-values (lambda () (cst-tokenize raw-src))
    (lambda (tokens err)
      (if err
          (values #f err)
          (parse-document tokens)))))

(define (parse-document tokens)
  (let loop ((rest tokens) (acc '()) (curly? #f))
    (if (null? rest)
        (let* ((nodes (reverse acc))
               (span (if (null? nodes)
                         (make-cst-span 0 0 0 0 0 0)
                         (merge-spans (cst-node-span (car nodes))
                                      (cst-node-span (car acc))))))
          (values (make-cst-node 'document #f nodes span) #f))
        (let ((tok (car rest)))
          (cond
            ((memq (cst-token-kind tok) '(close-paren close-bracket close-brace))
             (let ((sp (cst-token-span tok)))
               (values #f (make-cst-error
                           (string-append "unexpected closing delimiter " (cst-token-text tok))
                           (cst-span-start-line sp)
                           (cst-span-start-col sp)
                           (cst-span-start-offset sp)))))
            (else
             (call-with-values (lambda () (parse-item rest curly?))
               (lambda (node next-rest next-curly? err)
                 (if err
                     (values #f err)
                     (loop next-rest (cons node acc) next-curly?))))))))))

(define (parse-item tokens curly?)
  (call-with-values (lambda () (parse-base-item tokens curly?))
    (lambda (node rest next-curly? err)
      (if (or err
              (not next-curly?)
              (cst-trivia-node? node)
              (cst-datum-comment-node? node))
          (values node rest next-curly? err)
          ;; Under #!curly-infix, attach immediately adjacent (...), [...], {...}
          ;; calls (zero trivia/whitespace between tokens) as a 'neoteric node.
          (let nloop ((cur node) (r rest) (calls '()))
            (if (and (pair? r)
                     (memq (cst-token-kind (car r)) '(open-paren open-bracket open-brace))
                     (= (cst-span-end-offset (cst-node-span cur))
                        (cst-span-start-offset (cst-token-span (car r)))))
                (call-with-values (lambda () (parse-base-item r next-curly?))
                  (lambda (call-node next-r nc2 cerr)
                    (if cerr
                        (values #f '() nc2 cerr)
                        (nloop call-node next-r (cons call-node calls)))))
                (if (null? calls)
                    (values node r next-curly? #f)
                    (let* ((all-parts (cons node (reverse calls)))
                           (last-part (car calls)))
                      (values (make-cst-node 'neoteric
                                             #f
                                             all-parts
                                             (merge-spans (cst-node-span node)
                                                          (cst-node-span last-part)))
                              r next-curly? #f)))))))))

(define (parse-base-item tokens curly?)
  (let* ((tok (car tokens))
         (kind (cst-token-kind tok))
         (sp (cst-token-span tok)))
    (cond
      ((eq? kind 'newline)
       (let nloop ((rest (cdr tokens)) (count 1) (last-sp sp))
         (if (and (pair? rest) (eq? (cst-token-kind (car rest)) 'newline))
             (nloop (cdr rest) (+ count 1) (cst-token-span (car rest)))
             (values (make-cst-node 'newline count '() (merge-spans sp last-sp))
                     rest curly? #f))))
      ((eq? kind 'line-comment)
       (values (make-cst-node 'line-comment (cst-token-text tok) '() sp)
               (cdr tokens) curly? #f))
      ((eq? kind 'block-comment)
       (values (make-cst-node 'block-comment (cst-token-text tok) '() sp)
               (cdr tokens) curly? #f))
      ((eq? kind 'open-paren)
       (parse-delimited 'list "(" 'close-paren ")" sp (cdr tokens) curly?))
      ((eq? kind 'open-bracket)
       (parse-delimited 'list "[" 'close-bracket "]" sp (cdr tokens) curly?))
      ((eq? kind 'open-brace)
       (parse-delimited 'list "{" 'close-brace "}" sp (cdr tokens) curly?))
      ((eq? kind 'open-vector)
       (parse-delimited 'vector "#(" 'close-paren ")" sp (cdr tokens) curly?))
      ((eq? kind 'open-bytevector)
       (parse-delimited 'bytevector "#u8(" 'close-paren ")" sp (cdr tokens) curly?))
      ((eq? kind 'prefix)
       (parse-prefix tok (cdr tokens) curly?))
      (else
       (let* ((node (make-cst-node 'atom tok '() sp))
              (next-curly? (cst-update-curly-state node curly?)))
         (values node (cdr tokens) next-curly? #f))))))

(define (parse-prefix prefix-tok tokens curly?)
  (let ((sp (cst-token-span prefix-tok)))
    (let loop ((rest tokens) (trivia '()))
      (cond
        ((null? rest)
         (values #f '() curly?
                 (make-cst-error
                  (string-append "dangling prefix " (cst-token-text prefix-tok))
                  (cst-span-start-line sp)
                  (cst-span-start-col sp)
                  (cst-span-start-offset sp))))
        ((memq (cst-token-kind (car rest)) '(newline line-comment block-comment))
         (call-with-values (lambda () (parse-base-item rest curly?))
           (lambda (tnode next-rest nc err)
             (if err
                 (values #f '() nc err)
                 (loop next-rest (cons tnode trivia))))))
        ((memq (cst-token-kind (car rest)) '(close-paren close-bracket close-brace))
         (let ((csp (cst-token-span (car rest))))
           (values #f '() curly?
                   (make-cst-error
                    (string-append "unexpected " (cst-token-text (car rest))
                                   " after prefix " (cst-token-text prefix-tok))
                    (cst-span-start-line csp)
                    (cst-span-start-col csp)
                    (cst-span-start-offset csp)))))
        (else
         (call-with-values (lambda () (parse-item rest curly?))
           (lambda (target next-rest next-curly? err)
             (if err
                 (values #f '() next-curly? err)
                 (values (make-cst-node 'prefix
                                        (cst-token-text prefix-tok)
                                        (append (reverse trivia) (list target))
                                        (merge-spans sp (cst-node-span target)))
                         next-rest next-curly? #f)))))))))

(define (parse-delimited node-kind open-str close-kind close-str open-sp tokens curly?)
  (let loop ((rest tokens) (acc '()) (cur-curly? curly?))
    (cond
      ((null? rest)
       (values #f '() cur-curly?
               (make-cst-error
                (string-append "unclosed " open-str " (expected " close-str ")")
                (cst-span-start-line open-sp)
                (cst-span-start-col open-sp)
                (cst-span-start-offset open-sp))))
      ((eq? (cst-token-kind (car rest)) close-kind)
       (let* ((close-sp (cst-token-span (car rest)))
              (children (reverse acc))
              (verr (validate-delimited-children node-kind open-str children)))
         (if verr
             (values #f '() cur-curly? verr)
             (values (make-cst-node node-kind
                                    (cons open-str close-str)
                                    children
                                    (merge-spans open-sp close-sp))
                     (cdr rest) cur-curly? #f))))
      ((memq (cst-token-kind (car rest)) '(close-paren close-bracket close-brace))
       (let ((bad-sp (cst-token-span (car rest))))
         (values #f '() cur-curly?
                 (make-cst-error
                  (string-append "mismatched closing delimiter "
                                 (cst-token-text (car rest))
                                 " for " open-str)
                  (cst-span-start-line bad-sp)
                  (cst-span-start-col bad-sp)
                  (cst-span-start-offset bad-sp)))))
      (else
       (call-with-values (lambda () (parse-item rest cur-curly?))
         (lambda (item next-rest next-curly? err)
           (if err
               (values #f '() next-curly? err)
               (loop next-rest (cons item acc) next-curly?))))))))
