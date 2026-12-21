(define (doc-escape text)
  (let ((out (open-output-string)))
    (string-for-each
      (lambda (ch)
        (display (case ch
                   ((#\&) "&amp;") ((#\<) "&lt;") ((#\>) "&gt;")
                   ((#\") "&quot;") ((#\') "&#39;") (else ch))
                 out))
      text)
    (get-output-string out)))

(define (doc-id text)
  (let ((out (open-output-string)))
    (for-each
      (lambda (ch)
        (if (or (char<=? #\a ch #\z) (char<=? #\0 ch #\9) (eqv? ch #\-))
            (write-char ch out)
            (display (string-append "_" (number->string (char->integer ch) 16) "_") out)))
      (string->list text))
    (get-output-string out)))

(define (doc-page key) (string-append "library-" (doc-id key) ".html"))
(define (doc-anchor name) (string-append "symbol-" (doc-id (symbol->string name))))

(define (doc-brace-end text start)
  (let loop ((i start) (depth 1))
    (and (< i (string-length text))
         (case (string-ref text i)
           ((#\{) (loop (+ i 1) (+ depth 1)))
           ((#\}) (if (= depth 1) i (loop (+ i 1) (- depth 1))))
           (else (loop (+ i 1) depth))))))

(define (doc-directive text commands)
  (let ((command (find (lambda (tag) (string-prefix? (string-append "\\" tag "{") text)) commands)))
    (and command
         (let* ((start (+ 2 (string-length command))) (end (doc-brace-end text start)))
           (and end (list command (substring text start end) (+ 1 end)))))))

(define (doc-annotation lines commands)
  (filter-map (lambda (line)
                (let* ((text (string-trim-both line)) (tag (doc-directive text commands)))
                  (and tag (= (caddr tag) (string-length text)) (cadr tag))))
              lines))

(define (doc-inline text)
  (let loop ((start 0) (out '()))
    (if (= start (string-length text)) (apply string-append (reverse out))
        (let ((tag (and (eqv? (string-ref text start) #\\)
                        (doc-directive (substring text start (string-length text))
                                       '("scheme" "code" "var" "emph")))))
          (if tag
              (let ((element (cond ((string=? (car tag) "var") "var")
                                   ((string=? (car tag) "emph") "em")
                                   (else "code"))))
                (loop (+ start (caddr tag))
                      (cons (string-append "<" element ">" (doc-escape (cadr tag))
                                           "</" element ">") out)))
              (loop (+ 1 start)
                    (cons (doc-escape (string (string-ref text start))) out)))))))

(define (doc-render-comments lines out)
  (define (paragraph lines)
    (when (pair? lines)
      (display (string-append "<p>" (doc-inline (string-join (reverse lines) " ")) "</p>\n") out)))
  (let loop ((rest lines) (pending '()))
    (if (null? rest) (paragraph pending)
        (let* ((line (car rest)) (text (string-trim-both line))
               (tag (doc-directive text '("signature" "procedure" "macro" "type"))))
          (cond
            ((and tag (= (caddr tag) (string-length text))) (loop (cdr rest) pending))
            ((string=? text "")
             (paragraph pending)
             (loop (cdr rest) '()))
            ((or (string-prefix? "\\schemeblock{" text) (string-prefix? "\\example{" text))
             (let* ((all (string-join rest "\n"))
                    (start (+ 1 (or (string-contains all "{") 0)))
                    (end (doc-brace-end all start)))
               (if end
                   (let ((tail (substring all (+ 1 end) (string-length all))))
                     (paragraph pending)
                     (display (string-append "<pre><code>"
                                             (doc-escape (substring all start end))
                                             "</code></pre>\n") out)
                     (loop (doc-split-lines tail) '()))
                   (loop (cdr rest) (cons line pending)))))
            (else (loop (cdr rest) (cons line pending))))))))

(define (doc-split-lines text)
  (let loop ((i 0) (start 0) (out '()))
    (cond ((= i (string-length text)) (reverse (cons (substring text start i) out)))
          ((eqv? (string-ref text i) #\newline)
           (loop (+ 1 i) (+ 1 i) (cons (substring text start i) out)))
          (else (loop (+ 1 i) start out)))))

(define (doc-display out . parts)
  (for-each (lambda (part) (display part out)) parts))

(define (doc-stage parent)
  (let ((prefix (string-append ".npl-doc-" (number->string (current-jiffy)) "-")))
    (let loop ((i 0))
      (let ((candidate (path-join parent (string-append prefix (number->string i)))))
        (if (guard (condition
                     ((and (< i 64) (fs-exists? candidate)) #f))
              (fs-make-directory candidate)
              #t)
            candidate
            (loop (+ i 1)))))))

(define (doc-emit-page path title write-body)
  ;; Write through a sibling temporary file and never write through an
  ;; existing symlink at the final destination.
  (let ((temp (doc-stage (path-dirname path))))
    (dynamic-wind
      (lambda () #f)
      (lambda ()
        (let ((next (path-join temp "page")))
          (call-with-output-file next
            (lambda (out)
              (doc-display out "<!doctype html>\n<html lang=\"en\"><head><meta charset=\"utf-8\">"
                "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\"><title>"
                (doc-escape title) "</title>\n<style>"
                ":root{color-scheme:light dark}body{font:1rem/1.6 system-ui,sans-serif;"
                "max-width:70rem;margin:2.5rem auto;padding:0 1.25rem}"
                "pre{overflow:auto;padding:.75rem;border:1px solid GrayText;border-radius:.35rem}"
                "code{overflow-wrap:anywhere}pre code{overflow-wrap:normal}"
                ".meta{font-size:.875rem}article{border-top:1px solid GrayText;padding:0 0 .75rem}"
                ".definition{margin:.75rem 0}.definition pre{max-height:30rem}"
                "a{color:LinkText}summary{cursor:pointer}h1,h2,h3{line-height:1.2}"
                "</style></head><body><main>\n")
              (write-body out)
              (display "</main></body></html>\n" out)))
          (fs-rename next path)))
      (lambda () (delete-directory* temp)))))

(define (doc-binding-comment? item)
  (let ((form (vector-ref item 0)))
    (and (pair? (vector-ref item 3))
         (or (memq (car form) '(define define*))
             (and (eq? (car form) 'export) (= (length form) 2))))))

(define (doc-binding-comment-name item)
  (let* ((form (vector-ref item 0)) (target (cadr form)))
    (cond ((symbol? target) target)
          ((eq? (car form) 'export) (caddr target))
          (else (car target)))))

(define (doc-row-comment-source sources)
  (find doc-binding-comment? (reverse sources)))

(define (doc-row-comments binding sources)
  (let* ((item (vector-ref binding 4))
         (owner (if item (vector-ref item 3) '()))
         (local (doc-row-comment-source sources)))
    (if local (vector-ref local 3) owner)))

(define (doc-conditions sources)
  (doc-unique (append-map (lambda (source) (vector-ref source 4)) sources) equal?))

(define (doc-row-same? left right)
  (define (same-binding? a b)
    (and (eq? (vector-ref a 0) (vector-ref b 0))
         (equal? (vector-ref a 1) (vector-ref b 1))
         (eq? (vector-ref a 4) (vector-ref b 4))
         (equal? (vector-ref a 5) (vector-ref b 5))))
  (and (same-binding? (car left) (car right))
       (equal? (doc-conditions (cdr left)) (doc-conditions (cdr right)))
       (equal? (doc-row-comments (car left) (cdr left))
               (doc-row-comments (car right) (cdr right)))))

(define (doc-export-rows context library name)
  (doc-unique
    (append-map (lambda (entry)
                  (if (eq? name (car entry))
                      (map (lambda (row) (append row (list (caddr entry))))
                           (doc-resolve context library (cadr entry) '()))
                      '()))
                (vector-ref library 5))
    doc-row-same?))

(define (doc-group label rows)
  ;; Only group when all alternatives agree about the record and origin.
  (and (pair? rows)
       (let* ((binding (caar rows)) (record (vector-ref binding 3))
              (origin (vector-ref binding 5))
              (record-key (and record (cons origin record))))
         (if (and record-key
                  (not (find (lambda (row)
                               (or (not (eq? record (vector-ref (car row) 3)))
                                   (not (equal? origin (vector-ref (car row) 5)))))
                             rows)))
             (cons "Records" record-key)
             (cons label #f)))))

(define (doc-category rows)
  (if (null? rows) "Unresolved exports"
      (let ((kinds (doc-unique (map (lambda (row) (vector-ref (car row) 1)) rows) equal?)))
        (cond ((pair? (cdr kinds)) "Alternative definitions")
              ((member (car kinds) '("Procedure" "Stream procedure")) "Procedures")
              ((member (car kinds) '("Syntax" "Core syntax")) "Syntax")
              ((member (car kinds) '("C primitive" "C function" "C struct descriptor"
                                     "Runtime primitive"))
               "Native bindings")
              (else "Values and other bindings")))))

(define (doc-print-origin out binding sources key pages)
  (let* ((origin (vector-ref binding 5)) (item (vector-ref binding 4))
         (library (hash-table-ref/default pages origin #f))
         (public (and library (find (lambda (export) (eq? (cadr export) (vector-ref binding 0)))
                                    (vector-ref library 5)))))
    (when (not (equal? origin key))
      (doc-display out " · Defined in ")
      (when library
        (doc-display out "<a href=\"" (doc-page origin)
                     (if public (string-append "#" (doc-anchor (car public))) "") "\">"))
      (doc-display out "<code>" (doc-escape (if library (doc-as-written (vector-ref library 1))
                                               (if (string-prefix? "(" origin) origin
                                                   (string-append "("
                                                      (list->string
                                                        (map (lambda (c) (if (eqv? c #\/) #\space c))
                                                             (string->list origin)))
                                                      ")")))) "</code>")
      (when library (display "</a>" out)))
    (when item
      (doc-display out " · <code>" (doc-escape (vector-ref item 1))
        (if (vector-ref item 2) (string-append ":" (number->string (vector-ref item 2))) "")
        "</code>"))
    (let ((requirements (doc-conditions (if item (cons item sources) sources))))
      (when (pair? requirements)
        (doc-display out " · Conditional clause: <code>" (doc-escape (doc-as-written requirements))
                     "</code>")))))

(define (doc-source-items rows)
  (doc-unique
    (filter (lambda (item)
              (and item (vector-ref item 5)
                   (not (memq (car (vector-ref item 0)) '(import export)))))
            (append-map (lambda (row) (cons (vector-ref (car row) 4) (cdr row))) rows))
    (lambda (a b)
      (and (equal? (vector-ref a 1) (vector-ref b 1))
           (equal? (vector-ref a 2) (vector-ref b 2))
           (string=? (vector-ref a 5) (vector-ref b 5))))))

(define (doc-print-source out items)
  (when (pair? items)
    (display "<details class=\"definition\"><summary>Definition source</summary>\n" out)
    (for-each
      (lambda (item)
        (doc-display out "<p class=\"meta\"><code>" (doc-escape (vector-ref item 1))
                     (if (vector-ref item 2) (string-append ":" (number->string (vector-ref item 2))) "")
                     "</code></p>\n<pre><code class=\"language-scheme\">"
                     (doc-escape (vector-ref item 5)) "</code></pre>\n"))
      items)
    (display "</details>\n" out)))

(define (doc-print-export out key name rows entries pages grouped-sources)
  (doc-display out "<article><h3 id=\"" (doc-anchor name) "\"><code>"
               (doc-escape (doc-as-written name)) "</code></h3>\n")
  (let ((renames (doc-unique (filter-map (lambda (e) (and (eq? (car e) name)
                                                       (not (eq? (cadr e) name))
                                                       (cadr e))) entries) eq?)))
    (when (pair? renames)
      (doc-display out "<p class=\"meta\">Exported from <code>"
                   (doc-escape (string-join (map doc-as-written renames) ", "))
                   "</code></p>\n")))
  (if (null? rows)
      (for-each
        (lambda (entry)
          (when (eq? (car entry) name)
            (let* ((item (caddr entry))
                   (comments (if (doc-binding-comment? item) (vector-ref item 3) '()))
                   (explicit (doc-annotation comments '("signature" "procedure" "macro")))
                   (types (doc-annotation comments '("type")))
                   (conditions (vector-ref item 4)))
              (if (null? explicit)
                  (display "<p>Export declared; definition and signature not resolved from available source.</p>\n" out)
                  (display "<p>Export declared; signature supplied by documentation.</p>\n" out))
              (when (pair? conditions)
                (doc-display out "<p class=\"meta\">Conditional clause: <code>"
                             (doc-escape (doc-as-written conditions)) "</code></p>\n"))
              (doc-print-signatures out explicit types)
              (doc-render-comments comments out))))
        entries)
      (for-each
        (lambda (row)
          (let* ((binding (car row)) (sources (cdr row))
                 (comments (doc-row-comments binding sources))
                 (explicit (doc-annotation comments '("signature" "procedure" "macro")))
                 (same-name? (eq? (vector-ref binding 0) name))
                 (local-comments (doc-row-comment-source sources))
                 (public-annotation?
                   (if local-comments
                       (eq? name (doc-binding-comment-name local-comments))
                       (and same-name? (not (vector-ref binding 3)))))
                 (record? (vector-ref binding 3))
                 (signatures (if (and (pair? explicit) public-annotation?)
                                 explicit ((vector-ref binding 2) name)))
                 (types (if (or local-comments (not record?)) (doc-annotation comments '("type")) '())))
            (doc-display out "<p class=\"meta\">" (vector-ref binding 1))
            (when (find (lambda (item)
                          (memq (car (vector-ref item 0)) '(define define*)))
                        sources)
              (doc-display out " · Alias of <code>"
                           (doc-escape (doc-as-written (vector-ref binding 0))) "</code>"))
            (doc-print-origin out binding sources key pages)
            (display "</p>\n" out)
            (when (and (null? signatures) (not (string=? (vector-ref binding 1) "Record type")))
              (display "<p>Signature not available in source.</p>\n" out))
            (doc-print-signatures out signatures types)
            (doc-render-comments comments out)))
        rows))
  (doc-print-source out
    (filter (lambda (item) (not (memq item grouped-sources))) (doc-source-items rows)))
  (display "</article>\n" out))

(define (doc-print-signatures out signatures types)
  (for-each (lambda (signature)
              (doc-display out "<pre><code>" (doc-escape signature) "</code></pre>\n"))
            signatures)
  (for-each (lambda (type)
              (doc-display out "<p>Type: <code>" (doc-escape type) "</code></p>\n"))
            types))

(define (doc-print-library output context library pages)
  (let* ((key (vector-ref library 0)) (title (doc-as-written (vector-ref library 1)))
         (entries (vector-ref library 5))
         (names (doc-unique (map car entries) eq?))
         (groups (make-hash-table equal?))
         (group-order '()))
    (for-each
      (lambda (name)
        (let* ((rows (doc-export-rows context library name))
               (category (doc-category rows))
               (group (or (doc-group category rows) (cons category #f)))
               (old (hash-table-ref/default groups group '())))
          (when (null? old) (set! group-order (cons group group-order)))
          (hash-table-set! groups group (cons (cons name rows) old))))
      names)
    (doc-emit-page (path-join output (doc-page key)) title
      (lambda (out)
        (doc-display out "<nav><a href=\"index.html\">Library index</a></nav><h1><code>"
                     (doc-escape title) "</code></h1><p class=\"meta\"><code>"
                     (doc-escape (vector-ref library 2)) "</code> · " (length names) " exports</p>\n")
        (doc-render-comments (vector-ref library 3) out)
        (when (pair? names)
          (display "<details><summary>All exported names</summary><ul>\n" out)
          (for-each (lambda (name)
                      (doc-display out "<li><a href=\"#" (doc-anchor name) "\"><code>"
                                   (doc-escape (doc-as-written name)) "</code></a></li>\n"))
                    names)
          (display "</ul></details>\n" out))
        (for-each
          (lambda (group)
            (doc-display out "<h2>"
              (if (cdr group)
                  (string-append "Record <code>" (doc-escape (doc-as-written (cddr group))) "</code>")
                  (car group))
              "</h2>\n")
            (let* ((exports (reverse (hash-table-ref/default groups group '())))
                   (record-sources
                     (if (cdr group)
                         (filter (lambda (item) (eq? (car (vector-ref item 0)) 'define-record-type))
                                 (doc-source-items (append-map cdr exports)))
                         '())))
              (for-each (lambda (export)
                          (doc-print-export out key (car export) (cdr export) entries pages record-sources))
                        exports)
              (doc-print-source out record-sources)))
          (reverse group-order))))))

;;> \procedure{(generate-api-docs output title source-roots library-sources lookup-roots)}
;;> Write \scheme{index.html} and one HTML page per file in \var{library-sources}
;;> to \var{output}, an existing or new directory. Give the index a string
;;> \var{title}. Paths are strings; each of the last three arguments is a list.
;;>
;;> \var{source-roots} encloses the input libraries and their includes.
;;> \var{lookup-roots} contains optional library trees laid out by library
;;> name, used to resolve imports without giving those libraries their own
;;> pages. Definition blocks quote the original source. Source libraries
;;> are read, never expanded or run.
;;>
;;> Return the exact integer count of library pages. Raise an error on
;;> unreadable or malformed input, missing includes, or duplicate library names.
(define (generate-api-docs output title source-roots library-sources lookup-roots)
  (let* ((lookup-roots (map fs-realpath lookup-roots))
         (roots (doc-unique (append (map fs-realpath source-roots) lookup-roots) string=?))
         (pages (make-hash-table string=?))
         (loaded (make-hash-table string=?))
         (local (make-hash-table eq?))
         (all (list-sort (lambda (a b) (string<? (vector-ref a 0) (vector-ref b 0)))
                         (map (lambda (path)
                                (let ((physical (fs-realpath path)))
                                  (unless (doc-path-under? physical roots)
                                    (error "npl doc: source leaves the source roots" path))
                                  (doc-load-library physical roots)))
                              library-sources))))
    (define (lookup key importer)
      (let ((known (hash-table-ref/default loaded key 'missing)))
        (if (not (eq? known 'missing)) known
            (let* ((candidate (find (lambda (path) (fs-file? path))
                                    (map (lambda (root) (path-join root (string-append key ".sld")))
                                         lookup-roots)))
                   (physical (and candidate (fs-realpath candidate)))
                   (parsed (and physical (doc-path-under? physical lookup-roots)
                                (doc-load-library physical roots)))
                   (answer (and parsed (string=? key (vector-ref parsed 0)) parsed)))
              (hash-table-set! loaded key answer)
              answer))))
    (define (local-bindings library)
      (or (hash-table-ref/default local library #f)
          (let ((index (doc-local-index library)))
            (hash-table-set! local library index)
            index)))
    (for-each
      (lambda (library)
        (let ((key (vector-ref library 0)))
          (when (hash-table-ref/default pages key #f)
            (error "npl doc: duplicate library" key))
          (hash-table-set! pages key library)
          (hash-table-set! loaded key library)))
      all)
    (make-directory* output)
    (let ((context (vector lookup local-bindings)))
      (for-each (lambda (lib) (doc-print-library output context lib pages)) all))
    (doc-emit-page (path-join output "index.html") title
      (lambda (out)
        (doc-display out "<h1>" (doc-escape title) "</h1><p>" (length all)
          " libraries. This reference is generated from source; missing types are not inferred. "
          "Conditional declarations are shown across branches, not filtered for the build host.</p>\n<ul>\n")
        (for-each
          (lambda (library)
            (doc-display out "<li><a href=\"" (doc-page (vector-ref library 0)) "\"><code>"
              (doc-escape (doc-as-written (vector-ref library 1))) "</code></a> · "
              (length (doc-unique (map car (vector-ref library 5)) eq?)) " exports</li>\n"))
          all)
        (display "</ul>\n" out)))
    (length all)))
