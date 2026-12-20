; Profile annotations are kept off the datum representation. A node read
; from source has a span; a freshly transcribed node is synthetic.
(define PROFILE-MODE (cell #f))
(define PROFILE-LOCATIONS (cell #f))
(define PROFILE-READING (cell #f))
(define PROFILE-SITES (cell ()))
(define PROFILE-NEXT-NAME (cell 0))
(define PROFILE-RULES (cell ()))
(define PROFILE-WRAPPERS (cell #f))
(define PROFILE-EXPANDED (cell #f))
(define PROFILE-LINE-SITES (cell #f))

(define (profile-prefix? prefix text)
  (and (<= (string-length prefix) (string-length text))
       (string=? prefix (substring text 0 (string-length prefix)))))

(define (profile-suffix? suffix text)
  (let ((end (string-length text)))
    (and (<= (string-length suffix) end)
         (string=? suffix (substring text (- end (string-length suffix)) end)))))

(define (profile-enable! mode)
  (cell-set! PROFILE-MODE mode)
  (cell-set! PROFILE-LOCATIONS (npl_make_hash_table 0 #f #f 0))
  (cell-set! PROFILE-WRAPPERS (npl_make_hash_table 0 #f #f 0))
  (cell-set! PROFILE-EXPANDED (npl_make_hash_table 0 #f #f 0))
  (cell-set! PROFILE-LINE-SITES (npl_make_hash_table 0 #f #f 0))
  (cell-set! PROFILE-PREDICATES (npl_make_hash_table 0 #f #f 0))
  (let* ((root (get-environment-variable "NPL_PROFILE_ROOT"))
         (path (if root (string-append root "/.nplcovignore") ".nplcovignore")))
    (cell-set! PROFILE-RULES
      (if (file-exists? path) (profile-parse-rules (read-file path)) ()))))

(define (profile-space? char)
  (let ((code (char->integer char)))
    (or (= code 32) (= code 9) (= code 13))))

(define (profile-trim line)
  (let loop ((start 0) (end (string-length line)))
    (cond
      ((= start end) "")
      ((profile-space? (string-ref line start)) (loop (+ start 1) end))
      ((profile-space? (string-ref line (- end 1))) (loop start (- end 1)))
      (else (substring line start end)))))

(define (profile-parse-rules text)
  (let loop ((start 0) (i 0) (out ()))
    (if (or (= i (string-length text)) (= 10 (char->integer (string-ref text i))))
        (let* ((line (profile-trim (substring text start i)))
               (next (if (or (string=? line "") (profile-prefix? "#" line))
                         out (cons line out))))
          (if (= i (string-length text)) (rev next) (loop (+ i 1) (+ i 1) next)))
        (loop start (+ i 1) out))))

; * and ? exclude separators; ** traverses descendants and **/ also matches
; the empty directory prefix. A slashless rule applies to the basename.
(define (profile-glob? pattern path)
  (let* ((pn (string-length pattern))
         (sn (string-length path))
         (start (let slash-loop ((i 0))
                  (cond
                    ((= i pn)
                     (let basename ((j (- sn 1)))
                       (if (or (< j 0) (= 47 (char->integer (string-ref path j))))
                           (+ j 1) (basename (- j 1)))))
                    ((= 47 (char->integer (string-ref pattern i))) 0)
                    (else (slash-loop (+ i 1)))))))
    (let match ((i 0) (j start))
      (if (= i pn)
          (= j sn)
          (let ((p (char->integer (string-ref pattern i)))
                (s (if (= j sn) -1 (char->integer (string-ref path j)))))
            (cond
              ((= p 42)
               (let ((next (+ i 1)))
                 (if (and (< next pn) (= 42 (char->integer (string-ref pattern next))))
                     (let ((after (+ next 1)))
                       (if (and (< after pn) (= 47 (char->integer (string-ref pattern after))))
                           (or (match (+ after 1) j)
                               (let dirs ((k j))
                                 (and (< k sn)
                                      (or (and (= 47 (char->integer (string-ref path k)))
                                               (match (+ after 1) (+ k 1)))
                                          (dirs (+ k 1))))))
                           (or (match after j) (and (< j sn) (match i (+ j 1))))))
                     (or (match next j)
                         (and (< j sn) (not (= s 47)) (match i (+ j 1)))))))
              ((= p 63) (and (< j sn) (not (= s 47)) (match (+ i 1) (+ j 1))))
              (else (and (= p s) (match (+ i 1) (+ j 1))))))))))

(define (profile-rules-ignore? rules path initial)
  (if (null? rules)
      initial
      (let* ((rule (car rules))
             (negated (profile-prefix? "!" rule))
             (pattern (if negated (substring rule 1 (string-length rule)) rule)))
        (profile-rules-ignore? (cdr rules) path
          (if (profile-glob? pattern path) (not negated) initial)))))

(define (profile-read-file path text thunk)
  (let* ((relative (profile-relative-path path))
         (source-dir (get-environment-variable "NPL_PROFILE_SOURCE_DIR"))
         (ignore (get-environment-variable "NPL_PROFILE_IGNORE"))
         (eligible
           (and relative
                (or (not source-dir) (string=? source-dir ".")
                    (profile-prefix? (string-append source-dir "/") relative)
                    (string=? source-dir relative))
                (not (profile-rules-ignore? (if ignore (profile-parse-rules ignore) ()) relative
                       (profile-rules-ignore? (cell-get PROFILE-RULES) relative
                         (profile-suffix? "-test.scm" relative)))))))
    (if (not eligible)
        (thunk)
        (let ((old (cell-get PROFILE-READING))
              (state (vector relative (profile-source-hash text)
                             (profile-line-starts text)
                             (npl_make_hash_table 0 #f #f 0) 0 () 0)))
          (dynamic-wind
            (lambda () (cell-set! PROFILE-READING state))
            thunk
            (lambda () (cell-set! PROFILE-READING old)))))))

(define (profile-line-starts text)
  (let loop ((i 0) (out (cons 0 ())))
    (if (= i (string-length text))
        (list->vector (rev out))
        (loop (+ i 1)
              (if (= (string-byte-ref text i) 10) (cons (+ i 1) out) out)))))

(define (profile-offset-line starts offset)
  (let loop ((lo 0) (hi (vector-length starts)))
    (if (= (+ lo 1) hi)
        lo
        (let ((mid (quotient (+ lo hi) 2)))
          (if (> (vector-ref starts mid) offset)
              (loop lo mid)
              (loop mid hi))))))

(define (profile-lex-step! state i acc)
  (if (and (pair? acc) (not (eq? acc (vector-ref state 5))))
      (npl_hash_table_set (vector-ref state 3) (car acc) (cons (vector-ref state 4) i)))
  (vector-set! state 4 i)
  (vector-set! state 5 acc))

(define (profile-source-datum cur state)
  (skip-datum-comments! cur)
  (let* ((token (car (car cur)))
         (offsets (npl_hash_table_ref (vector-ref state 3) token #f))
         (value (parse-quote-datum-inner cur)))
    (if (and offsets (pair? value))
        (let* ((start (car offsets))
               (starts (vector-ref state 2))
               (line (profile-offset-line starts start))
               (end (vector-ref state 6))
               (end-line (profile-offset-line starts end)))
          (npl_hash_table_set (cell-get PROFILE-LOCATIONS) value
            (vector (vector-ref state 0) (vector-ref state 1)
                    (+ 1 line) (+ 1 (- start (vector-ref starts line)))
                    (+ 1 end-line) (+ 1 (- end (vector-ref starts end-line)))))))
    value))

(define (profile-span form)
  (let ((locations (cell-get PROFILE-LOCATIONS)))
    (if (and locations (pair? form)) (npl_hash_table_ref locations form #f) #f)))

; Templates may reuse original datum objects when transcribed. Their
; definition-site spans must not become executable spans at the use site.
(define (profile-forget-transformer-spans! specification)
  (let ((locations (cell-get PROFILE-LOCATIONS)))
    (if locations
        (let ((visited (npl_make_hash_table 0 #f #f 0)))
          (let walk ((form specification))
            (if (and (or (pair? form) (vector? form))
                     (not (npl_hash_table_ref visited form #f)))
                (begin
                  (npl_hash_table_set visited form #t)
                  (if (pair? form)
                      (begin
                        (npl_hash_table_delete locations form)
                        (walk (car form))
                        (walk (cdr form)))
                      (let loop ((i 0))
                        (if (< i (vector-length form))
                            (begin (walk (vector-ref form i))
                                   (loop (+ i 1)))))))))))))

(define (profile-copy-span! source destination)
  (let ((span (profile-span source)))
    (if span (npl_hash_table_set (cell-get PROFILE-LOCATIONS) destination span)))
  destination)

(define (profile-new-site span kind col arms)
  (let* ((id (+ (cell-get PROFILE-NEXT-NAME) 1))
         (name (datum-symbol (string-append "_npl_cov_site_" (number->string id))))
         (entry (list (datum-symbol "define") name
                      (list (datum-symbol "npl_profile_register")
                            (datum-string (vector-ref span 0))
                            (datum-string (vector-ref span 1))
                            (datum-string kind) (vector-ref span 2) col arms))))
    (cell-set! PROFILE-NEXT-NAME id)
    (cell-set! PROFILE-SITES (cons entry (cell-get PROFILE-SITES)))
    (if (eq? (cell-get PROFILE-MODE) 'npli) name (- id))))

; A whole-program native executable has one constant-index site table.
; Reserve the negative handle space for these sites so no synthetic binding,
; vector lookup or allocation is needed in the probe's hot path.
(define (profile-native-registrations sites first)
  ; Keep metadata in a literal, not tens of thousands of calls in the
  ; program entry block. QBE can emit the literal as static data.
  (if (null? sites)
      ()
      (let collect ((rest sites) (out ()))
        (if (null? rest)
            (list (list (datum-symbol "npl_profile_register_native_table")
                        first (datum-vector (rev out))))
            (collect (cdr rest)
                     (append-forms (rev (cdr (car (cdr (cdr (car rest)))))) out))))))

(define (profile-prepend-sites forms)
  (if (not (cell-get PROFILE-MODE))
      forms
      (let ((sites (rev (cell-get PROFILE-SITES))))
        (cell-set! PROFILE-SITES ())
        (cons (list (datum-symbol "npl_profile_start")
                    (if (eq? (cell-get PROFILE-MODE) 'npli) (datum-true) (datum-false)))
              (append-forms (if (eq? (cell-get PROFILE-MODE) 'npli)
                                sites
                                (profile-native-registrations sites
                                  (+ 1 (- (cell-get PROFILE-NEXT-NAME) (length sites)))))
                            forms)))))

(define (profile-line-site span)
  (if (eq? (cell-get PROFILE-MODE) 'npli)
      (profile-new-site span "line" 0 1)
      (profile-compiled-line-site span)))

(define (profile-compiled-line-site span)
  (let* ((files (cell-get PROFILE-LINE-SITES))
         (path (vector-ref span 0))
         (table (or (npl_hash_table_ref files path #f)
                    (let ((new (npl_make_hash_table 0 #f #f 0)))
                      (npl_hash_table_set files path new)
                      new)))
         (line (vector-ref span 2)))
    (or (npl_hash_table_ref table line #f)
        (let ((name (profile-new-site span "line" 0 1)))
          (npl_hash_table_set table line name)
          name))))

(define (profile-line form expanded)
  (let ((span (profile-span form)))
    (if (and span
             ;; Reader atoms can be tagged pairs with spans. Keep operator
             ;; identifiers and keyword operands in their original positions
             ;; so primitive dispatch and keyword lowering still recognize them.
             (not (or (datum-symbol? form) (datum-keyword? form)
                      (datum-string? form) (datum-char? form)
                      (datum-vector? form) (datum-bytevector? form)
                      (datum-true? form) (datum-false? form)))
             (not (or (raw-form? expanded "define") (raw-form? expanded "define-syntax")
                      (raw-form? expanded "define-values") (raw-form? expanded "begin")
                      (raw-form? expanded "%library-definitions"))))
        (profile-expanded
          (list (datum-symbol "%profile-enter")
                (list (datum-symbol "npl_profile_hit") (profile-line-site span))
                expanded))
        expanded)))

; Register the denominator without executing the analyzed program.
(define (profile-write-zero-map!)
  (profile-runtime-start #f)
  (let loop ((sites (cell-get PROFILE-SITES)))
    (if (pair? sites)
        (let ((args (list->vector (cdr (car (cdr (cdr (car sites))))))))
          (profile-runtime-register
            (datum-string-text (vector-ref args 0))
            (datum-string-text (vector-ref args 1))
            (datum-string-text (vector-ref args 2))
            (vector-ref args 3) (vector-ref args 4) (vector-ref args 5))
          (loop (cdr sites)))))
  (cell-set! PROFILE-SITES ()))

(define (profile-expanded form)
  (if (pair? form) (npl_hash_table_set (cell-get PROFILE-EXPANDED) form #t))
  form)

(define (profile-expanded? form)
  (and (pair? form) (npl_hash_table_ref (cell-get PROFILE-EXPANDED) form #f)))

(define (profile-decision form expanded)
  (let ((span (profile-span form)))
    (if (and span (pair? (cdr expanded)) (pair? (cdr (cdr expanded))))
        (let* ((test (car (cdr expanded)))
               (test-span (or (profile-span (car (cdr form))) span))
               (branch (profile-new-site span "if" (vector-ref span 3) 2))
               (condition (profile-new-site test-span "?test" (vector-ref test-span 3) 2)))
          (cons (car expanded)
            (cons (list (datum-symbol "npl_profile_test") branch
                        (list (datum-symbol "npl_profile_test") condition test))
                  (cdr (cdr expanded)))))
        expanded)))
