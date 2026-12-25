;;; lib/npl/lsp/toolchain.sld — Unified Toolchain Bridge for `(npl lsp)`
;;; Integrates `(npl fmt)`, `(npl lint)`, and `(npl rainbow)` into `(npl lsp)`:
;;;   - textDocument/formatting          -> (npl fmt)
;;;   - textDocument/onTypeFormatting    -> (npl fmt) shared indent calculator
;;;   - textDocument/semanticTokens/full -> CST / rainbow token classifier (UTF-16)
;;;   - textDocument/publishDiagnostics  -> syntax/rainbow + (npl lint) merged (UTF-16)
;;;   - textDocument/foldingRange        -> S-expression CST folding
;;;   - textDocument/selectionRange      -> nested S-expression expansion (UTF-16)
;;;   - textDocument/completion          -> balanced-paren special-form snippets

(define-library (npl lsp toolchain)
  (export
    lsp-toolchain-capabilities
    lsp-semantic-token-legend
    lsp-format-document
    lsp-on-type-format
    lsp-semantic-tokens-full
    lsp-lint-diagnostics
    lsp-merge-diagnostics
    lsp-folding-ranges
    lsp-selection-ranges
    lsp-snippet-completions
    lsp-merge-completions)
  (import (scheme base)
          (scheme char)
          (scheme cxr)
          (scheme file)
          (npl fmt)
          (npl lint)
          (npl rainbow)
          (only (npl fs) fs-file? path-basename path-join))
  (begin

    ;;; Token type legend indices (matching semanticTokensProvider.legend.tokenTypes)
    ;;; 0: keyword, 1: function, 2: macro, 3: variable, 4: parameter,
    ;;; 5: string, 6: number, 7: comment, 8: operator, 9: namespace
    (define *semantic-token-types*
      #("keyword" "function" "macro" "variable" "parameter"
        "string" "number" "comment" "operator" "namespace"))

    (define *semantic-token-modifiers*
      #("declaration" "definition" "readonly"))

    (define *scheme-keywords*
      '("define" "define-library" "define-syntax" "define-record-type" "define-values"
        "import" "export" "include" "include-ci" "begin" "cond-expand"
        "lambda" "λ" "let" "let*" "letrec" "letrec*" "let-values" "let*-values"
        "let-syntax" "letrec-syntax" "syntax-rules" "if" "cond" "case" "when" "unless"
        "and" "or" "do" "guard" "set!" "quote" "quasiquote" "unquote" "unquote-splicing"
        "parameterize" "else" "=>"))

    (define *scheme-operators*
      '("+" "-" "*" "/" "=" "<" ">" "<=" ">=" "eq?" "eqv?" "equal?" "not"))

    (define (lsp-semantic-token-legend)
      (list (cons 'tokenTypes *semantic-token-types*)
            (cons 'tokenModifiers *semantic-token-modifiers*)))

    (define (lsp-toolchain-capabilities)
      (list
        (cons 'documentOnTypeFormattingProvider
              (list (cons 'firstTriggerCharacter "\n")
                    (cons 'moreTriggerCharacter #(")"))))
        (cons 'semanticTokensProvider
              (list (cons 'legend (lsp-semantic-token-legend))
                    (cons 'full #t)))
        (cons 'foldingRangeProvider #t)
        (cons 'selectionRangeProvider #t)))

    ;;; UTF-16 helpers (LSP default positionEncoding is UTF-16).
    (define (char->utf16-units ch)
      (if (> (char->integer ch) #xFFFF) 2 1))

    (define (lsp-split-text-lines text)
      (let ((len (string-length text)))
        (let loop ((i 0) (start 0) (acc '()))
          (cond
            ((>= i len)
             (list->vector (reverse (cons (substring text start len) acc))))
            ((char=? (string-ref text i) #\newline)
             (loop (+ i 1) (+ i 1) (cons (substring text start i) acc)))
            (else
             (loop (+ i 1) start acc))))))

    (define (line-col->utf16 lines-vec line col)
      (if (or (< line 0) (>= line (vector-length lines-vec)))
          (max 0 col)
          (let* ((s (vector-ref lines-vec line))
                 (limit (min (max 0 col) (string-length s))))
            (let loop ((i 0) (u 0))
              (if (>= i limit)
                  u
                  (loop (+ i 1) (+ u (char->utf16-units (string-ref s i)))))))))

    (define (line-utf16->col lines-vec line utf16-off)
      (if (or (< line 0) (>= line (vector-length lines-vec)))
          (max 0 utf16-off)
          (let* ((s (vector-ref lines-vec line))
                 (len (string-length s)))
            (let loop ((i 0) (u 0))
              (if (or (>= i len) (>= u utf16-off))
                  i
                  (loop (+ i 1) (+ u (char->utf16-units (string-ref s i)))))))))

    ;;; Load workspace `.nplfmt.scm` if present.
    ;;; Returns (values cfg #f) when valid or absent, or (values #f err-msg) when invalid.
    (define (load-workspace-fmt-config workspace-root)
      (let ((cfg-path (if (and (string? workspace-root)
                               (> (string-length workspace-root) 0))
                          (path-join workspace-root ".nplfmt.scm")
                          ".nplfmt.scm")))
        (if (guard (e (else #f)) (fs-file? cfg-path))
            (fmt-load-config cfg-path)
            (values (default-fmt-config) #f))))

    (define (load-workspace-lint-config workspace-root)
      (let ((cfg-path (if (and (string? workspace-root)
                               (> (string-length workspace-root) 0))
                          (path-join workspace-root ".npl-lint.scm")
                          ".npl-lint.scm")))
        (guard (e (else (lint-default-config *default-lint-rules*)))
          (if (fs-file? cfg-path)
              (lint-read-config-file cfg-path *default-lint-rules*)
              (lint-default-config *default-lint-rules*)))))

    (define (text-end-position text)
      (let ((len (string-length text)))
        (let loop ((i 0) (line 0) (u16 0))
          (if (>= i len)
              (values line u16)
              (let ((ch (string-ref text i)))
                (if (char=? ch #\newline)
                    (loop (+ i 1) (+ line 1) 0)
                    (loop (+ i 1) line (+ u16 (char->utf16-units ch)))))))))

    ;;; LSP `textDocument/formatting` powered by `(npl fmt)`.
    ;;; Returns a 1-element TextEdit vector on valid syntax & config, or `#()` on error.
    (define (lsp-format-document text workspace-root)
      (call-with-values (lambda () (load-workspace-fmt-config workspace-root))
        (lambda (cfg cfg-err)
          (if cfg-err
              #()
              (call-with-values (lambda () (fmt-string text cfg))
                (lambda (formatted err)
                  (if err
                      #()
                      (call-with-values (lambda () (text-end-position text))
                        (lambda (end-line end-col)
                          (vector
                            (list
                              (cons 'range
                                    (list
                                      (cons 'start (list (cons 'line 0) (cons 'character 0)))
                                      (cons 'end (list (cons 'line end-line) (cons 'character end-col)))))
                              (cons 'newText formatted))))))))))))

    (define (extract-line text target-line)
      (let ((len (string-length text)))
        (let loop ((i 0) (ln 0) (start 0))
          (cond
            ((>= i len)
             (if (= ln target-line)
                 (substring text start len)
                 #f))
            ((char=? (string-ref text i) #\newline)
             (if (= ln target-line)
                 (substring text start i)
                 (loop (+ i 1) (+ ln 1) (+ i 1))))
            (else
             (loop (+ i 1) ln start))))))

    (define (count-leading-ws s)
      (let ((len (string-length s)))
        (let loop ((i 0))
          (if (and (< i len)
                   (or (char=? (string-ref s i) #\space)
                       (char=? (string-ref s i) #\tab)))
              (loop (+ i 1))
              i))))

    (define (string-has-tab? s limit)
      (let loop ((i 0))
        (cond
          ((>= i limit) #f)
          ((char=? (string-ref s i) #\tab) #t)
          (else (loop (+ i 1))))))

    ;;; LSP `textDocument/onTypeFormatting` triggered on `\n` or `)`.
    ;;; Returns `#()` on invalid config, tokenizer error, or lines inside multiline literals.
    (define (lsp-on-type-format text line ch workspace-root)
      (call-with-values (lambda () (load-workspace-fmt-config workspace-root))
        (lambda (cfg cfg-err)
          (if cfg-err
              #()
              (let ((indent-col (fmt-compute-line-indent text line cfg))
                    (line-str (extract-line text line)))
                (if (or (not indent-col) (not line-str))
                    #()
                    (let ((existing-ws (count-leading-ws line-str)))
                      (if (and (= existing-ws indent-col)
                               (not (string-has-tab? line-str existing-ws)))
                          #()
                          (vector
                            (list
                              (cons 'range
                                    (list
                                      (cons 'start (list (cons 'line line) (cons 'character 0)))
                                      (cons 'end (list (cons 'line line) (cons 'character existing-ws)))))
                              (cons 'newText (make-string indent-col #\space))))))))))))

    (define (classify-semantic-token tok prev-kind)
      (let ((k (cst-token-kind tok))
            (txt (cst-token-text tok)))
        (cond
          ((memq k '(line-comment block-comment)) 7)
          ((eq? k 'string) 5)
          ((memq k '(number boolean char)) 6)
          ((eq? k 'keyword) 0)
          ((eq? k 'symbol)
           (cond
             ((member txt *scheme-keywords*) 0)
             ((member txt *scheme-operators*) 8)
             ((memq prev-kind '(open-paren open-bracket)) 1)
             (else 3)))
          (else #f))))

    ;;; LSP `textDocument/semanticTokens/full` (UTF-16 positions & lengths)
    (define (lsp-semantic-tokens-full text)
      (call-with-values (lambda () (cst-tokenize text))
        (lambda (tokens err)
          (if err
              (list (cons 'data #()))
              (let ((lines-vec (lsp-split-text-lines text)))
                (let loop ((rest tokens)
                           (prev-kind #f)
                           (prev-line 0)
                           (prev-u16 0)
                           (acc '()))
                  (if (null? rest)
                      (list (cons 'data (list->vector (reverse acc))))
                      (let* ((tok (car rest))
                             (k (cst-token-kind tok))
                             (sp (cst-token-span tok))
                             (sl (cst-span-start-line sp))
                             (el (cst-span-end-line sp))
                             (sc (cst-span-start-col sp))
                             (ec (cst-span-end-col sp))
                             (tt (and (= sl el) (classify-semantic-token tok prev-kind))))
                        (if (not tt)
                            (loop (cdr rest)
                                  (if (eq? k 'newline) prev-kind k)
                                  prev-line prev-u16 acc)
                            (let* ((su16 (line-col->utf16 lines-vec sl sc))
                                   (eu16 (line-col->utf16 lines-vec sl ec))
                                   (dl (- sl prev-line))
                                   (dc (if (= dl 0) (- su16 prev-u16) su16))
                                   (len (- eu16 su16)))
                              (loop (cdr rest)
                                    k
                                    sl
                                    su16
                                    (cons 0 (cons tt (cons len (cons dc (cons dl acc))))))))))))))))

    (define (lint-severity->lsp sev)
      (cond
        ((eq? sev 'error) 1)
        ((eq? sev 'warning) 2)
        (else 3)))

    (define (lint-diag->lsp lines-vec d)
      (let* ((ln (max 0 (- (lint-diagnostic-line d) 1)))
             (col (max 0 (- (lint-diagnostic-col d) 1)))
             (u16-start (line-col->utf16 lines-vec ln col))
             (u16-end (line-col->utf16 lines-vec ln (+ col 1)))
             (rid (lint-diagnostic-rule-id d)))
        (list
          (cons 'range
                (list
                  (cons 'start (list (cons 'line ln) (cons 'character u16-start)))
                  (cons 'end (list (cons 'line ln) (cons 'character (max (+ u16-start 1) u16-end))))))
          (cons 'severity (lint-severity->lsp (lint-diagnostic-severity d)))
          (cons 'source "npl-lint")
          (cons 'code (if (symbol? rid) (symbol->string rid) rid))
          (cons 'message (lint-diagnostic-message d)))))

    ;;; Run `(npl lint)` on in-memory buffer when brackets are balanced.
    ;;; Also surfaces invalid `.nplfmt.scm` config diagnostics if present.
    ;;; Returns a list of LSP Diagnostic alists.
    (define (lsp-lint-diagnostics path workspace-root text)
      (guard (exn (else '()))
        (let* ((lines-vec (lsp-split-text-lines text))
               (fmt-diags
                 (call-with-values (lambda () (load-workspace-fmt-config workspace-root))
                   (lambda (cfg cfg-err)
                     (if cfg-err
                         (list
                           (list
                             (cons 'range
                                   (list (cons 'start (list (cons 'line 0) (cons 'character 0)))
                                         (cons 'end (list (cons 'line 0) (cons 'character 1)))))
                             (cons 'severity 1)
                             (cons 'source "npl-fmt")
                             (cons 'code "invalid-config")
                             (cons 'message cfg-err)))
                         '()))))
               (disp (if (and (string? path) (> (string-length path) 0))
                         (path-basename path)
                         "buffer.scm")))
          (if (not (rainbow-text-balanced? disp text))
              fmt-diags
              (let* ((cfg (load-workspace-lint-config workspace-root))
                     (diags (lint-content disp path text cfg *default-lint-rules*)))
                (append fmt-diags
                        (map (lambda (d) (lint-diag->lsp lines-vec d)) diags)))))))

    ;;; Merge existing analyzer diagnostic vector with lint diagnostic list.
    (define (lsp-merge-diagnostics analyzer-vec lint-list)
      (if (null? lint-list)
          analyzer-vec
          (list->vector (append (vector->list analyzer-vec) lint-list))))

    ;;; LSP `textDocument/foldingRange`
    (define (lsp-folding-ranges text)
      (call-with-values (lambda () (cst-parse text))
        (lambda (doc err)
          (if err
              #()
              (let ((ranges '()))
                (define (walk node)
                  (when (memq (cst-node-kind node) '(list vector bytevector))
                    (let* ((sp (cst-node-span node))
                           (sl (cst-span-start-line sp))
                           (el (cst-span-end-line sp)))
                      (when (> el sl)
                        (set! ranges
                              (cons (list (cons 'startLine sl)
                                          (cons 'endLine el)
                                          (cons 'kind "region"))
                                    ranges)))))
                  (for-each walk (cst-node-children node)))
                (walk doc)
                (list->vector (reverse ranges)))))))

    ;;; Exclusive end check prevents adjacent siblings `(a)(b)` at their shared boundary
    ;;; from both matching and chaining a sibling as parent of another sibling.
    (define (span-contains-exclusive? sp line col)
      (let ((sl (cst-span-start-line sp))
            (sc (cst-span-start-col sp))
            (el (cst-span-end-line sp))
            (ec (cst-span-end-col sp)))
        (and (or (> line sl) (and (= line sl) (>= col sc)))
             (or (< line el) (and (= line el) (< col ec))))))

    (define (span->lsp-range lines-vec sp)
      (let ((sl (cst-span-start-line sp))
            (sc (cst-span-start-col sp))
            (el (cst-span-end-line sp))
            (ec (cst-span-end-col sp)))
        (list
          (cons 'start (list (cons 'line sl)
                             (cons 'character (line-col->utf16 lines-vec sl sc))))
          (cons 'end (list (cons 'line el)
                           (cons 'character (line-col->utf16 lines-vec el ec)))))))

    ;;; Collect a single strictly nested ancestry path (outermost -> innermost) containing (line, col).
    (define (collect-ancestry-spans node line col)
      (let loop ((cur node) (acc '()))
        (let ((next-acc (if (eq? (cst-node-kind cur) 'document)
                            acc
                            (cons (cst-node-span cur) acc))))
          (let cloop ((cs (cst-node-children cur)))
            (cond
              ((null? cs) (reverse next-acc))
              ((span-contains-exclusive? (cst-node-span (car cs)) line col)
               (loop (car cs) next-acc))
              (else (cloop (cdr cs))))))))

    ;;; LSP `textDocument/selectionRange` (UTF-16 incoming & outgoing)
    (define (lsp-selection-ranges text positions)
      (call-with-values (lambda () (cst-parse text))
        (lambda (doc err)
          (if err
              #()
              (let ((lines-vec (lsp-split-text-lines text)))
                (list->vector
                  (map (lambda (pos)
                         (let* ((line (cdr (assq 'line pos)))
                                (u16-col (cdr (assq 'character pos)))
                                (col (line-utf16->col lines-vec line u16-col))
                                (spans (collect-ancestry-spans doc line col)))
                           (let loop ((rest spans) (parent #f))
                             (if (null? rest)
                                 (or parent
                                     (list (cons 'range
                                                 (list (cons 'start pos) (cons 'end pos)))))
                                 (let ((cur (if parent
                                                (list (cons 'range (span->lsp-range lines-vec (car rest)))
                                                      (cons 'parent parent))
                                                (list (cons 'range (span->lsp-range lines-vec (car rest)))))))
                                   (loop (cdr rest) cur))))))
                       positions)))))))

    ;;; Balanced-paren snippet completions (insertTextFormat: 2 = Snippet)
    (define (lsp-snippet-completions prefix)
      (let ((specs
             '(("define" "(define (${1:name} ${2:args})\n  $0)" "Define procedure")
               ("define-library" "(define-library (${1:name})\n  (export $2)\n  (import (scheme base))\n  (begin\n    $0))" "Define R7RS library")
               ("define-record-type" "(define-record-type <${1:name}>\n  (make-${1:name} ${2:field})\n  ${1:name}?\n  (${2:field} ${1:name}-${2:field}))" "Define record type")
               ("define-syntax" "(define-syntax ${1:name}\n  (syntax-rules ()\n    ((_ $2)\n     $0)))" "Define macro")
               ("lambda" "(lambda (${1:args})\n  $0)" "Anonymous procedure")
               ("let" "(let ((${1:var} ${2:val}))\n  $0)" "Local bindings")
               ("let*" "(let* ((${1:var} ${2:val}))\n  $0)" "Sequential local bindings")
               ("cond" "(cond\n  (${1:test} ${2:expr})\n  (else $0))" "Multi-branch conditional")
               ("if" "(if ${1:test}\n  ${2:then}\n  ${3:else})" "Conditional (2/2 style)")
               ("when" "(when ${1:test}\n  $0)" "One-armed conditional")
               ("unless" "(unless ${1:test}\n  $0)" "Negated one-armed conditional")
               ("guard" "(guard (${1:exn}\n         (else $2))\n  $0)" "Exception handler"))))
        (let ((plen (string-length prefix)))
          (let loop ((rest specs) (acc '()))
            (if (null? rest)
                (reverse acc)
                (let* ((item (car rest))
                       (label (car item)))
                  (if (and (<= plen (string-length label))
                           (string=? (substring label 0 plen) prefix))
                      (loop (cdr rest)
                            (cons (list (cons 'label label)
                                        (cons 'kind 15)
                                        (cons 'detail (caddr item))
                                        (cons 'insertText (cadr item))
                                        (cons 'insertTextFormat 2))
                                  acc))
                      (loop (cdr rest) acc))))))))

    (define (extract-word-prefix text line col)
      (let ((ln (extract-line text line)))
        (if (not ln)
            ""
            (let ((end (min col (string-length ln))))
              (let loop ((i end))
                (if (and (> i 0)
                         (let ((ch (string-ref ln (- i 1))))
                           (not (or (char-whitespace? ch)
                                    (memv ch '(#\( #\) #\[ #\] #\" #\; #\' #\` #\,))))))
                    (loop (- i 1))
                    (substring ln i end)))))))

    ;;; Merge existing completion vector with balanced-paren snippet completions.
    ;;; Matching base keyword items are upgraded with snippet fields rather than discarding snippets.
    (define (lsp-merge-completions base-vec text line col)
      (let* ((base-list (vector->list base-vec))
             (prefix (extract-word-prefix text line col))
             (snips (lsp-snippet-completions prefix))
             (snip-map (map (lambda (s) (cons (cdr (assq 'label s)) s)) snips))
             (used '())
             (merged-base
               (map (lambda (item)
                      (let* ((p (assq 'label item))
                             (lbl (if p (cdr p) ""))
                             (hit (assoc lbl snip-map)))
                        (if hit
                            (begin
                              (set! used (cons lbl used))
                              (cdr hit))
                            item)))
                    base-list))
             (extra
               (let loop ((rest snips) (acc '()))
                 (if (null? rest)
                     (reverse acc)
                     (let* ((s (car rest))
                            (lbl (cdr (assq 'label s))))
                       (if (member lbl used)
                           (loop (cdr rest) acc)
                           (loop (cdr rest) (cons s acc))))))))
        (list->vector (append merged-base extra))))
    ))
