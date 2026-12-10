(define-library (npl lsp analyzer)
  (export uri->path
          path->uri
          lsp-analyze-diagnostics
          lsp-document-symbols
          lsp-workspace-symbols
          lsp-definition
          lsp-references
          lsp-hover
          lsp-completion
          lsp-rename
          lsp-format-text)
  (import (scheme base)
          (scheme char)
          (scheme file)
          (scheme read)
          (scheme write)
          (scheme process-context)
          (only (npl string) string-contains string-trim)
          (npl list))
  (begin
    ;; ---- URI & path helpers ----

    (define BACKSLASH (integer->char 92))

    (define (string-prefix? prefix s)
      (let ((plen (string-length prefix))
            (slen (string-length s)))
        (and (>= slen plen)
             (string=? (substring s 0 plen) prefix))))

    (define (uri->path uri)
      (if (string-prefix? "file://" uri)
          (substring uri 7 (string-length uri))
          uri))

    (define (path->uri path)
      (if (string-prefix? "file://" path)
          path
          (string-append "file://" path)))

    (define (make-pos line col)
      `((line . ,line) (character . ,col)))

    (define (make-range sl sc el ec)
      `((start . ,(make-pos sl sc))
        (end . ,(make-pos el ec))))

    (define (make-diag sl sc el ec severity msg)
      (list (cons 'range (make-range sl sc el ec))
            (cons 'severity severity)
            (cons 'source "npl-lsp")
            (cons 'message msg)))

    ;; ---- Tokenization with exact 0-based line/col ----
    ;; Token record: (kind text sl sc el ec)
    ;; kinds: 'open 'close 'ident 'string 'other

    (define (ident-char? ch)
      (not (or (char-whitespace? ch)
               (char=? ch #\() (char=? ch #\))
               (char=? ch #\[) (char=? ch #\])
               (char=? ch #\") (char=? ch #\;)
               (char=? ch #\') (char=? ch #\`)
               (char=? ch #\,))))

    (define (scan-tokens text)
      (let ((len (string-length text)))
        (let loop ((i 0) (line 0) (col 0) (toks '()) (diags '()) (pstack '()))
          (if (>= i len)
              (let ((unclosed
                     (map (lambda (p)
                            (make-diag (car p) (cdr p) (car p) (+ (cdr p) 1)
                                       1 "unclosed '('"))
                          pstack)))
                (list (reverse toks) (append (reverse diags) unclosed)))
              (let ((ch (string-ref text i)))
                (cond
                  ((char=? ch #\newline)
                   (loop (+ i 1) (+ line 1) 0 toks diags pstack))
                  ((char-whitespace? ch)
                   (loop (+ i 1) line (+ col 1) toks diags pstack))
                  ((char=? ch #\;)
                   (let skip ((j (+ i 1)) (c (+ col 1)))
                     (if (or (>= j len) (char=? (string-ref text j) #\newline))
                         (loop j line c toks diags pstack)
                         (skip (+ j 1) (+ c 1)))))
                  ((and (char=? ch #\#) (< (+ i 1) len)
                        (char=? (string-ref text (+ i 1)) #\|))
                   (let bskip ((j (+ i 2)) (l line) (c (+ col 2)) (d 1))
                     (cond
                       ((= d 0) (loop j l c toks diags pstack))
                       ((>= (+ j 1) len)
                        (loop len l c toks
                              (cons (make-diag line col l c 1 "unclosed '#| ... |#' block comment")
                                    diags)
                              pstack))
                       ((and (char=? (string-ref text j) #\#)
                             (char=? (string-ref text (+ j 1)) #\|))
                        (bskip (+ j 2) l (+ c 2) (+ d 1)))
                       ((and (char=? (string-ref text j) #\|)
                             (char=? (string-ref text (+ j 1)) #\#))
                        (bskip (+ j 2) l (+ c 2) (- d 1)))
                       ((char=? (string-ref text j) #\newline)
                        (bskip (+ j 1) (+ l 1) 0 d))
                       (else (bskip (+ j 1) l (+ c 1) d)))))
                  ((char=? ch #\")
                   (let sskip ((j (+ i 1)) (l line) (c (+ col 1)))
                     (cond
                       ((>= j len)
                        (loop len l c toks
                              (cons (make-diag line col l c 1 "unclosed string literal")
                                    diags)
                              pstack))
                       ((char=? (string-ref text j) BACKSLASH)
                        (if (< (+ j 1) len)
                            (if (char=? (string-ref text (+ j 1)) #\newline)
                                (sskip (+ j 2) (+ l 1) 0)
                                (sskip (+ j 2) l (+ c 2)))
                            (sskip (+ j 1) l (+ c 1))))
                       ((char=? (string-ref text j) #\")
                        (loop (+ j 1) l (+ c 1)
                              (cons (list 'string (substring text i (+ j 1)) line col l (+ c 1)) toks)
                              diags pstack))
                       ((char=? (string-ref text j) #\newline)
                        (sskip (+ j 1) (+ l 1) 0))
                       (else (sskip (+ j 1) l (+ c 1))))))
                  ((or (char=? ch #\() (char=? ch #\[))
                   (loop (+ i 1) line (+ col 1)
                         (cons (list 'open (string ch) line col line (+ col 1)) toks)
                         diags
                         (cons (cons line col) pstack)))
                  ((or (char=? ch #\)) (char=? ch #\]))
                   (if (null? pstack)
                       (loop (+ i 1) line (+ col 1)
                             (cons (list 'close (string ch) line col line (+ col 1)) toks)
                             (cons (make-diag line col line (+ col 1) 1 "unexpected ')'") diags)
                             pstack)
                       (loop (+ i 1) line (+ col 1)
                             (cons (list 'close (string ch) line col line (+ col 1)) toks)
                             diags
                             (cdr pstack))))
                  ((or (char=? ch #\') (char=? ch #\`) (char=? ch #\,))
                   (loop (+ i 1) line (+ col 1)
                         (cons (list 'other (string ch) line col line (+ col 1)) toks)
                         diags pstack))
                  (else
                   (let iscan ((j (+ i 1)) (c (+ col 1)))
                     (if (and (< j len) (ident-char? (string-ref text j)))
                         (iscan (+ j 1) (+ c 1))
                         (loop j line c
                               (cons (list 'ident (substring text i j) line col line c) toks)
                               diags pstack))))))))))

    (define (tok-kind t) (car t))
    (define (tok-text t) (cadr t))
    (define (tok-sl t) (list-ref t 2))
    (define (tok-sc t) (list-ref t 3))
    (define (tok-el t) (list-ref t 4))
    (define (tok-ec t) (list-ref t 5))

    ;; ---- Definition & Import extraction ----
    ;; Entry: (name kind detail sl sc el ec sel-sl sel-sc sel-el sel-ec)

    (define (skip-balanced toks)
      ;; Assumes opening '(' was already consumed; returns remaining toks after matching ')'
      (let loop ((ts toks) (d 1))
        (cond
          ((null? ts) '())
          ((= d 0) ts)
          ((eq? (tok-kind (car ts)) 'open) (loop (cdr ts) (+ d 1)))
          ((eq? (tok-kind (car ts)) 'close)
           (if (= d 1) (cdr ts) (loop (cdr ts) (- d 1))))
          (else (loop (cdr ts) d)))))

    (define (read-form-end-pos toks fallback-tok)
      (let loop ((ts toks) (d 1) (last fallback-tok))
        (cond
          ((null? ts) (cons (tok-el last) (tok-ec last)))
          ((eq? (tok-kind (car ts)) 'open) (loop (cdr ts) (+ d 1) (car ts)))
          ((eq? (tok-kind (car ts)) 'close)
           (if (= d 1)
               (cons (tok-el (car ts)) (tok-ec (car ts)))
               (loop (cdr ts) (- d 1) (car ts))))
          (else (loop (cdr ts) d (car ts))))))

    (define (collect-param-names toks)
      ;; toks starts right after '(' of (define (name p1 p2 ...) ...)
      (let loop ((ts toks) (acc '()))
        (cond
          ((null? ts) (reverse acc))
          ((eq? (tok-kind (car ts)) 'close) (reverse acc))
          ((eq? (tok-kind (car ts)) 'ident)
           (if (string=? (tok-text (car ts)) ".")
               (loop (cdr ts) acc)
               (loop (cdr ts) (cons (tok-text (car ts)) acc))))
          (else (reverse acc)))))

    (define (extract-symbols toks)
      (let loop ((ts toks) (depth 0) (defs '()) (imports '()))
        (if (null? ts)
            (list (reverse defs) (reverse imports))
            (let ((t (car ts)))
              (cond
                ((eq? (tok-kind t) 'open)
                 (let ((rest (cdr ts)))
                   (if (and (pair? rest) (eq? (tok-kind (car rest)) 'ident))
                       (let ((head (tok-text (car rest)))
                             (after-head (cdr rest)))
                         (cond
                           ((and (or (string=? head "define")
                                     (string=? head "define-syntax")
                                     (string=? head "define-record-type"))
                                 (pair? after-head))
                            (let ((endp (read-form-end-pos after-head t)))
                              (cond
                                ((and (eq? (tok-kind (car after-head)) 'open)
                                      (pair? (cdr after-head))
                                      (eq? (tok-kind (cadr after-head)) 'ident))
                                 (let* ((ntok (cadr after-head))
                                        (params (collect-param-names (cddr after-head)))
                                        (sig (string-append "(" (tok-text ntok)
                                                            (apply string-append
                                                                   (map (lambda (p) (string-append " " p)) params))
                                                            ")"))
                                        (d (list (tok-text ntok) 12 sig
                                                 (tok-sl t) (tok-sc t) (car endp) (cdr endp)
                                                 (tok-sl ntok) (tok-sc ntok) (tok-el ntok) (tok-ec ntok))))
                                   (loop after-head (+ depth 1) (cons d defs) imports)))
                                ((eq? (tok-kind (car after-head)) 'ident)
                                 (let* ((ntok (car after-head))
                                        (kind (cond ((string=? head "define-syntax") 14)
                                                    ((string=? head "define-record-type") 5)
                                                    (else 13)))
                                        (d (list (tok-text ntok) kind head
                                                 (tok-sl t) (tok-sc t) (car endp) (cdr endp)
                                                 (tok-sl ntok) (tok-sc ntok) (tok-el ntok) (tok-ec ntok))))
                                   (loop after-head (+ depth 1) (cons d defs) imports)))
                                (else (loop after-head (+ depth 1) defs imports)))))
                           ((string=? head "define-library")
                            (if (and (pair? after-head) (eq? (tok-kind (car after-head)) 'open))
                                (let* ((segs (collect-param-names (cdr after-head)))
                                       (lname (string-append "(" (string-join segs " ") ")"))
                                       (endp (read-form-end-pos after-head t))
                                       (d (list lname 2 "library"
                                                (tok-sl t) (tok-sc t) (car endp) (cdr endp)
                                                (tok-sl (car rest)) (tok-sc (car rest))
                                                (tok-el (car rest)) (tok-ec (car rest)))))
                                  (loop after-head (+ depth 1) (cons d defs) imports))
                                (loop after-head (+ depth 1) defs imports)))
                           ((string=? head "import")
                            (let iloop ((its after-head) (acc imports))
                              (cond
                                ((or (null? its) (eq? (tok-kind (car its)) 'close))
                                 (loop (if (null? its) '() (cdr its)) depth defs acc))
                                ((eq? (tok-kind (car its)) 'open)
                                 (let ((segs (collect-param-names (cdr its))))
                                   (iloop (skip-balanced (cdr its))
                                          (if (pair? segs) (cons segs acc) acc))))
                                (else (iloop (cdr its) acc)))))
                           (else (loop after-head (+ depth 1) defs imports))))
                       (loop rest (+ depth 1) defs imports))))
                ((eq? (tok-kind t) 'close)
                 (loop (cdr ts) (max 0 (- depth 1)) defs imports))
                (else (loop (cdr ts) depth defs imports)))))))

    (define (string-join xs sep)
      (cond
        ((null? xs) "")
        ((null? (cdr xs)) (car xs))
        (else (string-append (car xs) sep (string-join (cdr xs) sep)))))

    ;; ---- Workspace / Library (.nplm & .sld) index ----

    (define (read-file-string path)
      (guard (e (else #f))
        (if (file-exists? path)
            (call-with-input-file path
              (lambda (p)
                (let loop ((acc '()))
                  (let ((line (read-line p)))
                    (if (eof-object? line)
                        (string-join (reverse acc) "\n")
                        (loop (cons line acc)))))))
            #f)))

    (define (lib-segs->sld-candidates root segs)
      (let ((rel (string-join segs "/")))
        (list (string-append root "/lib/" rel ".sld")
              (string-append root "/" rel ".sld")
              (string-append "lib/" rel ".sld")
              (string-append rel ".sld"))))

    (define (lib-segs->nplm-candidates root segs)
      (let ((rel (string-join segs "/")))
        (list (string-append root "/lib/" rel ".nplm")
              (string-append root "/" rel ".nplm")
              (string-append "lib/" rel ".nplm")
              (string-append rel ".nplm"))))

    (define (first-existing-file paths)
      (cond
        ((null? paths) #f)
        ((file-exists? (car paths)) (car paths))
        (else (first-existing-file (cdr paths)))))

    (define (read-nplm-exports path)
      (guard (e (else '()))
        (call-with-input-file path
          (lambda (p)
            (let ((form (read p)))
              (if (and (pair? form) (eq? (car form) 'nplm))
                  (let ((exps (assq 'exports (cdr form))))
                    (if (pair? exps)
                        (map (lambda (entry)
                               (list (symbol->string (car entry))
                                     (if (and (pair? (cddr entry))
                                              (eq? (caddr entry) 'macro))
                                         14 12)
                                     (string-append "export from " path)))
                             (cdr exps))
                        '()))
                  '()))))))

    (define (path-dirname path)
      (let loop ((i (- (string-length path) 1)))
        (cond
          ((< i 0) ".")
          ((char=? (string-ref path i) #\/) (substring path 0 (+ i 1)))
          (else (loop (- i 1))))))

    (define (strip-quotes str)
      (let ((n (string-length str)))
        (if (and (>= n 2) (char=? (string-ref str 0) #\") (char=? (string-ref str (- n 1)) #\"))
            (substring str 1 (- n 1))
            str)))

    (define (extract-includes toks dir)
      (let loop ((ts toks) (acc '()))
        (if (null? ts)
            (reverse acc)
            (let ((t (car ts)))
              (if (and (eq? (tok-kind t) 'open)
                       (pair? (cdr ts))
                       (eq? (tok-kind (cadr ts)) 'ident)
                       (string=? (tok-text (cadr ts)) "include"))
                  (let iloop ((its (cddr ts)) (iacc acc))
                    (cond
                      ((or (null? its) (eq? (tok-kind (car its)) 'close))
                       (loop (if (null? its) '() (cdr its)) iacc))
                      ((eq? (tok-kind (car its)) 'string)
                       (iloop (cdr its)
                              (cons (string-append dir (strip-quotes (tok-text (car its)))) iacc)))
                      (else (iloop (cdr its) iacc))))
                  (loop (cdr ts) acc))))))

    (define (scan-defs-from-file path)
      (let ((txt (read-file-string path)))
        (if txt
            (let* ((scan (scan-tokens txt))
                   (ext (extract-symbols (car scan)))
                   (defs (car ext)))
              (map (lambda (d)
                     (list (car d) (cadr d) (caddr d) path
                           (list-ref d 7) (list-ref d 8)
                           (list-ref d 9) (list-ref d 10)))
                   defs))
            '())))

    (define (prepend-reversed items acc)
      (let fold ((xs items) (out acc))
        (if (null? xs) out (fold (cdr xs) (cons (car xs) out)))))

    (define (resolve-imported-symbols root imports)
      (let loop ((imps imports) (acc '()))
        (if (null? imps)
            (reverse acc)
            (let* ((segs (car imps))
                   (nplm (first-existing-file (lib-segs->nplm-candidates root segs)))
                   (sld (first-existing-file (lib-segs->sld-candidates root segs))))
              (cond
                (nplm
                 (loop (cdr imps)
                       (prepend-reversed
                        (map (lambda (e) (append e (list (or sld nplm))))
                             (read-nplm-exports nplm))
                        acc)))
                (sld
                 (let ((txt (read-file-string sld)))
                   (if txt
                       (let* ((scan (scan-tokens txt))
                              (toks (car scan))
                              (ext (extract-symbols toks))
                              (defs (car ext))
                              (inc-paths (extract-includes toks (path-dirname sld)))
                              (inc-defs (apply append (map scan-defs-from-file inc-paths)))
                              (sld-defs (map (lambda (d)
                                               (list (car d) (cadr d) (caddr d) sld
                                                     (list-ref d 7) (list-ref d 8)
                                                     (list-ref d 9) (list-ref d 10)))
                                             defs)))
                         (loop (cdr imps)
                               (prepend-reversed inc-defs
                                                 (prepend-reversed sld-defs acc))))
                       (loop (cdr imps) acc))))
                (else (loop (cdr imps) acc)))))))

    ;; ---- Public LSP providers ----

    (define (lsp-analyze-diagnostics text)
      (let* ((scan (scan-tokens text))
             (diags (cadr scan)))
        (if (pair? diags)
            (list->vector diags)
            ;; When parens/strings are balanced, run Scheme reader validation.
            (let ((rd-err
                   (guard (e (else (make-diag 0 0 0 1 1
                                              (if (error-object? e)
                                                  (error-object-message e)
                                                  "reader syntax error"))))
                     (let ((p (open-input-string text)))
                       (let rloop ()
                         (let ((d (read p)))
                           (if (eof-object? d) #f (rloop))))))))
              (if rd-err (vector rd-err) '#())))))

    (define (lsp-document-symbols text)
      (let* ((scan (scan-tokens text))
             (ext (extract-symbols (car scan)))
             (defs (car ext)))
        (list->vector
         (map (lambda (d)
                `((name . ,(car d))
                  (detail . ,(caddr d))
                  (kind . ,(cadr d))
                  (range . ,(make-range (list-ref d 3) (list-ref d 4)
                                        (list-ref d 5) (list-ref d 6)))
                  (selectionRange . ,(make-range (list-ref d 7) (list-ref d 8)
                                                 (list-ref d 9) (list-ref d 10)))))
              defs))))

    (define (find-token-at toks line col)
      (let loop ((ts toks))
        (if (null? ts)
            #f
            (let ((t (car ts)))
              (if (and (eq? (tok-kind t) 'ident)
                       (= (tok-sl t) line)
                       (<= (tok-sc t) col)
                       (<= col (tok-ec t)))
                  t
                  (loop (cdr ts)))))))

    (define (lsp-definition root uri text line col)
      (let* ((scan (scan-tokens text))
             (toks (car scan))
             (target (find-token-at toks line col)))
        (if (not target)
            'null
            (let* ((name (tok-text target))
                   (ext (extract-symbols toks))
                   (defs (car ext))
                   (local-hit (let find ((ds defs))
                                (cond ((null? ds) #f)
                                      ((string=? (caar ds) name) (car ds))
                                      (else (find (cdr ds)))))))
              (if local-hit
                  `((uri . ,uri)
                    (range . ,(make-range (list-ref local-hit 7) (list-ref local-hit 8)
                                          (list-ref local-hit 9) (list-ref local-hit 10))))
                  (let* ((ext-syms (resolve-imported-symbols root (cadr ext)))
                         (ext-hit (let find ((es ext-syms))
                                    (cond ((null? es) #f)
                                          ((and (string=? (caar es) name)
                                                (>= (length (car es)) 8))
                                           (car es))
                                          (else (find (cdr es)))))))
                    (if ext-hit
                        `((uri . ,(path->uri (list-ref ext-hit 3)))
                          (range . ,(make-range (list-ref ext-hit 4) (list-ref ext-hit 5)
                                                (list-ref ext-hit 6) (list-ref ext-hit 7))))
                        'null)))))))

    (define (lsp-references docs-alist uri text line col)
      (let* ((scan (scan-tokens text))
             (toks (car scan))
             (target (find-token-at toks line col)))
        (if (not target)
            '#()
            (let ((name (tok-text target)))
              (list->vector
               (apply append
                 (map (lambda (doc)
                        (let* ((duri (car doc))
                               (dscan (scan-tokens (cdr doc)))
                               (dtoks (car dscan)))
                          (let collect ((ts dtoks) (acc '()))
                            (if (null? ts)
                                (reverse acc)
                                (let ((t (car ts)))
                                  (if (and (eq? (tok-kind t) 'ident)
                                           (string=? (tok-text t) name))
                                      (collect (cdr ts)
                                               (cons `((uri . ,duri)
                                                       (range . ,(make-range (tok-sl t) (tok-sc t)
                                                                             (tok-el t) (tok-ec t))))
                                                     acc))
                                      (collect (cdr ts) acc)))))))
                      docs-alist)))))))

    (define (lsp-hover root text line col)
      (let* ((scan (scan-tokens text))
             (toks (car scan))
             (target (find-token-at toks line col)))
        (if (not target)
            'null
            (let* ((name (tok-text target))
                   (ext (extract-symbols toks))
                   (defs (car ext))
                   (local-hit (let find ((ds defs))
                                (cond ((null? ds) #f)
                                      ((string=? (caar ds) name) (car ds))
                                      (else (find (cdr ds)))))))
              (cond
                (local-hit
                 (list (cons 'contents
                             (list (cons 'kind "markdown")
                                   (cons 'value (string-append "```scheme\n" (caddr local-hit) "\n```\nDefined at line "
                                                               (number->string (+ 1 (list-ref local-hit 7)))))))))
                (else
                 (let* ((ext-syms (resolve-imported-symbols root (cadr ext)))
                        (ext-hit (let find ((es ext-syms))
                                   (cond ((null? es) #f)
                                         ((string=? (caar es) name) (car es))
                                         (else (find (cdr es)))))))
                   (if ext-hit
                       (list (cons 'contents
                                   (list (cons 'kind "markdown")
                                         (cons 'value (string-append "```scheme\n" (caddr ext-hit) "\n```\nFrom `"
                                                                     (list-ref ext-hit 3) "`")))))
                       'null))))))))

    (define r7rs-keywords
      '("define" "define-syntax" "define-record-type" "define-library"
        "lambda" "let" "let*" "letrec" "letrec*" "if" "cond" "case" "else"
        "begin" "and" "or" "not" "when" "unless" "do" "guard" "parameterize"
        "import" "export" "syntax-rules" "quote" "quasiquote" "set!"))

    (define (lsp-completion root text line col)
      (let* ((scan (scan-tokens text))
             (toks (car scan))
             (ext (extract-symbols toks))
             (defs (car ext))
             (ext-syms (resolve-imported-symbols root (cadr ext)))
             (kw-items (map (lambda (kw) (list (cons 'label kw) (cons 'kind 14) (cons 'detail "keyword")))
                            r7rs-keywords))
             (def-items (map (lambda (d) `((label . ,(car d)) (kind . ,(cadr d)) (detail . ,(caddr d))))
                             defs))
             (ext-items (map (lambda (e) `((label . ,(car e)) (kind . ,(cadr e)) (detail . ,(caddr e))))
                             ext-syms)))
        (list->vector (append def-items ext-items kw-items))))

    (define (lsp-workspace-symbols docs-alist query)
      (let ((qlen (string-length query)))
        (list->vector
         (apply append
           (map (lambda (doc)
                  (let* ((duri (car doc))
                         (dscan (scan-tokens (cdr doc)))
                         (defs (car (extract-symbols (car dscan)))))
                    (let loop ((ds defs) (acc '()))
                      (if (null? ds)
                          (reverse acc)
                          (let ((d (car ds)))
                            (if (or (= qlen 0) (string-contains (car d) query))
                                (loop (cdr ds)
                                      (cons `((name . ,(car d))
                                              (kind . ,(cadr d))
                                              (location . ((uri . ,duri)
                                                           (range . ,(make-range (list-ref d 7) (list-ref d 8)
                                                                                 (list-ref d 9) (list-ref d 10))))))
                                            acc))
                                (loop (cdr ds) acc)))))))
                docs-alist)))))

    (define (lsp-rename uri text line col new-name)
      (let* ((scan (scan-tokens text))
             (toks (car scan))
             (target (find-token-at toks line col)))
        (if (not target)
            'null
            (let* ((old-name (tok-text target))
                   (edits
                    (let collect ((ts toks) (acc '()))
                      (if (null? ts)
                          (reverse acc)
                          (let ((t (car ts)))
                            (if (and (eq? (tok-kind t) 'ident)
                                     (string=? (tok-text t) old-name))
                                (collect (cdr ts)
                                         (cons `((range . ,(make-range (tok-sl t) (tok-sc t)
                                                                       (tok-el t) (tok-ec t)))
                                                 (newText . ,new-name))
                                               acc))
                                (collect (cdr ts) acc)))))))
              `((changes . ((,(string->symbol uri) . ,(list->vector edits)))))))))

    (define (split-lines text)
      (let ((n (string-length text)))
        (let loop ((i 0) (start 0) (acc '()))
          (cond
            ((>= i n) (reverse (cons (substring text start n) acc)))
            ((char=? (string-ref text i) #\newline)
             (loop (+ i 1) (+ i 1) (cons (substring text start i) acc)))
            (else (loop (+ i 1) start acc))))))

    (define (lsp-format-text text)
      ;; Simple clean Scheme indentation formatter preserving comments/strings.
      (let* ((lines (split-lines text))
             (total-lines (length lines))
             (last-len (if (null? lines) 0 (string-length (list-ref lines (- total-lines 1))))))
        (let loop ((ls lines) (depth 0) (out '()))
          (if (null? ls)
              (let ((formatted (string-join (reverse out) "\n")))
                (vector `((range . ,(make-range 0 0 (max 0 (- total-lines 1)) last-len))
                          (newText . ,formatted))))
              (let* ((trimmed (string-trim (car ls)))
                     (leading-closes
                      (let ccount ((i 0))
                        (if (and (< i (string-length trimmed))
                                 (or (char=? (string-ref trimmed i) #\))
                                     (char=? (string-ref trimmed i) #\])))
                            (ccount (+ i 1))
                            i)))
                     (indent-depth (max 0 (- depth leading-closes)))
                     (indented (if (= (string-length trimmed) 0)
                                   ""
                                   (string-append (make-string (* indent-depth 2) #\space)
                                                  trimmed)))
                     (delta
                      (let dscan ((i 0) (d 0) (in-str #f))
                        (if (>= i (string-length trimmed))
                            d
                            (let ((c (string-ref trimmed i)))
                              (cond
                                (in-str
                                 (cond ((char=? c BACKSLASH) (dscan (+ i 2) d #t))
                                       ((char=? c #\") (dscan (+ i 1) d #f))
                                       (else (dscan (+ i 1) d #t))))
                                ((char=? c #\;) d)
                                ((char=? c #\") (dscan (+ i 1) d #t))
                                ((or (char=? c #\() (char=? c #\[)) (dscan (+ i 1) (+ d 1) #f))
                                ((or (char=? c #\)) (char=? c #\])) (dscan (+ i 1) (- d 1) #f))
                                (else (dscan (+ i 1) d #f))))))))
                (loop (cdr ls) (max 0 (+ depth delta)) (cons indented out)))))))))
