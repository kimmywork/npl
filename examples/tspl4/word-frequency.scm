; TSPL4 Section 12.4, ported from (rnrs) to R7RS/NPL.
;
; R6RS record protocols and open-file-input-port/open-file-output-port are
; replaced by R7RS define-record-type + open-input-file/open-output-file;
; R6RS get-char/lookahead-char/put-char/put-string/put-datum map to the R7RS
; read-char/peek-char/write-char/write-string/write procedures.
(import (scheme base)
        (scheme char)
        (scheme cxr)
        (scheme file)
        (scheme process-context)
        (scheme write))

;;; If the next character on p is a letter, get-word reads a word from p and
;;; returns it in a string. If the character is not a letter, get-word
;;; returns the character (on eof, the eof object).
(define get-word
  (lambda (p)
    (let ((c (read-char p)))
      (if (eq? (char-type c) 'letter)
          (list->string
            (let loop ((c c))
              (cons
                c
                (if (memq (char-type (peek-char p)) '(letter digit))
                    (loop (read-char p))
                    '()))))
          c))))

;;; char-type tests for the eof-object first, since the eof-object may not be
;;; a valid argument to char-alphabetic? or char-numeric?. It returns the
;;; eof-object, the symbol letter, the symbol digit, or the argument itself if
;;; it is not a letter or digit.
(define char-type
  (lambda (c)
    (cond
      ((eof-object? c) c)
      ((char-alphabetic? c) 'letter)
      ((char-numeric? c) 'digit)
      (else c))))

;;; Tree nodes are represented as a record type with four fields: word, left,
;;; right, and count. Only one field, word, is initialized by an argument to
;;; the constructor procedure make-tnode. The remaining fields are initialized
;;; by the constructor and changed by subsequent operations.
;;;
;;; R7RS define-record-type has no protocol clause, so the primitive
;;; constructor takes all four fields and make-tnode preserves the book's
;;; one-argument interface.
(define-record-type <tnode>
  (%make-tnode word left right count)
  tnode?
  (word tnode-word)
  (left tnode-left tnode-left-set!)
  (right tnode-right tnode-right-set!)
  (count tnode-count tnode-count-set!))

(define (make-tnode word)
  (%make-tnode word '() '() 1))

;;; If the word already exists in the tree, tree increments its count.
;;; Otherwise, a new tree node is created and put into the tree. In any case,
;;; the new or modified tree is returned.
(define tree
  (lambda (node word)
    (cond
      ((null? node) (make-tnode word))
      ((string=? word (tnode-word node))
       (tnode-count-set! node (+ (tnode-count node) 1))
       node)
      ((string<? word (tnode-word node))
       (tnode-left-set! node (tree (tnode-left node) word))
       node)
      (else
       (tnode-right-set! node (tree (tnode-right node) word))
       node))))

;;; tree-print prints the tree in "in-order," i.e., left subtree, then node,
;;; then right subtree. For each word, the count and the word are printed on a
;;; single line.
(define tree-print
  (lambda (node p)
    (unless (null? node)
      (tree-print (tnode-left node) p)
      (write (tnode-count node) p)
      (write-char #\space p)
      (write-string (tnode-word node) p)
      (newline p)
      (tree-print (tnode-right node) p))))

;;; frequency is the driver routine. It opens the files, reads the words, and
;;; enters them into the tree. When the input port reaches end-of-file, it
;;; prints the tree and closes the ports.
(define frequency
  (lambda (infn outfn)
    (let ((ip (open-input-file infn))
          (op (open-output-file outfn)))
      (let loop ((root '()))
        (let ((w (get-word ip)))
          (cond
            ((eof-object? w) (tree-print root op))
            ((string? w) (loop (tree root w)))
            (else (loop root)))))
      (close-port ip)
      (close-port op))))

(unless (= (length (command-line)) 3)
  (write-string "usage: " (current-error-port))
  (write-string (car (command-line)) (current-error-port))
  (write-string " input-filename output-filename\n" (current-error-port))
  (exit #f))

(frequency (cadr (command-line)) (caddr (command-line)))
