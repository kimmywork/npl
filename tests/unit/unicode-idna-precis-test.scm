(import (scheme base)
        (npl unicode)
        (npl idna)
        (npl precis)
        (npl test))

(test-begin "npl-unicode-idna-precis")

(test-group "unicode-normalization-and-properties"
  (test-assert (string? (unicode-version)))
  ;; e + combining acute (U+0301) <-> é (U+00E9)
  (let ((nfd-e "e\x0301;")
        (nfc-e "\x00e9;"))
    (test-equal nfc-e (string-normalize nfd-e 'nfc))
    (test-equal nfd-e (string-normalize nfc-e 'nfd))
    (test-assert (string-normalized? nfc-e 'nfc))
    (test-assert (not (string-normalized? nfd-e 'nfc)))
    (test-assert (string-canonical=? nfd-e nfc-e)))
  ;; Hangul algorithmic composition/decomposition: 가 (U+AC00) <-> U+1100 U+1161
  (test-equal "\xac00;" (string-normalize "\x1100;\x1161;" 'nfc))
  (test-equal "\x1100;\x1161;" (string-normalize "\xac00;" 'nfd))
  ;; NFKC compatibility: ﬁ (U+FB01) -> "fi", fullwidth Ａ (U+FF21) -> "A"
  (test-equal "fi" (string-normalize "\xfb01;" 'nfkc))
  (test-equal "A" (string-normalize "\xff21;" 'nfkc))
  ;; General Category & Bidi Class
  (test-equal 'Lu (char-general-category #\A))
  (test-equal 'Nd (char-general-category #\5))
  (test-equal 'Mn (char-general-category #\x0301))
  (test-equal 'L (char-bidi-class #\A))
  (test-equal 'R (char-bidi-class #\x05d0))  ;; Hebrew Alef
  (test-equal 'AL (char-bidi-class #\x0627)) ;; Arabic Alef
  ;; RFC 5893 Bidi Rule
  (test-assert (string-bidi-safe? "hello123"))
  (test-assert (string-bidi-safe? "\x05d0;\x05d1;"))
  (test-assert (not (string-bidi-safe? "a\x05d0;")))) ;; LTR starting with L containing R

(test-group "idna-and-punycode-rfc3492"
  ;; RFC 3492 §7.1 Punycode vectors
  (test-equal "bcher-kva" (punycode-encode "b\x00fc;cher"))
  (test-equal "b\x00fc;cher" (punycode-decode "bcher-kva"))
  (test-equal "egbpdaj6bu4bxfgehfvwxn" (punycode-encode "\x0644;\x064a;\x0647;\x0645;\x0627;\x0628;\x062a;\x0643;\x0644;\x0645;\x0648;\x0634;\x0639;\x0631;\x0628;\x064a;\x061f;"))
  ;; IDNA domain->ascii / domain->unicode
  (test-equal "xn--bcher-kva.example" (domain->ascii "B\x00fc;cher.Example"))
  (test-equal "b\x00fc;cher.example" (domain->unicode "xn--bcher-kva.example"))
  (test-equal "xn--fsqu00a.xn--0zwm56d" (domain->ascii "\x4f8b;\x5b50;.\x6d4b;\x8bd5;"))
  (test-equal "\x4f8b;\x5b50;.\x6d4b;\x8bd5;" (domain->unicode "xn--fsqu00a.xn--0zwm56d"))
  ;; Ideographic full stop separator U+3002
  (test-equal "example.com" (domain->ascii "example\x3002;com"))
  ;; Rejections: empty label, leading/trailing hyphen, bad '--' at 3-4, >63 octet label
  (test-assert (not (idna-valid? "")))
  (test-assert (not (idna-valid? "a..b")))
  (test-assert (not (idna-valid? "-bad.example")))
  (test-assert (not (idna-valid? "bad-.example")))
  (test-assert (not (idna-valid? "ab--cd.example")))
  (test-assert (not (idna-valid? (string-append (make-string 64 #\a) ".com")))))

(test-group "precis-rfc8264-8265-7622"
  ;; RFC 7622 §3.3 JID localpart (UsernameCaseMapped)
  (test-equal "juliet" (precis-enforce 'username "Juliet"))
  (test-equal "juliet" (precis-enforce 'username "\xff2a;uliet")) ;; fullwidth J -> j
  (test-assert (not (precis-valid? 'username "juliet capulet"))) ;; spaces disallowed in IdentifierClass
  (test-assert (not (precis-valid? 'username "")))
  ;; RFC 7622 §3.4 JID resourcepart (OpaqueString: preserves case & maps Zs to U+0020)
  (test-equal "Balcony Scene" (precis-enforce 'opaque "Balcony\x00a0;Scene"))
  (test-assert (not (precis-valid? 'opaque "bad\x0007;bell")))
  ;; Nickname (RFC 8266: collapses/trims spaces, NFKC)
  (test-equal "Foo Bar" (precis-enforce 'nickname "  Foo   Bar  "))
  ;; Structured precis-error check
  (let ((reason #f))
    (guard (e ((precis-error? e) (set! reason (precis-error-reason e))))
      (precis-enforce 'username ""))
    (test-equal 'empty reason)))


(test-group "unicode-15.1-and-uts46-nontransitional"
  (test-equal "15.1.0" (unicode-version))
  ;; UTS #46 non-transitional: deviation 'ß' (U+00DF) is preserved, NOT mapped to "ss"
  (test-equal "xn--fa-hia.de" (domain->ascii "faß.de"))
  (test-equal "faß.de" (domain->unicode "xn--fa-hia.de"))
  ;; UTS #46 fullwidth compatibility mapping: 'Ｂ' (U+FF22) -> 'b'
  (test-equal "xn--bcher-kva.example" (domain->ascii "Ｂücher.example"))
  (test-equal "bücher.example" (domain->unicode "xn--bcher-kva.example"))
  ;; UTS #46 non-transitional: deviation Greek final sigma 'ς' (U+03C2) preserved
  (test-equal "xn--mxa8a.gr" (domain->ascii "ας.gr"))
  ;; Disallowed characters rejected
  (test-assert (not (idna-valid? "bad!domain.example")))
  (test-error (domain->ascii "bad!domain.example")))


(test-group "idna-rfc5892-contextj"
  ;; Joining_Type lookup
  (test-equal 'D (char-joining-type (integer->char #x0645))) ; ARABIC LETTER MEEM
  (test-equal 'U (char-joining-type #\a))
  ;; Standalone ZWNJ / ZWJ in Latin label MUST be rejected
  (test-assert (not (idna-valid? "a\x200c;b.example")))
  (test-assert (not (idna-valid? "a\x200d;b.example")))
  (test-error (domain->ascii "a\x200c;b.example"))
  (test-error (domain->ascii "a\x200d;b.example"))
  ;; Virama (U+094D, CCC=9) + ZWJ / ZWNJ in Devanagari MUST be accepted
  (test-assert (idna-valid? "\x0915;\x094d;\x200d;\x0937;.example"))
  (test-assert (idna-valid? "\x0915;\x094d;\x200c;\x0937;.example"))
  ;; Arabic dual-joining + ZWNJ + dual-joining MUST be accepted
  (test-assert (idna-valid? "\x0645;\x06cc;\x200c;\x062e;.example"))
  ;; Regression checks: Joining_Type C, Bidi defaults, embedded NUL, IDNA/PRECIS edge cases
  (test-equal 'C (char-joining-type (integer->char #x0640)))
  (test-equal 'C (char-joining-type (integer->char #x200D)))
  (test-equal 'R (char-bidi-class (integer->char #x0590)))
  (test-equal 'R (char-bidi-class (integer->char #x05FF)))
  (test-equal "a\x0;b" (string-normalize "a\x0;b" 'nfc))
  (test-equal #f (string-uts46-map "a\x0;b"))
  ;; Leading Mc combining mark with CCC=0 rejected
  (test-assert (not (idna-valid? "\x0903;a.example")))
  ;; A-label decoding to ASCII-only or unmapped/disallowed UTS #46 rejected
  (test-assert (not (idna-valid? "xn--abc-.example")))
  (test-assert (not (idna-valid? "xn--ph7c.example")))
  ;; Bidi domain validates all labels including ASCII labels
  (test-assert (not (idna-valid? "123.\x05d0;")))
  (test-assert (idna-valid? "123.example"))
  ;; PRECIS username: lowercase without case-folding ß -> ss, width-only (reject ①)
  (test-equal "straße" (precis-enforce 'username "Straße"))
  (test-assert (not (precis-valid? 'username "\x2460;")))
  ;; PRECIS nickname: multi-pass stabilization for leading U+00A8
  (test-equal "\x0308;x" (precis-enforce 'nickname "\x00a8;x")))

;; Direct symbol coverage for (npl unicode) and (npl precis)
(test-equal 230 (char-combining-class (integer->char #x0301)))
(test-equal '(L L L) (string-bidi-class "abc"))
(test-equal #t (or (string? (string-uts46-map "EXAMPLE.COM")) (pair? (string-uts46-map "EXAMPLE.COM"))))
(test-equal "alice" (precis-prepare 'identifier "alice"))
(test-equal #t
  (guard (e ((precis-error? e)
             (and (symbol? (precis-error-reason e))
                  (string? (precis-error-message e)))))
    (precis-enforce 'identifier "")
    #f))
(test-end "npl-unicode-idna-precis")
(finish-tests "npl-unicode-idna-precis")
