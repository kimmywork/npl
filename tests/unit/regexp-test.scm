;; Unit tests for (npl regexp) / (srfi 115) and (npl regexp sre).
(import (scheme base)
        (npl char-set)
        (npl regexp)
        (npl regexp sre)
        (prefix (srfi 115) s115:)
        (npl test))

(test-begin "npl-regexp")

(test-assert "predicates-and-sre"
  (let ((re (regexp '(: "foo" (+ numeric))))
        (prefix "ab")
        (parts '("x" "y")))
    (and (regexp? re)
         (not (regexp? "foo"))
         (equal? '(: "foo" (+ numeric)) (regexp->sre re))
         (valid-sre? '(: "a" (* digit)))
         (valid-sre? re)
         (not (valid-sre? '(unknown-op 123)))
         (not (valid-sre? '(or . 1)))
         (not (valid-sre? '(: "a" . "b")))
         (not (valid-sre? '(and #\a . #\b)))
         (not (valid-sre? '(look-behind (* #\a))))
         (not (valid-sre? '(neg-look-behind (+ "ab"))))
         (valid-sre? '(look-behind "abc"))
         (valid-sre? '(look-behind (= 2 "ab")))
         (valid-sre? '(or))
         (sre-valid? '(: "a" "b"))
         (vector? (sre-compile '(: "a" "b")))
         (pair? (sre-char-set->sre (string->char-set "abc")))
         ;; Singleton intervals in / have both endpoints
         (equal? '(/ "aa" "zz") (char-set->sre (string->char-set "az")))
         (char=? #\a (char-set->sre (string->char-set "a")))
         (regexp-matches? (char-set->sre (string->char-set "az")) "z")
         (char-set? (sre-named-char-set 'alpha #t))
         (char-set? (sre-word-char-set #f))
         (regexp-matches? (regexp (char-set->sre (string->char-set "abc"))) "b")
         (regexp-matches? (rx "ab" (+ digit)) "ab42")
         ;; rx preserves unquote and unquote-splicing
         (regexp-matches? (rx ,prefix (+ digit)) "ab42")
         (regexp-matches? (rx ,@parts "z") "xyz")
         (s115:regexp-matches? (s115:rx "hi" space "there") "hi there"))))

(test-assert "matching-submatches-and-options"
  (let ((m (regexp-search '(: ($ word) (+ (or space punct)) (-> rhs word)) "cats & dogs"))
        (m-dup (regexp-matches '(or (-> x "a") (-> x "b")) "b")))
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
         ;; Duplicate named captures resolve to the matched capture
         (equal? "b" (regexp-match-submatch m-dup 'x))
         (regexp-matches? '(: (or (-> x "a") (-> x "b")) "-" (backref x)) "b-b")
         (not (regexp-matches? '(: (or (-> x "a") (-> x "b")) "-" (backref x)) "b-a"))
         (regexp-matches? '(w/nocase "needle") "nEEdle")
         (not (regexp-matches? '(w/nocase (~ ("Aab"))) "B"))
         ;; Terminal-only case folding: difference does not re-fold
         (regexp-matches? '(w/nocase (- #\a (w/case #\a))) "A")
         (not (regexp-matches? '(w/nocase (- #\a (w/case #\a))) "a"))
         ;; ASCII mode universe and ASCII-only case folding
         (regexp-matches? '(w/ascii bos (* alpha) eos) "English")
         (not (regexp-matches? '(w/ascii bos (* alpha) eos) "Ελληνική"))
         (not (regexp-matches? '(w/ascii any) "中"))
         (not (regexp-matches? '(w/ascii (~ #\a)) "中"))
         (not (regexp-matches? '(w/ascii (and)) "中"))
         (regexp-matches? '(w/ascii (w/nocase "Σ")) "Σ")
         (not (regexp-matches? '(w/ascii (w/nocase "Σ")) "σ"))
         ;; ASCII mode grapheme / bog / eog
         (not (regexp-matches? '(w/ascii grapheme) "\r\n"))
         (regexp-matches? '(w/ascii grapheme) "a")
         (regexp-matches? '(w/ascii (: "a" bog "b" eog)) "ab")
         ;; Cross-operand range parsing and 1-char string in cset
         (regexp-matches? '(/ "A" #\Z) "M")
         (regexp-matches? '(and "a" #\a) "a")
         ;; word+ unions all operands before intersecting with word chars
         (regexp-matches? '(word+ ("a") ("b")) "ab")
         ;; nonl excludes both CR and LF
         (not (regexp-matches? 'nonl "\r"))
         (not (regexp-matches? 'nonl "\n"))
         ;; bol / eol handle CR, LF, and CRLF without splitting CRLF
         (equal? '("a" "b") (regexp-extract '(: bol (+ alpha) eol) "a\r\nb"))
         (equal? '("a" "b") (regexp-extract '(: bol (+ alpha) eol) "a\rb"))
         (not (regexp-search '(: "\r" bol "\n") "a\r\nb"))
         (not (regexp-search '(: "\r" eol "\n") "a\r\nb"))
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
       (not (regexp-search '(: (neg-look-behind "foo") "bar") "foobar"))
       (equal? "bar"
               (regexp-match-submatch (regexp-search '(: (neg-look-behind "baz") "bar") "foobar") 0))))

(test-assert "fold-extract-split-partition-replace"
  (let ((finish-m 'unset))
    (regexp-fold "" (lambda (i m s acc) (+ acc 1)) 0 "a"
                 (lambda (i m s acc) (set! finish-m m) acc))
    (and (not finish-m)
         (equal? '("192" "168" "0" "1")
                 (regexp-extract '(+ numeric) "192.168.0.1"))
         (equal? '("a" "" "b" "")
                 (regexp-split '(",;") "a,,b,"))
         (equal? '("a")
                 (regexp-split "" "a"))
         (equal? '("abc" "def" "ghi" "")
                 (regexp-split '(* digit) "abc123def456ghi789"))
         (equal? '("" " " "fee" " " "fi" "  " "fo" "\t" "fum" "\n")
                 (regexp-partition '(+ space) " fee fi  fo\tfum\n"))
         (equal? '("")
                 (regexp-partition '(+ space) ""))
         (equal? "one_two three"
                 (regexp-replace '(+ space) "one two three" "_"))
         (equal? "one two_three"
                 (regexp-replace '(+ space) "one two three" "_" 0 #f 1))
         ;; Bounded replace/replace-all return only the [start, end) slice
         (equal? "X"
                 (regexp-replace "b" "abc" "X" 1 2))
         (equal? "b"
                 (regexp-replace "z" "abc" "X" 1 2))
         (equal? "X"
                 (regexp-replace-all "b" "abc" "X" 1 2))
         (equal? "b"
                 (regexp-replace-all "z" "abc" "X" 1 2))
         (equal? "one_two_three"
                 (regexp-replace-all '(+ space) "one two three" "_" 0 #f))
         (equal? "dogs & cats"
                 (regexp-replace '(: ($ word) " & " ($ word))
                                 "cats & dogs"
                                 '(2 " & " 1)))
         (= 3 (regexp-fold 'word (lambda (i m s acc) (+ acc 1)) 0 "one two three")))))

(test-assert "srfi-115-feature-flags"
  (and (memq 'regexp-look-around (features))
       (memq 'regexp-backrefs (features))
       (memq 'regexp-non-greedy (features))
       (cond-expand (regexp-look-around #t) (else #f))
       (cond-expand (regexp-backrefs #t) (else #f))
       (cond-expand (regexp-non-greedy #t) (else #f))))


(test-assert "regexp-empty-and-zero-width-edge-cases"
  (and (regexp-matches? "" "")
       (regexp-matches? '(* any) "")
       (regexp-matches? '(: bos eos) "")
       (not (regexp-matches? '(+ any) ""))
       (equal? (regexp-split "," "") '(""))
       (equal? (regexp-split "," "a,,b") '("a" "" "b"))
       (equal? (regexp-extract '(+ numeric) "no-digits") '())))

(test-assert "regexp-named-submatch-nocase-and-invalid-sre"
  (let* ((re (regexp '(w/nocase (: (-> key (+ alpha)) "=" (-> val (+ numeric))))))
         (m (regexp-matches re "FoO=42")))
    (and (regexp-match? m)
         (string=? (regexp-match-submatch m 'key) "FoO")
         (string=? (regexp-match-submatch m 'val) "42")
         (not (valid-sre? '(unknown-sre-op 123)))
         (valid-sre? re))))

(test-end "npl-regexp")
(finish-tests "npl-regexp")
