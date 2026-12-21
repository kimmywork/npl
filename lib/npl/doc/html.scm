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

(define (doc-inline text resolve)
  (define (inline-node tag)
    (let ((command (car tag)) (body (cadr tag)))
      (cond ((string=? command "var") `(var ,body))
            ((string=? command "emph") `(em ,body))
            ((member command '("ref" "scheme"))
             (let ((ref (resolve (string-trim-both body))))
               (if ref `(a (@ (href ,(cdr ref))) (code ,(car ref))) `(code ,body))))
            (else `(code ,body)))))
  (let ((end (string-length text)))
    (let loop ((i 0) (plain 0) (out '()))
      (if (= i end) (reverse (cons (substring text plain end) out))
          (let ((tag (and (eqv? (string-ref text i) #\\)
                          (doc-directive (substring text i end)
                                         '("scheme" "code" "var" "emph" "ref")))))
            (if tag
                (let ((next (+ i (caddr tag))))
                  (loop next next (cons (inline-node tag) (cons (substring text plain i) out))))
                (loop (+ i 1) plain out)))))))

(define (doc-render-comments lines resolve)
  (define (paragraph lines)
    (if (pair? lines) `((p ,@(doc-inline (string-join (reverse lines) " ") resolve))) '()))
  (let loop ((rest lines) (pending '()) (out '()))
    (if (null? rest) (append (reverse out) (paragraph pending))
        (let* ((line (car rest)) (text (string-trim-both line))
               (tag (doc-directive text '("signature" "procedure" "macro" "type" "binding" "section"))))
          (cond
            ((and tag (= (caddr tag) (string-length text))) (loop (cdr rest) pending out))
            ((string=? text "")
             (loop (cdr rest) '() (append (paragraph pending) out)))
            ((or (string-prefix? "\\schemeblock{" text) (string-prefix? "\\example{" text))
             (let* ((all (string-join rest "\n"))
                    (start (+ 1 (or (string-contains all "{") 0)))
                    (end (doc-brace-end all start)))
               (if end
                   (let ((tail (substring all (+ 1 end) (string-length all))))
                     (loop (doc-split-lines tail) '()
                       (cons `(pre (code ,(substring all start end)))
                             (append (paragraph pending) out))))
                   (loop (cdr rest) (cons line pending) out))))
            (else (loop (cdr rest) (cons line pending) out)))))))

(define (doc-split-lines text)
  (let loop ((i 0) (start 0) (out '()))
    (cond ((= i (string-length text)) (reverse (cons (substring text start i) out)))
          ((eqv? (string-ref text i) #\newline)
           (loop (+ 1 i) (+ 1 i) (cons (substring text start i) out)))
          (else (loop (+ 1 i) start out)))))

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

(define (doc-output path write-content)
  ;; Write through a sibling temporary file and never write through an
  ;; existing symlink at the final destination.
  (let ((temp (doc-stage (path-dirname path))))
    (dynamic-wind
      (lambda () #f)
      (lambda ()
        (let ((next (path-join temp "page")))
          (call-with-output-file next write-content)
          (fs-rename next path)))
      (lambda () (delete-directory* temp)))))

(define (doc-emit-page path title contents)
  (doc-output path
    (lambda (out)
      ;; HTML void elements accept the XML serializer's self-closing syntax.
      ;; Script is not void; give it an empty text child for a closing tag.
      (display "<!doctype html>\n" out)
      (sxml->xml
        `(html (@ (lang "en"))
           (head (meta (@ (charset "utf-8")))
                 (meta (@ (name "viewport") (content "width=device-width, initial-scale=1")))
                 (title ,title)
                 (link (@ (rel "stylesheet") (href "api.css")))
                 (script (@ (src "api.js") (defer "defer")) ""))
           (body ,(doc-nav) (main ,@contents)))
        out)
      (newline out))))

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

(define (doc-conditional-node requirements)
  (if (null? requirements) '()
      (list " · Conditional clause: " (list 'code (doc-as-written requirements)))))

(define (doc-origin binding sources key pages)
  (let* ((origin (vector-ref binding 5)) (item (vector-ref binding 4))
         (library (hash-table-ref/default pages origin #f))
         (public (and library (find (lambda (export) (eq? (cadr export) (vector-ref binding 0)))
                                    (vector-ref library 5)))))
    (append
      (if (equal? origin key) '()
          (list " · Defined in "
                (if library
                    (list 'a (list '@ (list 'href (if public (doc-symbol-href library (car public))
                                                     (doc-page origin))))
                          (list 'code (doc-as-written (vector-ref library 1))))
                    (list 'code origin))))
      (if item (list " · " (list 'code (doc-source-label item))) '())
      (doc-conditional-node (doc-conditions (if item (cons item sources) sources))))))

(define (doc-source-label item)
  (string-append (vector-ref item 1)
    (if (vector-ref item 2) (string-append ":" (number->string (vector-ref item 2))) "")))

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

(define (doc-source-nodes items)
  (if (null? items) '()
      (list
        (cons 'details
          (cons '(@ (class "definition"))
            (cons '(summary "Definition source")
              (append-map (lambda (item)
                            (list (list 'p '(@ (class "meta")) (list 'code (doc-source-label item)))
                                  (list 'pre (list 'code '(@ (class "language-scheme")) (vector-ref item 5)))))
                         items)))))))

(define (doc-signatures signatures types)
  (append (map (lambda (signature) (list 'pre (list 'code signature))) signatures)
          (map (lambda (type) (list 'p "Type: " (list 'code type))) types)))

(define (doc-signature-comments comments)
  (doc-annotation comments '("signature" "procedure" "macro")))

;; A documentation-only block anchors a comment on an empty (begin), which
;; is already a no-op in Scheme. It's not a binding or executable example.
(define (doc-library-notes library names)
  (let ((bindings (make-hash-table eq?)) (sections '()))
    (for-each
      (lambda (item)
        (let ((form (vector-ref item 0)) (comments (vector-ref item 3)))
          (when (equal? form '(begin))
            (let ((targets (doc-annotation comments '("binding")))
                  (headings (doc-annotation comments '("section"))))
              (when (> (+ (length targets) (length headings)) 1)
                (error "npl doc: expected one binding or section per documentation block"
                       (doc-source-label item)))
              (cond
                ((pair? targets)
                 (let ((name (string->symbol (string-trim-both (car targets)))))
                   (unless (memq name names)
                     (error "npl doc: documentation block names an unexported symbol" name (doc-source-label item)))
                   (when (hash-table-ref/default bindings name #f)
                     (error "npl doc: duplicate binding documentation block" name (doc-source-label item)))
                   (hash-table-set! bindings name comments)))
                ((pair? headings)
                 (set! sections (cons (cons (car headings) comments) sections))))))))
      (vector-ref library 4))
    (cons bindings (reverse sections))))

(define (doc-export-node key name rows entries pages grouped-sources extra resolve)
  (let* ((renames (doc-unique
                    (filter-map (lambda (e) (and (eq? (car e) name)
                                                (not (eq? (cadr e) name)) (cadr e))) entries)
                    eq?))
         (override (doc-signature-comments extra)))
    (define (unresolved entry)
      (if (not (eq? (car entry) name)) '()
          (let* ((item (caddr entry))
                 (comments (if (doc-binding-comment? item) (vector-ref item 3) '()))
                 (signatures (if (pair? override) '() (doc-signature-comments comments)))
                 (label (if (or (pair? override) (pair? signatures))
                            "Export declared; signature supplied by documentation."
                            "Export declared; definition and signature not resolved from available source.")))
            (append (list (list 'p label))
                    (let ((conditions (vector-ref item 4)))
                      (if (null? conditions) '()
                          (list (cons 'p (cons '(@ (class "meta")) (doc-conditional-node conditions))))))
                    (doc-signatures signatures (doc-annotation comments '("type")))
                    (doc-render-comments comments resolve)))))
    (define (resolved row)
      (let* ((binding (car row)) (sources (cdr row))
             (comments (doc-row-comments binding sources))
             (kind (vector-ref binding 1)) (record? (vector-ref binding 3))
             (local (doc-row-comment-source sources))
             (public? (if local (eq? name (doc-binding-comment-name local))
                          (and (eq? (vector-ref binding 0) name) (not record?))))
             (explicit (doc-signature-comments comments))
             (signatures (cond ((pair? override) '())
                               ((and public? (pair? explicit)) explicit)
                               (else ((vector-ref binding 2) name))))
             (types (if (or local (not record?)) (doc-annotation comments '("type")) '()))
             (alias (and (find (lambda (item) (memq (car (vector-ref item 0)) '(define define*)))
                               sources)
                         (list " · Alias of " (list 'code (doc-as-written (vector-ref binding 0)))))))
        (append
          (list (cons 'p (append (list '(@ (class "meta")) kind) (or alias '())
                                 (doc-origin binding sources key pages))))
          (if (and (null? override) (null? signatures) (not (string=? kind "Record type")))
              '((p "Signature not available in source.")) '())
          (doc-signatures signatures types)
          (doc-render-comments comments resolve))))
    (cons 'article
      (append
        (list (list 'h3 (list '@ (list 'id (doc-anchor name))) (list 'code (doc-as-written name))))
        (if (null? renames) '()
            (list (list 'p '(@ (class "meta")) "Exported from "
                        (list 'code (string-join (map doc-as-written renames) ", ")))))
        (if (null? rows) (append-map unresolved entries) (append-map resolved rows))
        (doc-signatures override (doc-annotation extra '("type")))
        (doc-render-comments extra resolve)
        (doc-source-nodes (filter (lambda (item) (not (memq item grouped-sources)))
                                  (doc-source-items rows)))))))

(define (doc-library-content context library pages symbols)
  (let* ((key (vector-ref library 0)) (title (doc-as-written (vector-ref library 1)))
         (entries (vector-ref library 5)) (names (doc-export-names library))
         (resolve (doc-reference-resolver library pages symbols))
         (notes (doc-library-notes library names))
         (groups (make-hash-table equal?))
         (group-order '()))
    (define (section group)
      (let* ((exports (reverse (hash-table-ref/default groups group '())))
             (record-sources
               (if (cdr group)
                   (filter (lambda (item) (eq? (car (vector-ref item 0)) 'define-record-type))
                           (doc-source-items (append-map cdr exports)))
                   '())))
        (append
          (list (if (cdr group) (list 'h2 "Record " (list 'code (doc-as-written (cddr group))))
                    (list 'h2 (car group))))
          (map (lambda (export)
                 (let* ((name (car export))
                        (extra (hash-table-ref/default (car notes) name '())))
                   (doc-export-node key name (cdr export) entries pages record-sources extra resolve)))
               exports)
          (doc-source-nodes record-sources))))
    (for-each
      (lambda (name)
        (let* ((rows (doc-export-rows context library name))
               (category (doc-category rows))
               (group (or (doc-group category rows) (cons category #f)))
               (old (hash-table-ref/default groups group '())))
          (when (null? old) (set! group-order (cons group group-order)))
          (hash-table-set! groups group (cons (cons name rows) old))))
      names)
    (list
      (list 'h1 (list 'code title))
      (list 'p '(@ (class "meta")) (list 'code (vector-ref library 2))
            " · " (number->string (length names)) " exports")
      (list 'div '(@ (class "library-layout")) (doc-sidebar names)
        (cons 'section
          (append (doc-render-comments (vector-ref library 3) resolve)
                  (append-map (lambda (note)
                                (cons (list 'h2 (car note))
                                      (doc-render-comments (cdr note) resolve)))
                              (cdr notes))
                  (append-map section (reverse group-order)) (list "")))))))

;;> \procedure{(generate-api-docs output title source-roots library-sources lookup-roots)}
;;> Write an index, a symbol glossary, and one HTML page per file in \var{library-sources}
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
    (let ((context (vector lookup local-bindings))
          (symbols (doc-symbol-index all)))
      (for-each
        (lambda (lib)
          (doc-emit-page (path-join output (doc-page (vector-ref lib 0)))
            (doc-as-written (vector-ref lib 1))
            (doc-library-content context lib pages symbols)))
        all)
      (doc-output (path-join output "api.css") (lambda (out) (display doc-style out)))
      (doc-output (path-join output "api.js") (lambda (out) (display doc-filter-script out)))
      (doc-emit-page (path-join output "glossary.html") "Symbol glossary" (doc-glossary symbols)))
    (doc-emit-page (path-join output "index.html") title
      `((h1 ,title)
        (p ,(number->string (length all))
           " libraries. This reference is generated from source; missing types are not inferred. "
           "Conditional declarations are shown across branches, not filtered for the build host.")
        (ul ,@(map (lambda (library)
                    `(li (a (@ (href ,(doc-page (vector-ref library 0))))
                            (code ,(doc-as-written (vector-ref library 1))))
                         " · " ,(number->string (length (doc-export-names library))) " exports"))
                  all)
            "")))
    (length all)))
