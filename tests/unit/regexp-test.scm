;; Unit tests for (npl regexp) / (srfi 115) and (npl regexp sre).
(import (scheme base)
        (npl char-set)
        (npl regexp)
        (npl regexp sre)
        (prefix (srfi 115) s115:)
        (npl test))

(test-begin "npl-regexp")

(test-assert "predicates-and-sre"
  (let ((re (regexp '(: "foo" (+ numeric)))))
    (and (regexp? re)
         (not (regexp? "foo"))
         (equal? '(: "foo" (+ numeric)) (regexp->sre re))
         (valid-sre? '(: "a" (* digit)))
         (valid-sre? re)
         (not (valid-sre? '(unknown-op 123)))
         (sre-valid? '(: "a" "b"))
         (vector? (sre-compile '(: "a" "b")))
         (pair? (sre-char-set->sre (string->char-set "abc")))
         (char-set? (sre-named-char-set 'alpha #t))
         (char-set? (sre-word-char-set #f))
         (regexp-matches? (regexp (char-set->sre (string->char-set "abc"))) "b")
         (regexp-matches? (rx "ab" (+ digit)) "ab42")
         (s115:regexp-matches? (s115:rx "hi" space "there") "hi there"))))

(test-assert "matching-submatches-and-options"
  (let ((m (regexp-search '(: ($ word) (+ (or space punct)) (-> rhs word)) "cats & dogs")))
    (and (regexp-match? m)
         (= 2 (regexp-match-count m))
         (equal? "cats & dogs" (regexp-match-submatch m 0))
         (equal? "cats" (regexp-match-submatch m 1))
         (equal? "dogs" (regexp-match-submatch m 2))
         (equal? "dogs" (regexp-match-submatch m 'rhs))
         (= 0 (regexp-match-submatch-start m 1))
         (= 4 (regexp-match-submatch-end m 1))
         (= 7 (regexp-match-submatch-start m 'rhs))
         (= 11 (regexp-match-submatch-end m 'rhs))
         (equal? '("cats & dogs" "cats" "dogs") (regexp-match->list m))
         (regexp-matches? '(w/nocase "needle") "nEEdle")
         (not (regexp-matches? '(w/nocase (~ ("Aab"))) "B"))
         (regexp-matches? '(w/ascii bos (* alpha) eos) "English")
         (not (regexp-matches? '(w/ascii bos (* alpha) eos) "Ελληνική"))
         (equal? '("12-34-56" "12" "56")
                 (regexp-match->list
                   (regexp-matches '(: ($ (+ digit)) "-" (w/nocapture ($ (+ digit))) "-" ($ (+ digit)))
                                   "12-34-56")))
         (regexp-matches? '(: ($ (+ alpha)) "-" (backref 1)) "foo-foo")
         (not (regexp-matches? '(: ($ (+ alpha)) "-" (backref 1)) "foo-bar")))))

(test-assert "quantifiers-non-greedy-and-lookaround"
  (and (equal? "<a>" (regexp-match-submatch (regexp-search '(: "<" (*? any) ">") "<a><b>") 0))
       (equal? "<a><b>" (regexp-match-submatch (regexp-search '(: "<" (* any) ">") "<a><b>") 0))
       (regexp-matches? '(: (= 3 (** 1 3 numeric) ".") (** 1 3 numeric)) "192.168.1.10")
       (not (regexp-matches? '(: (= 3 (** 1 3 numeric) ".") (** 1 3 numeric)) "192.0168.1.10"))
       (regexp-matches? '(: "regular" (look-ahead " expression") " expression")
                        "regular expression")
       (not (regexp-matches? '(: "regular" (neg-look-ahead " expression") " expression")
                             "regular expression"))
       (equal? "bar"
               (regexp-match-submatch (regexp-search '(: (look-behind "foo") "bar") "foobar") 0))
       (not (regexp-search '(: (neg-look-behind "foo") "bar") "foobar"))))

(test-assert "fold-extract-split-partition-replace"
  (and (equal? '("192" "168" "0" "1")
               (regexp-extract '(+ numeric) "192.168.0.1"))
       (equal? '("a" "" "b" "")
               (regexp-split '(",;") "a,,b,"))
       (equal? '("" " " "fee" " " "fi" "  " "fo" "\t" "fum" "\n")
               (regexp-partition '(+ space) " fee fi  fo\tfum\n"))
       (equal? '("")
               (regexp-partition '(+ space) ""))
       (equal? "one_two three"
               (regexp-replace '(+ space) "one two three" "_"))
       (equal? "one two_three"
               (regexp-replace '(+ space) "one two three" "_" 0 #f 1))
       (equal? "one_two_three"
               (regexp-replace-all '(+ space) "one two three" "_"))
       (equal? "dogs & cats"
               (regexp-replace '(: ($ word) " & " ($ word))
                               "cats & dogs"
                               '(2 " & " 1)))
       (= 3 (regexp-fold 'word (lambda (i m s acc) (+ acc 1)) 0 "one two three"))))

(test-end "npl-regexp")
(finish-tests "npl-regexp")
