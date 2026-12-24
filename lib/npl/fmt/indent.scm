;;; lib/npl/fmt/indent.scm — R5RS/R7RS indent spec table & indentation calculator
;;; Shared by both `npl fmt` printer and `npl lsp` onTypeFormatting.

(define *builtin-indent-specs*
  '((define . defun)
    (define-values . defun)
    (define-syntax . defun)
    (define-record-type . define-record-type)
    (define-library . define-library)
    (module . define-library)
    (lambda . lambda)
    (λ . lambda)
    (case-lambda . 0)
    (let . let)
    (let* . let*)
    (letrec . let*)
    (letrec* . let*)
    (let-values . let*)
    (let*-values . let*)
    (let-syntax . let*)
    (letrec-syntax . let*)
    (parameterize . let*)
    (when . 1)
    (unless . 1)
    (begin . 0)
    (if . if)
    (cond . cond)
    (case . case)
    (do . do)
    (guard . guard)
    (syntax-rules . syntax-rules)
    (with-input-from-file . 1)
    (with-output-to-file . 1)
    (call-with-input-file . 1)
    (call-with-output-file . 1)
    (call-with-port . 1)
    (dynamic-wind . 0)))

(define (lookup-indent-spec head-sym cfg)
  (cond
    ((not (symbol? head-sym)) #f)
    ((assq head-sym (fmt-config-indent-specs cfg)) => cdr)
    ((assq head-sym *builtin-indent-specs*) => cdr)
    ;; Heuristic convention for user macros: `define-*` and `with-*`
    (else
     (let ((s (symbol->string head-sym)))
       (cond
         ((and (>= (string-length s) 7)
               (string=? (substring s 0 7) "define-"))
          'defun)
         ((and (>= (string-length s) 5)
               (string=? (substring s 0 5) "with-"))
          1)
         (else #f))))))

;;; Compute the column to indent the `arg-index`-th child (1-based; 0 is head)
;;; of a list starting at `open-col`.
;;; `first-arg-col` is the column where arg 1 starts if on the opening line, or #f.
;;; `is-named-let?` is #t for `(let loop ((i 0)) ...)`.
(define (compute-child-indent head-sym arg-index open-col first-arg-col is-named-let? cfg)
  (let ((spec (lookup-indent-spec head-sym cfg)))
    (cond
      ;; Special form: `if` — default modern 2/2, configurable to Scheme standard 4/4
      ((eq? spec 'if)
       (if (eq? (fmt-config-if-style cfg) 'standard)
           (or first-arg-col (+ open-col 4))
           (+ open-col 2)))
      ;; `cond`: clauses align vertically with 1st clause (or open-col + 2)
      ((eq? spec 'cond)
       (if (and first-arg-col (> arg-index 1))
           first-arg-col
           (+ open-col 2)))
      ;; `define` / `define-syntax`: header on line 1, body indent 2; wrapped params indent 4
      ((eq? spec 'defun)
       (if (= arg-index 1)
           (+ open-col 4)
           (+ open-col 2)))
      ;; `lambda`: params on line 1, body indent 2
      ((eq? spec 'lambda)
       (+ open-col 2))
      ;; `let` (including named let) & `let*`/`letrec`
      ((or (eq? spec 'let) (eq? spec 'let*))
       (let ((body-start (if (and (eq? spec 'let) is-named-let?) 3 2)))
         (if (< arg-index body-start)
             (or first-arg-col (+ open-col 2))
             (+ open-col 2))))
      ;; `case`, `do`, `guard`, `syntax-rules`, `define-library`, `define-record-type`
      ((memq spec '(case do guard syntax-rules define-library define-record-type))
       (+ open-col 2))
      ;; Numeric special-form header count `n` or `(body n)`
      ((integer? spec)
       (if (<= arg-index spec)
           (or first-arg-col (+ open-col 4))
           (+ open-col 2)))
      ((and (pair? spec) (eq? (car spec) 'body))
       (if (<= arg-index (cadr spec))
           (or first-arg-col (+ open-col 4))
           (+ open-col 2)))
      ;; Rule A (Procedure / Macro Call): align with 1st argument if on opening line,
      ;; else indent by 2 spaces relative to opening paren.
      (else
       (if first-arg-col
           first-arg-col
           (+ open-col 2))))))

;;; Compute indentation for a new line at `target-line` (0-based) in `src`
;;; Used by LSP `textDocument/onTypeFormatting` on `\n` or `)`.
(define (fmt-compute-line-indent src target-line cfg)
  (call-with-values (lambda () (cst-tokenize src))
    (lambda (tokens err)
      (if err
          0
          ;; Walk tokens before `target-line` tracking open paren stack
          (let loop ((rest tokens) (stack '()))
            (cond
              ((null? rest)
               (if (null? stack)
                   0
                   (let* ((top (car stack))
                          (open-col (vector-ref top 0))
                          (head-sym (vector-ref top 1))
                          (arg-count (vector-ref top 2))
                          (first-arg-col (vector-ref top 3))
                          (named-let? (vector-ref top 4)))
                     (compute-child-indent head-sym
                                           (max 1 arg-count)
                                           open-col
                                           first-arg-col
                                           named-let?
                                           cfg))))
              (else
               (let* ((tok (car rest))
                      (kind (cst-token-kind tok))
                      (sp (cst-token-span tok))
                      (ln (cst-span-start-line sp))
                      (col (cst-span-start-col sp)))
                 (if (>= ln target-line)
                     (loop '() stack)
                     (cond
                       ((memq kind '(open-paren open-bracket open-vector open-bytevector))
                        ;; Frame: #(open-col head-sym arg-count first-arg-col named-let? open-line)
                        (loop (cdr rest)
                              (cons (vector col #f 0 #f #f ln) stack)))
                       ((memq kind '(close-paren close-bracket))
                        (let ((new-stack (if (pair? stack) (cdr stack) '())))
                          ;; Count closed form as an argument in parent frame
                          (when (pair? new-stack)
                            (let ((p (car new-stack)))
                              (vector-set! p 2 (+ (vector-ref p 2) 1))))
                          (loop (cdr rest) new-stack)))
                       ((memq kind '(newline line-comment block-comment))
                        (loop (cdr rest) stack))
                       (else
                        (when (pair? stack)
                          (let* ((top (car stack))
                                 (cnt (vector-ref top 2))
                                 (open-ln (vector-ref top 5)))
                            (cond
                              ((= cnt 0)
                               (when (eq? kind 'symbol)
                                 (vector-set! top 1 (string->symbol (cst-token-text tok))))
                               (vector-set! top 2 1))
                              ((= cnt 1)
                               (when (= ln open-ln)
                                 (vector-set! top 3 col))
                               (when (and (eq? (vector-ref top 1) 'let)
                                          (eq? kind 'symbol))
                                 (vector-set! top 4 #t))
                               (vector-set! top 2 2))
                              (else
                               (vector-set! top 2 (+ cnt 1))))))
                        (loop (cdr rest) stack))))))))))))
