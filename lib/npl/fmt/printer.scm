;;; lib/npl/fmt/printer.scm — Deterministic, idempotent R5RS/R7RS Scheme pretty-printer
;;; Guarantees:
;;; - Spaces only, LF endings, trimmed trailing whitespace, single trailing newline at EOF
;;; - Attached closing parens (never on their own line unless preceded by a line comment)
;;; - Top-level forms separated by exactly 1 blank line
;;; - Inside bodies: 2+ blank lines collapsed to 1
;;; - Inline comments separated by at least 2 spaces
;;; - Lossless preservation of all comments (;, ;;, ;;;, ;;;;, #|...|#, #;) and reader syntax
;;; - Idempotent: fmt(fmt(x)) == fmt(x)

(define (make-spaces n)
  (make-string (max 0 n) #\space))

(define (trim-trailing-spaces line)
  (let loop ((i (- (string-length line) 1)))
    (cond
      ((< i 0) "")
      ((or (char=? (string-ref line i) #\space)
           (char=? (string-ref line i) #\tab))
       (loop (- i 1)))
      (else (substring line 0 (+ i 1))))))

(define (fmt-physical-lines str)
  (let ((len (string-length str)))
    (if (= len 0)
        (values '() #t)
        (let* ((has-final-nl? (char=? (string-ref str (- len 1)) #\newline))
               (body (if has-final-nl? (substring str 0 (- len 1)) str)))
          (values (if (= (string-length body) 0) (list "") (string-split body "\n")) has-final-nl?)))))

(define (join-lines lines)
  (if (null? lines)
      ""
      (let ((out (open-output-string)))
        (display (car lines) out)
        (for-each (lambda (ln)
                    (write-char #\newline out)
                    (display ln out))
                  (cdr lines))
        (get-output-string out))))

(define (fmt-string-contains-char? s ch)
  (let ((len (string-length s)))
    (let loop ((i 0))
      (cond
        ((>= i len) #f)
        ((char=? (string-ref s i) ch) #t)
        (else (loop (+ i 1)))))))

;;; Check if a CST subtree contains any line comment.
(define (node-has-line-comment? node)
  (let ((k (cst-node-kind node)))
    (cond
      ((eq? k 'line-comment) #t)
      ((memq k '(list vector bytevector prefix neoteric document))
       (let loop ((cs (cst-node-children node)))
         (and (pair? cs)
              (or (node-has-line-comment? (car cs))
                  (loop (cdr cs))))))
      (else #f))))

(define (node-has-explicit-newline? node)
  (let ((k (cst-node-kind node)))
    (cond
      ((eq? k 'newline) #t)
      ((memq k '(list vector bytevector prefix neoteric))
       (let loop ((cs (cst-node-children node)))
         (and (pair? cs)
              (or (eq? (cst-node-kind (car cs)) 'newline)
                  (node-has-explicit-newline? (car cs))
                  (loop (cdr cs))))))
      (else #f))))

(define (node-head-symbol node)
  (if (and (eq? (cst-node-kind node) 'list)
           (pair? (cst-node-children node)))
      (let loop ((cs (cst-node-children node)))
        (cond
          ((null? cs) #f)
          ((cst-trivia-node? (car cs)) (loop (cdr cs)))
          ((and (eq? (cst-node-kind (car cs)) 'atom)
                (eq? (cst-token-kind (cst-node-value (car cs))) 'symbol))
           (string->symbol (cst-token-text (cst-node-value (car cs)))))
          (else #f)))
      #f))

(define (node-non-trivia-children node)
  (let loop ((cs (cst-node-children node)) (acc '()))
    (cond
      ((null? cs) (reverse acc))
      ((cst-trivia-node? (car cs)) (loop (cdr cs) acc))
      (else (loop (cdr cs) (cons (car cs) acc))))))

;;; Children for flat rendering: drop layout-only 'newline trivia, keep block comments.
(define (node-flat-children node)
  (let loop ((cs (cst-node-children node)) (acc '()))
    (cond
      ((null? cs) (reverse acc))
      ((eq? (cst-node-kind (car cs)) 'newline) (loop (cdr cs) acc))
      (else (loop (cdr cs) (cons (car cs) acc))))))

(define (named-let-node? node)
  (let ((head (node-head-symbol node)))
    (and (eq? head 'let)
         (let ((items (node-non-trivia-children node)))
           (and (>= (length items) 3)
                (eq? (cst-node-kind (cadr items)) 'atom)
                (eq? (cst-token-kind (cst-node-value (cadr items))) 'symbol))))))

;;; Attempt to render a node on a single line.
;;; Returns string if it contains no line-comments and no embedded newlines, else #f.
(define (render-flat node)
  (let ((k (cst-node-kind node)))
    (cond
      ((eq? k 'atom)
       (let ((txt (cst-token-text (cst-node-value node))))
         (if (fmt-string-contains-char? txt #\newline) #f txt)))
      ((eq? k 'block-comment)
       (let ((txt (cst-node-value node)))
         (if (fmt-string-contains-char? txt #\newline) #f txt)))
      ((memq k '(line-comment newline)) #f)
      ((eq? k 'prefix)
       (let ((children (cst-node-children node)))
         ;; Only flat if no trivia between prefix and target
         (if (and (= (length children) 1)
                  (not (cst-trivia-node? (car children))))
             (let ((inner (render-flat (car children))))
               (and inner (string-append (cst-node-value node) inner)))
             #f)))
      ((eq? k 'neoteric)
       (let loop ((rest (cst-node-children node)) (parts '()))
         (if (null? rest)
             (apply string-append (reverse parts))
             (let ((s (render-flat (car rest))))
               (if (not s)
                   #f
                   (loop (cdr rest) (cons s parts)))))))
      ((memq k '(list vector bytevector))
       (if (node-has-line-comment? node)
           #f
           (let ((open-str (car (cst-node-value node)))
                 (close-str (cdr (cst-node-value node)))
                 (items (node-flat-children node)))
             (let loop ((rest items) (parts '()))
               (if (null? rest)
                   (let ((out (open-output-string)))
                     (display open-str out)
                     (let ploop ((ps (reverse parts)) (first? #t))
                       (when (pair? ps)
                         (unless first? (write-char #\space out))
                         (display (car ps) out)
                         (ploop (cdr ps) #f)))
                     (display close-str out)
                     (get-output-string out))
                   (let ((s (render-flat (car rest))))
                     (if (not s)
                         #f
                         (loop (cdr rest) (cons s parts)))))))))
      (else #f))))

;;; Should this list preserve multiline layout (e.g. special forms with body or explicit breaks)?
(define (force-multiline? node cfg)
  (let ((head (node-head-symbol node)))
    (or (node-has-line-comment? node)
        (and head
             (memq head '(define-library module cond case do guard syntax-rules define-record-type))
             (> (length (node-non-trivia-children node)) 2))
        (and (node-has-explicit-newline? node)
             (or (memq head '(define define-syntax define-values lambda λ
                              let let* letrec letrec* cond case do guard
                              when unless begin if define-library module))
                 (> (length (node-non-trivia-children node)) 3))))))

;;; Main recursive formatter writing into `out` while tracking current column.
(define (format-node node col cfg out)
  (let ((k (cst-node-kind node))
        (width (fmt-config-line-width cfg)))
    (cond
      ((eq? k 'atom)
       (let ((txt (cst-token-text (cst-node-value node))))
         (display txt out)
         (last-line-col col txt)))
      ((eq? k 'block-comment)
       (let ((txt (cst-node-value node)))
         (display txt out)
         (last-line-col col txt)))
      ((eq? k 'line-comment)
       (let ((txt (trim-trailing-spaces (cst-node-value node))))
         (display txt out)
         (+ col (string-length txt))))
      ((eq? k 'prefix)
       (let ((pfx (cst-node-value node))
             (children (cst-node-children node)))
         (display pfx out)
         (let loop ((cs children) (c (+ col (string-length pfx))))
           (if (null? cs)
               c
               (let ((ch (car cs)))
                 (cond
                   ((eq? (cst-node-kind ch) 'newline)
                    (write-char #\newline out)
                    (display (make-spaces col) out)
                    (loop (cdr cs) col))
                   ((eq? (cst-node-kind ch) 'line-comment)
                    (let ((txt (trim-trailing-spaces (cst-node-value ch))))
                      (display "  " out)
                      (display txt out)
                      (loop (cdr cs) (+ c 2 (string-length txt)))))
                   (else
                    (loop (cdr cs) (format-node ch c cfg out)))))))))
      ((eq? k 'neoteric)
       (let loop ((cs (cst-node-children node)) (c col))
         (if (null? cs)
             c
             (loop (cdr cs) (format-node (car cs) c cfg out)))))
      ((memq k '(list vector bytevector))
       (let ((flat (and (not (force-multiline? node cfg))
                        (render-flat node))))
         (if (and flat (<= (+ col (string-length flat)) width))
             (begin
               (display flat out)
               (+ col (string-length flat)))
             (format-delimited-multiline node col cfg out))))
      (else col))))

(define (last-line-col start-col text)
  (let ((len (string-length text)))
    (let loop ((i (- len 1)))
      (cond
        ((< i 0) (+ start-col len))
        ((char=? (string-ref text i) #\newline)
         (- len i 1))
        (else (loop (- i 1)))))))

(define (format-delimited-multiline node open-col cfg out)
  (let* ((open-str (car (cst-node-value node)))
         (close-str (cdr (cst-node-value node)))
         (head-sym (node-head-symbol node))
         (named-let? (named-let-node? node))
         (spec (lookup-indent-spec head-sym cfg))
         (width (fmt-config-line-width cfg))
         (children (cst-node-children node)))
    (display open-str out)
    (let loop ((rest children)
               (col (+ open-col (string-length open-str)))
               (arg-index 0)
               (first-arg-col #f)
               (at-line-start? #f)
               ;; #t whenever the last emitted content on the current output line
               ;; was a line-comment and no `\n` has been written to `out` yet.
               (line-comment-open? #f))
      (if (null? rest)
          (begin
            ;; Never place closing paren on its own line unless preceded by an unclosed line comment
            (when line-comment-open?
              (write-char #\newline out)
              (display (make-spaces open-col) out))
            (display close-str out)
            (if line-comment-open?
                (+ open-col (string-length close-str))
                (+ col (string-length close-str))))
          (let* ((ch (car rest))
                 (ck (cst-node-kind ch)))
            (cond
              ;; Collapse 2+ blank lines inside bodies into at most 1 blank line.
              ;; Do NOT clear `line-comment-open?` unless we actually emit a newline to `out`.
              ((eq? ck 'newline)
               (if (= arg-index 0)
                   (loop (cdr rest) col arg-index first-arg-col at-line-start? line-comment-open?)
                   (let ((blank? (and (>= (cst-node-value ch) 2)
                                      (not at-line-start?))))
                     (when blank?
                       (write-char #\newline out))
                     (loop (cdr rest)
                           col
                           arg-index
                           first-arg-col
                           #t
                           (if blank? #f line-comment-open?)))))
              ;; Line comment: inline (>= 2 spaces) or standalone on its own line
              ((eq? ck 'line-comment)
               (let ((txt (trim-trailing-spaces (cst-node-value ch))))
                 (if (or at-line-start? line-comment-open?)
                     (let ((ind (compute-child-indent head-sym (max 1 arg-index)
                                                      open-col first-arg-col named-let? cfg)))
                       (write-char #\newline out)
                       (display (make-spaces ind) out)
                       (display txt out)
                       (loop (cdr rest) (+ ind (string-length txt))
                             arg-index first-arg-col #f #t))
                     (begin
                       (display "  " out)
                       (display txt out)
                       (loop (cdr rest) (+ col 2 (string-length txt))
                             arg-index first-arg-col #f #t)))))
              ;; Block comment
              ((eq? ck 'block-comment)
               (let ((txt (cst-node-value ch)))
                 (if (or at-line-start? line-comment-open?)
                     (let ((ind (compute-child-indent head-sym (max 1 arg-index)
                                                      open-col first-arg-col named-let? cfg)))
                       (write-char #\newline out)
                       (display (make-spaces ind) out)
                       (display txt out)
                       (loop (cdr rest) (last-line-col ind txt)
                             arg-index first-arg-col #f #f))
                     (begin
                       (when (> arg-index 0) (write-char #\space out))
                       (display txt out)
                       (loop (cdr rest) (last-line-col (+ col (if (> arg-index 0) 1 0)) txt)
                             arg-index first-arg-col #f #f)))))
              ;; Actual expression element
              (else
               (let* ((flat-item (render-flat ch))
                      (stay-on-open-line?
                       (and (not line-comment-open?)
                            (or (= arg-index 0)
                                ;; Keep header arg on line 1 when it fits
                                (and (= arg-index 1)
                                     (not at-line-start?)
                                     (not (memq spec '(cond)))
                                     (or (and flat-item
                                              (<= (+ col 1 (string-length flat-item)) width))
                                         (and (eq? ck 'atom)
                                              (eq? (cst-token-kind (cst-node-value ch)) 'string))))
                                ;; Named let: keep both name and bindings if they fit
                                (and named-let?
                                     (= arg-index 2)
                                     (not at-line-start?)
                                     flat-item
                                     (<= (+ col 1 (string-length flat-item)) width))
                                ;; Keep compact vector/bytevector items packed on lines
                                (and (memq (cst-node-kind node) '(vector bytevector))
                                     (not at-line-start?)
                                     flat-item
                                     (<= (+ col 1 (string-length flat-item)) width))))))
                 (if stay-on-open-line?
                     (let* ((space-added? (> arg-index 0))
                            (start-col (if space-added? (+ col 1) col)))
                       (when space-added? (write-char #\space out))
                       (let ((new-col (format-node ch start-col cfg out)))
                         (loop (cdr rest)
                               new-col
                               (+ arg-index 1)
                               (if (= arg-index 1) start-col first-arg-col)
                               #f
                               #f)))
                     (let* ((ind (compute-child-indent head-sym arg-index
                                                       open-col first-arg-col named-let? cfg)))
                       (write-char #\newline out)
                       (display (make-spaces ind) out)
                       (let ((new-col (format-node ch ind cfg out)))
                         (loop (cdr rest)
                               new-col
                               (+ arg-index 1)
                               (if (and (= arg-index 1) (not first-arg-col)) ind first-arg-col)
                               #f
                               #f))))))))))))

;;; Format a root 'document CST node.
;;; Top-level forms are separated by exactly 1 blank line; leading comments attach to their form.
(define (format-document doc cfg)
  (let ((out (open-output-string))
        (children (cst-node-children doc)))
    (let loop ((rest children)
               (emitted-any? #f)
               (prev-kind #f)
               (pending-blank? #f))
      (if (null? rest)
          (let* ((raw (get-output-string out))
                 (lines (string-split raw "\n"))
                 ;; Strip leading/trailing blank lines without mutating string literal interiors
                 (trimmed-lead
                  (let lloop ((ls lines))
                    (if (and (pair? ls) (string=? (trim-trailing-spaces (car ls)) ""))
                        (lloop (cdr ls))
                        ls)))
                 (trimmed-both
                  (reverse
                   (let rloop ((ls (reverse trimmed-lead)))
                     (if (and (pair? ls) (string=? (trim-trailing-spaces (car ls)) ""))
                         (rloop (cdr ls))
                         ls)))))
            (if (null? trimmed-both)
                ""
                (string-append (join-lines trimmed-both) "\n")))
          (let* ((ch (car rest))
                 (ck (cst-node-kind ch)))
            (cond
              ((eq? ck 'newline)
               (loop (cdr rest)
                     emitted-any?
                     prev-kind
                     (or pending-blank? (>= (cst-node-value ch) 2))))
              ((eq? ck 'line-comment)
               (let ((txt (trim-trailing-spaces (cst-node-value ch))))
                 (cond
                   ;; Inline trailing comment on same line as previous top-level form
                   ((and emitted-any?
                         (not pending-blank?)
                         (not (eq? prev-kind 'line-comment))
                         (not (eq? prev-kind 'newline)))
                    (display "  " out)
                    (display txt out)
                    (write-char #\newline out)
                    (loop (cdr rest) #t 'inline-comment #f))
                   (else
                    (when (and emitted-any?
                               (or pending-blank?
                                   (not (eq? prev-kind 'line-comment))))
                      (write-char #\newline out))
                    (display txt out)
                    (write-char #\newline out)
                    (loop (cdr rest) #t 'line-comment #f)))))
              (else
               (when emitted-any?
                 ;; Top-level forms separated by 1 blank line, unless directly preceded by attached comment
                 (unless (and (eq? prev-kind 'line-comment) (not pending-blank?))
                   (write-char #\newline out)))
               (format-node ch 0 cfg out)
               (if (and (pair? (cdr rest))
                        (eq? (cst-node-kind (cadr rest)) 'line-comment))
                   (begin
                     (display "  " out)
                     (display (trim-trailing-spaces (cst-node-value (cadr rest))) out)
                     (write-char #\newline out)
                     (loop (cddr rest) #t 'inline-comment #f))
                   (begin
                     (write-char #\newline out)
                     (loop (cdr rest) #t ck #f))))))))))

;;; Public entry: format a source string.
;;; Returns (values formatted-string #f) on success, or (values #f <cst-error>) on syntax error.
(define (fmt-string src . maybe-cfg)
  (let ((cfg (if (pair? maybe-cfg) (car maybe-cfg) (default-fmt-config))))
    (call-with-values (lambda () (cst-parse src))
      (lambda (doc err)
        (if err
            (values #f err)
            (values (format-document doc cfg) #f))))))

;;; Check whether `src` is already canonically formatted (comparing exact bytes including LF).
;;; Returns (values clean? formatted-or-#f err-or-#f).
(define (fmt-check-string src . maybe-cfg)
  (let ((cfg (if (pair? maybe-cfg) (car maybe-cfg) (default-fmt-config))))
    (call-with-values (lambda () (fmt-string src cfg))
      (lambda (formatted err)
        (if err
            (values #f #f err)
            (values (string=? src formatted)
                    formatted
                    #f))))))

;;; Simple unified diff generator for `npl fmt --diff` using physical file lines.
(define (fmt-unified-diff filename old-str new-str)
  (if (string=? old-str new-str)
      ""
      (call-with-values (lambda () (fmt-physical-lines (cst-normalize-newlines old-str)))
        (lambda (old-lines old-has-nl?)
          (call-with-values (lambda () (fmt-physical-lines new-str))
            (lambda (new-lines new-has-nl?)
              (let ((out (open-output-string)))
                (display (string-append "--- " filename "\n") out)
                (display (string-append "+++ " filename " (formatted)\n") out)
                (display (string-append "@@ -1," (number->string (length old-lines))
                                        " +1," (number->string (length new-lines))
                                        " @@\n")
                         out)
                (let loop ((os old-lines) (ns new-lines))
                  (cond
                    ((and (null? os) (null? ns))
                     (get-output-string out))
                    ((and (pair? os) (pair? ns) (string=? (car os) (car ns)))
                     (let ((last-old? (null? (cdr os)))
                           (last-new? (null? (cdr ns))))
                       (if (and last-old? last-new? (not (eqv? old-has-nl? new-has-nl?)))
                           (begin
                             (display (string-append "-" (car os) "\n") out)
                             (unless old-has-nl?
                               (display "\\ No newline at end of file\n" out))
                             (display (string-append "+" (car ns) "\n") out)
                             (unless new-has-nl?
                               (display "\\ No newline at end of file\n" out))
                             (loop (cdr os) (cdr ns)))
                           (begin
                             (display (string-append " " (car os) "\n") out)
                             (loop (cdr os) (cdr ns))))))
                    ((null? os)
                     (display (string-append "+" (car ns) "\n") out)
                     (when (and (null? (cdr ns)) (not new-has-nl?))
                       (display "\\ No newline at end of file\n" out))
                     (loop os (cdr ns)))
                    ((null? ns)
                     (display (string-append "-" (car os) "\n") out)
                     (when (and (null? (cdr os)) (not old-has-nl?))
                       (display "\\ No newline at end of file\n" out))
                     (loop (cdr os) ns))
                    (else
                     (display (string-append "-" (car os) "\n") out)
                     (when (and (null? (cdr os)) (not old-has-nl?))
                       (display "\\ No newline at end of file\n" out))
                     (display (string-append "+" (car ns) "\n") out)
                     (when (and (null? (cdr ns)) (not new-has-nl?))
                       (display "\\ No newline at end of file\n" out))
                     (loop (cdr os) (cdr ns))))))))))))
