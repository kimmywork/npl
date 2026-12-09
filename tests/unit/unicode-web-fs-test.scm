;; Emoji and CJKV (Chinese/Japanese/Korean/Vietnamese + CJK Extension B U+20000)
;; tests for (npl fs), (npl uri), (npl json), and (npl sxml)/(npl xml).
(import (scheme base)
        (npl test)
        (npl fs)
        (npl uri)
        (npl json)
        (npl xml))

(test-begin "unicode-web-fs")

(define emoji-cjkv "🚀🔥中文日本語한국어Tiếng Việt𠀀")

;; 1. (npl fs) — Emoji & CJKV directory names, file names, contents, listdir, copy, rename
(test-assert "fs-emoji-cjkv-paths-and-content"
  (let* ((cwd (fs-current-directory))
         (root (path-join cwd ".tmp-unicode-🚀-中文"))
         (sub (path-join root "日本語-한국어-Việt"))
         (fname "笔记-🚀-𠀀.txt")
         (fpath (path-join sub fname))
         (copied (path-join sub "副本-🔥.txt"))
         (renamed (path-join sub "重命名-🎉.txt")))
    (when (fs-exists? root) (delete-directory* root))
    (dynamic-wind
      (lambda () (values))
      (lambda ()
        (make-directory* sub)
        (write-file-string fpath emoji-cjkv)
        (copy-file fpath copied)
        (fs-rename copied renamed)
        (let ((entries (fs-list-directory sub))
              (st (fs-stat fpath)))
          (and (fs-stat? st)
               (eq? (fs-stat-type st) 'file)
               (> (fs-stat-size st) 20)
               (string=? (path-basename fpath) fname)
               (string=? (path-extension fpath) "txt")
               (string=? (read-file-string fpath) emoji-cjkv)
               (string=? (read-file-string renamed) emoji-cjkv)
               (= (length entries) 2)
               (if (member fname entries) #t #f)
               (if (member "重命名-🎉.txt" entries) #t #f))))
      (lambda ()
        (when (fs-exists? root) (delete-directory* root))))))

;; 2. (npl uri) — Emoji & CJKV percent-encoding, query alists, and URI roundtrips
(test-equal "uri-emoji-cjkv-roundtrip"
  (list emoji-cjkv
        (list (cons "lang" "中文日本語한국어Tiếng Việt")
              (cons "icon" "🚀🔥𠀀"))
        "https://example.com/%E4%B8%AD%E6%96%87/%F0%9F%9A%80")
  (let* ((enc (uri-encode emoji-cjkv))
         (dec (uri-decode enc))
         (q (alist->uri-query '(("lang" . "中文日本語한국어Tiếng Việt")
                                ("icon" . "🚀🔥𠀀"))))
         (al (uri-query->alist q))
         (resolved (uri->string
                     (uri-resolve "https://example.com/a/b"
                                  (string-append "/" (uri-encode "中文")
                                                 "/" (uri-encode "🚀"))))))
    (list dec al resolved)))

;; 3. (npl json) — Direct UTF-8 Emoji/CJKV/Ext-B + UTF-16 surrogate pair escapes
(test-equal "json-emoji-cjkv-and-surrogates"
  (list emoji-cjkv
        "🚀𠀀中"
        (list (cons "标签🚀" "日本語한국어Tiếng Việt𠀀")))
  (let* ((rt (string->json (json->string emoji-cjkv)))
         (surr (string->json "\"\\uD83D\\uDE80\\uD840\\uDC00\\u4E2D\""))
         (obj (parameterize ((json-object-key-type 'string))
                (string->json
                  (json->string '(("标签🚀" . "日本語한국어Tiếng Việt𠀀")))))))
    (list rt surr obj)))

;; 4. (npl sxml) / (npl xml) — Emoji/CJKV text, attributes, CDATA, and numeric entities
(test-equal "xml-emoji-cjkv-and-numeric-refs"
  (list emoji-cjkv
        "中文🚀𠀀"
        "🚀𠀀中"
        emoji-cjkv)
  (let* ((xml-str (string-append
                    "<doc title=\"中文🚀𠀀\">"
                    "<p>" emoji-cjkv "</p>"
                    "<ref>&#x1F680;&#x20000;&#20013;</ref>"
                    "<raw><![CDATA[" emoji-cjkv "]]></raw>"
                    "</doc>"))
         (sx (xml->sxml xml-str))
         (doc (car (sxml-children sx)))
         (p-text (sxml-text (car (sxml-find-all sx 'p))))
         (ref-text (sxml-text (car (sxml-find-all sx 'ref))))
         (raw-text (sxml-text (car (sxml-find-all sx 'raw))))
         (attr-val (sxml-attr doc 'title))
         ;; Also verify sxml->string -> xml->sxml roundtrip preserves Emoji/CJKV
         (rt-sx (xml->sxml (sxml->string sx)))
         (rt-p (sxml-text (car (sxml-find-all rt-sx 'p)))))
    (if (string=? p-text rt-p)
        (list p-text attr-val ref-text raw-text)
        'roundtrip-mismatch)))

(test-end "unicode-web-fs")
(finish-tests "unicode-web-fs")
