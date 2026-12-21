(define doc-style
  (string-append
    ":root{color-scheme:light dark}body{font:1rem/1.6 system-ui,sans-serif;"
    "max-width:84rem;margin:2.5rem auto;padding:0 1.25rem}"
    "main,section,nav{min-width:0}pre{overflow:auto;padding:.75rem;"
    "border:1px solid GrayText;border-radius:.35rem}code{overflow-wrap:anywhere}"
    "pre code{overflow-wrap:normal}.meta{font-size:.875rem}"
    "article{border-top:1px solid GrayText;padding:0 0 .75rem}"
    ".definition{margin:.75rem 0}.definition pre{max-height:30rem}"
    "a{color:LinkText}summary{cursor:pointer}h1,h2,h3{line-height:1.2}"
    ".site-nav{display:flex;gap:1rem;flex-wrap:wrap;margin-bottom:1.5rem}"
    ".library-layout{display:grid;grid-template-columns:minmax(12rem,17rem) minmax(0,1fr);gap:2rem}"
    ".symbol-nav{position:sticky;top:1rem;align-self:start;padding:0 1rem 0 0;"
    "border-inline-end:1px solid GrayText}.symbol-nav ul{list-style:none;padding:0;"
    "margin:.5rem 0;max-height:calc(100vh - 10rem);overflow:auto}"
    ".symbol-nav li{padding:.15rem .25rem}.symbol-nav h2{font-size:1.1rem;margin:0 0 .75rem}"
    "input[type=search]{box-sizing:border-box;width:min(100%,26rem);font:inherit;"
    "padding:.35rem .55rem;margin:.25rem 0 .5rem}.filter-status{margin:0;font-size:.875rem}"
    "table{border-collapse:collapse;width:100%;margin-top:1rem}th,td{text-align:start;"
    "border-bottom:1px solid GrayText;padding:.4rem .6rem;vertical-align:top}"
    "@media(max-width:44rem){body{margin:1rem auto}.library-layout{display:block}"
    ".symbol-nav{position:static;border:0;padding:0}.symbol-nav ul{max-height:12rem}}"))

;; Only this constant script is executable. Authored content becomes text nodes;
;; filtering uses textContent and the hidden property, never HTML insertion.
(define doc-filter-script
  (string-append
    "'use strict';\n"
    "for (const input of document.querySelectorAll('[data-doc-filter]')) {\n"
    "  const list = document.getElementById(input.getAttribute('aria-controls'));\n"
    "  const rows = Array.from(list.querySelectorAll('[data-symbol-row]'));\n"
    "  const labels = rows.map(row => row.textContent.toLowerCase());\n"
    "  const status = document.getElementById(input.getAttribute('aria-describedby'));\n"
    "  input.addEventListener('input', () => {\n"
    "    const words = input.value.trim().toLowerCase().split(/\\s+/).filter(Boolean);\n"
    "    let shown = 0;\n"
    "    rows.forEach((row, i) => {\n"
    "      row.hidden = !words.every(word => labels[i].includes(word));\n"
    "      if (!row.hidden) shown++;\n"
    "    });\n"
    "    status.textContent = shown === 0 ? 'No matching symbols.' : shown === 1 ? '1 match' : shown + ' matches';\n"
    "  });\n"
    "  input.disabled = false;\n"
    "}\n"))

(define (doc-export-names library)
  (doc-unique (map car (vector-ref library 5)) eq?))

(define (doc-symbol<? left right)
  (string<? (symbol->string left) (symbol->string right)))

(define (doc-symbol-index libraries)
  (let ((index (make-hash-table eq?)))
    (for-each
      (lambda (library)
        (for-each (lambda (name)
                    (hash-table-set! index name
                      (cons library (hash-table-ref/default index name '()))))
                  (doc-export-names library)))
      libraries)
    index))

(define (doc-symbol-href library name)
  (string-append (doc-page (vector-ref library 0)) "#" (doc-anchor name)))

(define (doc-reference-resolver library pages symbols)
  (lambda (text)
    (let* ((name (string->symbol text))
           (candidates (hash-table-ref/default symbols name '()))
           (separator (string-contains text "#")))
      (cond
        ((memq library candidates) (cons text (string-append "#" (doc-anchor name))))
        ((and (pair? candidates) (null? (cdr candidates)))
         (cons text (doc-symbol-href (car candidates) name)))
        (separator
         (let* ((key (substring text 0 separator))
                (label (substring text (+ 1 separator) (string-length text)))
                (target (hash-table-ref/default pages key #f))
                (name (string->symbol label)))
           (and target (memq target (hash-table-ref/default symbols name '()))
                (cons label (doc-symbol-href target name)))))
        (else #f)))))

(define (doc-nav)
  '(nav (@ (class "site-nav") (aria-label "API navigation"))
     (a (@ (href "index.html")) "Library index")
     (a (@ (href "glossary.html")) "Symbol glossary")))

(define (doc-search controls label)
  `((label (@ (for "api-filter")) ,label)
    (div (input (@ (id "api-filter") (type "search") (autocomplete "off")
                   (aria-controls ,controls) (aria-describedby "api-filter-status")
                   (data-doc-filter "") (disabled "disabled"))))
    (p (@ (class "filter-status") (id "api-filter-status") (role "status")) "")))

(define (doc-sidebar names)
  `(nav (@ (class "symbol-nav") (aria-label "Library symbols"))
     (h2 "Library symbols")
     ,@(doc-search "api-symbol-list" "Filter symbols")
     (ul (@ (id "api-symbol-list"))
       ,@(map (lambda (name)
                `(li (@ (data-symbol-row ""))
                   (a (@ (href ,(string-append "#" (doc-anchor name))))
                      (code ,(symbol->string name)))))
              (list-sort doc-symbol<? names))
       "")))

(define (doc-glossary symbols)
  `((h1 "Symbol glossary")
    (p "All exported symbols, sorted by symbol and then by library. Search by either.")
    ,@(doc-search "api-glossary-rows" "Find a symbol or library")
    (table
      (thead (tr (th (@ (scope "col")) "Symbol") (th (@ (scope "col")) "Library")))
      (tbody (@ (id "api-glossary-rows"))
        ,@(append-map
           (lambda (name)
             (map (lambda (lib)
                    `(tr (@ (data-symbol-row ""))
                       (td (a (@ (href ,(doc-symbol-href lib name))) (code ,(symbol->string name))))
                       (td (a (@ (href ,(doc-page (vector-ref lib 0))))
                              (code ,(doc-as-written (vector-ref lib 1)))))))
                  (reverse (hash-table-ref/default symbols name '()))))
           (list-sort doc-symbol<? (hash-table-keys symbols)))
        ""))))
