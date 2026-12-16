;; (npl parse peg) — Pure-NPL Packrat Parsing Expression Grammar (PEG) engine.
;;
;; Supports ordered choice, sequences, repetition (*, +, ?), positive/negative
;; lookahead (&, !), semantic actions, substring capture, recursive grammars,
;; and linear-time packrat memoization keyed by (rule . pos).
(define-library (npl parse peg)
  (export peg-lit
          peg-char
          peg-char-set
          peg-any
          peg-eof
          peg-empty
          peg-seq
          peg-alt
          peg-many
          peg-many1
          peg-opt
          peg-and
          peg-not
          peg-map
          peg-capture
          peg-ref
          make-peg-grammar
          peg-grammar?
          peg-match
          peg-parse
          peg-result?
          peg-result-value
          peg-result-pos
          peg-error?
          peg-error-pos
          peg-error-expected)
  (import (scheme base)
          (scheme case-lambda)
          (npl char-set)
          (npl hashtable)
          (npl comparator))
  (begin
    ;; ---- Result & Error Records ----

    (define-record-type <peg-result>
      (%make-peg-result value pos)
      peg-result?
      (value peg-result-value)
      (pos peg-result-pos))

    (define-record-type <peg-error>
      (%make-peg-error pos expected)
      peg-error?
      (pos peg-error-pos)
      (expected peg-error-expected))

    (define-record-type <peg-grammar>
      (%make-peg-grammar start rules)
      peg-grammar?
      (start peg-grammar-start)
      (rules peg-grammar-rules))

    ;; Sentinel placed in memo table while evaluating (rule . pos) to break
    ;; direct or indirect left-recursion cycles cleanly.
    (define *peg-in-progress* (list 'peg-in-progress))

    ;; ---- Pattern AST Constructors ----

    (define (peg-lit str)
      (unless (string? str) (error 'peg-lit "expected string" str))
      (vector 'lit str))

    (define (peg-char pred-or-char)
      (cond
        ((char? pred-or-char) (vector 'char pred-or-char))
        ((procedure? pred-or-char) (vector 'char-pred pred-or-char))
        (else (error 'peg-char "expected char or predicate" pred-or-char))))

    (define (peg-char-set cs)
      (unless (char-set? cs) (error 'peg-char-set "expected char-set" cs))
      (vector 'char-set cs))

    (define (peg-any) (vector 'any))
    (define (peg-eof) (vector 'eof))
    (define (peg-empty) (vector 'empty))

    (define (peg-seq . pats) (vector 'seq pats))
    (define (peg-alt . pats) (vector 'alt pats))
    (define (peg-many pat) (vector 'many pat))
    (define (peg-many1 pat) (vector 'many1 pat))
    (define (peg-opt pat) (vector 'opt pat))
    (define (peg-and pat) (vector 'and pat))
    (define (peg-not pat) (vector 'not pat))

    (define (peg-map proc pat)
      (unless (procedure? proc) (error 'peg-map "expected procedure" proc))
      (vector 'map proc pat))

    (define (peg-capture pat) (vector 'capture pat))

    (define (peg-ref name)
      (unless (symbol? name) (error 'peg-ref "expected rule symbol" name))
      (vector 'ref name))

    (define (make-peg-grammar start rules)
      (unless (symbol? start) (error 'make-peg-grammar "expected start symbol" start))
      (let ((tbl (make-hash-table (make-eq-comparator))))
        (for-each (lambda (entry)
                    (unless (and (pair? entry) (symbol? (car entry)))
                      (error 'make-peg-grammar "expected (name . pattern)" entry))
                    (hash-table-set! tbl (car entry) (cdr entry)))
                  rules)
        (%make-peg-grammar start tbl)))

    ;; ---- Packrat Evaluator ----

    (define (peg-str-match-at? input pos lit)
      (let ((llen (string-length lit))
            (ilen (string-length input)))
        (and (<= (+ pos llen) ilen)
             (let loop ((i 0))
               (or (= i llen)
                   (and (char=? (string-ref input (+ pos i)) (string-ref lit i))
                        (loop (+ i 1))))))))

    (define (peg-eval-pat pat input len pos rules memo)
      (let ((tag (vector-ref pat 0)))
        (case tag
          ((empty)
           (%make-peg-result '() pos))
          ((eof)
           (if (= pos len)
               (%make-peg-result (eof-object) pos)
               (%make-peg-error pos "end of input")))
          ((any)
           (if (< pos len)
               (%make-peg-result (string-ref input pos) (+ pos 1))
               (%make-peg-error pos "any character")))
          ((lit)
           (let ((s (vector-ref pat 1)))
             (if (peg-str-match-at? input pos s)
                 (%make-peg-result s (+ pos (string-length s)))
                 (%make-peg-error pos s))))
          ((char)
           (let ((c (vector-ref pat 1)))
             (if (and (< pos len) (char=? (string-ref input pos) c))
                 (%make-peg-result c (+ pos 1))
                 (%make-peg-error pos (string c)))))
          ((char-pred)
           (let ((pred (vector-ref pat 1)))
             (if (and (< pos len) (pred (string-ref input pos)))
                 (%make-peg-result (string-ref input pos) (+ pos 1))
                 (%make-peg-error pos "matching character"))))
          ((char-set)
           (let ((cs (vector-ref pat 1)))
             (if (and (< pos len) (char-set-contains? cs (string-ref input pos)))
                 (%make-peg-result (string-ref input pos) (+ pos 1))
                 (%make-peg-error pos "character in set"))))
          ((seq)
           (let loop ((ps (vector-ref pat 1)) (cur pos) (vals '()))
             (if (null? ps)
                 (%make-peg-result (reverse vals) cur)
                 (let ((r (peg-eval-pat (car ps) input len cur rules memo)))
                   (if (peg-result? r)
                       (loop (cdr ps) (peg-result-pos r) (cons (peg-result-value r) vals))
                       r)))))
          ((alt)
           (let loop ((ps (vector-ref pat 1)) (best-err #f))
             (if (null? ps)
                 (or best-err (%make-peg-error pos "alternative"))
                 (let ((r (peg-eval-pat (car ps) input len pos rules memo)))
                   (if (peg-result? r)
                       r
                       (let ((next-err
                              (if (or (not best-err)
                                      (> (peg-error-pos r) (peg-error-pos best-err)))
                                  r
                                  best-err)))
                         (loop (cdr ps) next-err)))))))
          ((many)
           (let ((sub (vector-ref pat 1)))
             (let loop ((cur pos) (vals '()))
               (let ((r (peg-eval-pat sub input len cur rules memo)))
                 (if (and (peg-result? r) (> (peg-result-pos r) cur))
                     (loop (peg-result-pos r) (cons (peg-result-value r) vals))
                     (%make-peg-result (reverse vals) cur))))))
          ((many1)
           (let* ((sub (vector-ref pat 1))
                  (first (peg-eval-pat sub input len pos rules memo)))
             (if (peg-error? first)
                 first
                 (let loop ((cur (peg-result-pos first))
                            (vals (list (peg-result-value first))))
                   (let ((r (peg-eval-pat sub input len cur rules memo)))
                     (if (and (peg-result? r) (> (peg-result-pos r) cur))
                         (loop (peg-result-pos r) (cons (peg-result-value r) vals))
                         (%make-peg-result (reverse vals) cur)))))))
          ((opt)
           (let ((r (peg-eval-pat (vector-ref pat 1) input len pos rules memo)))
             (if (peg-result? r)
                 r
                 (%make-peg-result #f pos))))
          ((and)
           (let ((r (peg-eval-pat (vector-ref pat 1) input len pos rules memo)))
             (if (peg-result? r)
                 (%make-peg-result #t pos)
                 r)))
          ((not)
           (let ((r (peg-eval-pat (vector-ref pat 1) input len pos rules memo)))
             (if (peg-result? r)
                 (%make-peg-error pos "negative lookahead")
                 (%make-peg-result #t pos))))
          ((map)
           (let ((r (peg-eval-pat (vector-ref pat 2) input len pos rules memo)))
             (if (peg-result? r)
                 (%make-peg-result ((vector-ref pat 1) (peg-result-value r))
                                   (peg-result-pos r))
                 r)))
          ((capture)
           (let ((r (peg-eval-pat (vector-ref pat 1) input len pos rules memo)))
             (if (peg-result? r)
                 (%make-peg-result (substring input pos (peg-result-pos r))
                                   (peg-result-pos r))
                 r)))
          ((ref)
           (let* ((name (vector-ref pat 1))
                  (key (cons name pos))
                  (cached (hash-table-ref/default memo key #f)))
             (cond
               ((eq? cached *peg-in-progress*)
                (%make-peg-error pos (string-append "left-recursive rule "
                                                    (symbol->string name))))
               (cached cached)
               (else
                (let ((rule-pat (and rules (hash-table-ref/default rules name #f))))
                  (unless rule-pat
                    (error 'peg-match "undefined PEG rule" name))
                  (hash-table-set! memo key *peg-in-progress*)
                  (let ((res (peg-eval-pat rule-pat input len pos rules memo)))
                    (hash-table-set! memo key res)
                    res))))))
          (else
           (error 'peg-match "invalid PEG pattern" pat)))))

    (define peg-match
      (case-lambda
        ((pat-or-grammar input) (peg-match pat-or-grammar input 0))
        ((pat-or-grammar input start-pos)
         (unless (string? input) (error 'peg-match "expected input string" input))
         (let ((memo (make-hash-table (make-default-comparator)))
               (len (string-length input)))
           (if (peg-grammar? pat-or-grammar)
               (peg-eval-pat (peg-ref (peg-grammar-start pat-or-grammar))
                             input len start-pos
                             (peg-grammar-rules pat-or-grammar) memo)
               (peg-eval-pat pat-or-grammar input len start-pos #f memo))))))

    (define (peg-parse pat-or-grammar input)
      (let ((res (peg-match pat-or-grammar input 0)))
        (cond
          ((peg-error? res) res)
          ((= (peg-result-pos res) (string-length input))
           (peg-result-value res))
          (else
           (%make-peg-error (peg-result-pos res) "end of input")))))))
