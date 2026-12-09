;; Unit tests for (npl sxml) and (npl xml).
(import (scheme base)
        (npl test)
        (npl sxml))

(test-begin "npl-sxml")

(test-equal "parse-and-query-xml"
  '(#t book ((id "42") (lang "en")) "42" 2 "Hello & <world>!" 2)
  (let* ((doc "<?xml version=\"1.0\"?><!DOCTYPE book><!-- cmt --><book id=\"42\" lang='en'><title>Hello &amp; &lt;world&gt;!</title><item><![CDATA[raw & <x>]]></item><item>&#65;&#x42;</item></book>")
         (sx (xml->sxml doc))
         (book (car (sxml-children sx)))
         (items (sxml-find-all sx 'item)))
    (list (sxml-element? book)
          (sxml-tag book)
          (sxml-attrs book)
          (sxml-attr book 'id)
          (length (sxml-find-all sx 'item))
          (sxml-text (car (sxml-find-all sx 'title)))
          (length items))))

(test-equal "cdata-and-numeric-entities"
  '("raw & <x>" "AB")
  (let* ((sx (xml->sxml "<r><a><![CDATA[raw & <x>]]></a><b>&#65;&#x42;</b></r>")))
    (list (sxml-text (car (sxml-find-all sx 'a)))
          (sxml-text (car (sxml-find-all sx 'b))))))

(test-equal "sxml-serialize-roundtrip"
  "<root a=\"1&amp;2\"><child>hi &lt;3</child><empty/></root>"
  (let* ((sx '(*TOP* (root (@ (a "1&2")) (child "hi <3") (empty))))
         (s1 (sxml->string sx))
         (out (open-output-string)))
    (sxml->xml sx out)
    (if (string=? s1 (get-output-string out)) s1 "mismatch")))

(test-end "npl-sxml")
(finish-tests "npl-sxml")
