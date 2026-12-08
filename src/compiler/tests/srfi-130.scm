(import (scheme base)
        (scheme write)
        (scheme process-context)
        (npl string cursor)
        (prefix (srfi 130) s130:))

(include "framework.scm")

(define (main)
  (define s "abcdef")
  (define s3 "abcb")
  (define s4 "aaab")
  (define s5 "abab")
  (define c (string-cursor-start s))
  (test-identity "string-cursor?"
                 (lambda () (string-cursor? c))
                 #t)
  (test-identity "index is not a cursor"
                 (lambda () (string-cursor? 0))
                 #f)
  (test-identity "string-ref/cursor"
                 (lambda ()
                   (char=? (string-ref/cursor s (string-cursor-forward s c 2))
                           #\c))
                 #t)
  (test-equal "string-cursor->index"
              (lambda () (string-cursor->index s (string-cursor-next s c)))
              1)
  (test-identity "string-cursor=?"
                 (lambda ()
                   (string-cursor=?
                    c (string-cursor-prev s (string-cursor-next s c))))
                 #t)
  (test-identity "string-cursor<?"
                 (lambda () (string-cursor<? c (string-cursor-next s c)))
                 #t)
  (test-equal "string-cursor-diff"
              (lambda ()
                (string-cursor-diff s c (string-cursor-forward s c 3)))
              3)
  (test-equal "substring/cursors"
               (lambda ()
                 (substring/cursors s
                                    (string-cursor-forward s c 1)
                                    (string-cursor-forward s c 3)))
               "bc")
  (test-identity "string->list/cursors"
                 (lambda ()
                   (equal? (string->list/cursors s c (string-cursor-forward s c 3))
                           '(#\a #\b #\c)))
                 #t)
  (test-identity "string-index returns a cursor"
                 (lambda () (string-cursor? (string-index s #\c c)))
                 #t)
  (test-equal "string-index with cursor"
              (lambda () (string-cursor->index s (string-index s #\c c)))
              2)
  (test-equal "string-index miss returns end"
              (lambda () (string-cursor->index s (string-index s #\z)))
              6)
  (test-equal "string-index-right returns the successor"
              (lambda ()
                (string-cursor->index s3 (string-index-right s3 #\b)))
              4)
  (test-equal "string-skip"
              (lambda () (string-cursor->index s4 (string-skip s4 #\a)))
              3)
  (test-equal "string-contains with cursor"
              (lambda ()
                (string-cursor->index s (string-contains s "cd" c)))
              2)
  (test-equal "string-contains-right"
              (lambda ()
                (string-cursor->index s5 (string-contains-right s5 "ab")))
              2)
  (test-equal "string-copy/cursors defaults"
               (lambda () (string-copy/cursors s))
               "abcdef")
  (test-equal "string-replicate"
               (lambda () (string-replicate s 2 8))
               "cdefab")
  (test-identity "string-split"
                 (lambda () (equal? (string-split "a,b,,c" #\,)
                                    '("a" "b" "" "c")))
                 #t)
  (test-identity "string-split limit"
                 (lambda () (equal? (string-split "a,b,c" "," 'infix 1)
                                    '("a" "b,c")))
                 #t)
  (test-identity "string-split prefix grammar"
                 (lambda () (equal? (string-split ",a," "," 'prefix)
                                    '("a" "")))
                 #t)
  (test-identity "string-split suffix grammar"
                 (lambda () (equal? (string-split "a," "," 'suffix)
                                    '("a")))
                 #t)
  (test-identity "string-split empty input"
                 (lambda () (null? (string-split "" ",")))
                 #t)
  (test-identity "string-split empty delimiter"
                 (lambda () (equal? (string-split "abc" "")
                                    '("a" "b" "c")))
                 #t)
  (test-identity "string-split empty delimiter with limit"
                 (lambda () (equal? (string-split "abc" "" 'infix 1)
                                    '("a" "bc")))
                 #t)
  (test-equal "string-remove"
               (lambda () (string-remove #\a "banana"))
               "bnn")
  (test-equal "string-for-each-cursor"
              (lambda ()
                (let ((sum 0))
                  (string-for-each-cursor
                   (lambda (cursor)
                     (set! sum (+ sum (string-cursor->index s cursor))))
                   "abcd")
                  sum))
              6)
  (test-equal "string-pad with cursors"
               (lambda ()
                 (string-pad "abc" 5 #\space
                             (string-cursor-start "abc")
                             (string-cursor-end "abc")))
               "  abc")
  (test-equal "srfi 130 alias"
               (lambda () (s130:substring/cursors s 1 3))
               "bc")
  (finish-tests "srfi-130"))
(main)
