; v1 raw and merged profiles use the same schema. Keep values exact through
; JSON I/O: a uint64 count is not exactly representable in a double.
(define coverage-max-count 18446744073709551615)

(define (coverage-object entries)
  (list-sort (lambda (a b) (string<? (car a) (car b))) entries))

(define (coverage-field entries key)
  (let ((pair (assoc key entries)))
    (if pair (cdr pair) (error "coverage: missing field" key))))

(define (coverage-object! value)
  (unless (list? value) (error "coverage: expected JSON object"))
  (let loop ((entries (coverage-object value)) (previous #f))
    (unless (null? entries)
      (when (equal? previous (caar entries))
        (error "coverage: duplicate field" previous))
      (loop (cdr entries) (caar entries))))
  value)

(define (coverage-count! value)
  (unless (and (exact-integer? value) (<= 0 value coverage-max-count))
    (error "coverage: expected a uint64 count" value)))

(define (coverage-position! value)
  (unless (and (exact-integer? value) (> value 0))
    (error "coverage: expected a positive source position" value)))

(define (coverage-validate-site! entry branch?)
  (let ((site (coverage-object! (cdr entry))))
    (unless (string? (coverage-field site "kind")) (error "coverage: invalid site kind"))
    (coverage-position! (coverage-field site "line"))
    (coverage-position! (coverage-field site "col"))
    (if branch?
        (let ((arms (coverage-field site "arms")))
          (unless (and (vector? arms) (> (vector-length arms) 0))
            (error "coverage: expected a nonempty array of branch arms"))
          (vector-for-each coverage-count! arms))
        (begin
          (coverage-count! (coverage-field site "true"))
          (coverage-count! (coverage-field site "false"))))))

(define (coverage-validate-module! entry)
  (let ((module (coverage-object! (cdr entry))))
    (unless (and (string? (coverage-field module "source_hash"))
                 (not (string=? (coverage-field module "source_hash") "")))
      (error "coverage: invalid source hash" (car entry)))
    (for-each
      (lambda (line)
        (let ((number (string->number (car line))))
          (coverage-position! number)
          (unless (string=? (number->string number) (car line))
            (error "coverage: noncanonical line number" (car line))))
        (coverage-count! (cdr line)))
      (coverage-object! (coverage-field module "lines")))
    (for-each (lambda (site) (coverage-validate-site! site #t))
              (coverage-object! (coverage-field module "branches")))
    (for-each (lambda (site) (coverage-validate-site! site #f))
              (coverage-object! (coverage-field module "conditions")))))

(define (coverage-read path)
  (let* ((profile
           (parameterize ((json-object-key-type 'string) (json-number-type 'exact))
             (coverage-object! (string->json (read-file-string path)))))
         (modules (coverage-object! (coverage-field profile "modules"))))
    (unless (equal? 1 (coverage-field profile "version"))
      (error "coverage: unsupported profile version" path))
    (for-each coverage-validate-module! modules)
    modules))

(define (coverage-add a b)
  (min coverage-max-count (+ a b)))

(define (coverage-join a b both)
  (let loop ((a (coverage-object a)) (b (coverage-object b)) (out '()))
    (cond
      ((null? a) (append (reverse out) b))
      ((null? b) (append (reverse out) a))
      ((string<? (caar a) (caar b)) (loop (cdr a) b (cons (car a) out)))
      ((string<? (caar b) (caar a)) (loop a (cdr b) (cons (car b) out)))
      (else (loop (cdr a) (cdr b)
                  (cons (cons (caar a) (both (caar a) (cdar a) (cdar b))) out))))))

(define (coverage-merge-site id a b branch?)
  (let ((fields '("line" "col" "kind")))
    (unless (every (lambda (key) (equal? (coverage-field a key) (coverage-field b key))) fields)
      (error "coverage: conflicting site map" id))
    (append
      (map (lambda (key) (cons key (coverage-field a key))) fields)
      (if branch?
          (let ((arms (coverage-field a "arms")) (other (coverage-field b "arms")))
            (unless (= (vector-length arms) (vector-length other))
              (error "coverage: conflicting branch arm count" id))
            (list (cons "arms" (vector-map coverage-add arms other))))
          (map (lambda (key) (cons key (coverage-add (coverage-field a key) (coverage-field b key))))
               '("true" "false"))))))

(define (coverage-merge-module path a b allow-stale?)
  (define (merge-field field apply-count)
    (let ((left (coverage-object (coverage-field a field)))
          (right (coverage-object (coverage-field b field))))
      (unless (equal? (map car left) (map car right))
        (error "coverage: incompatible site maps" path field))
      (cons field (coverage-join left right apply-count))))
  (let ((h1 (coverage-field a "source_hash")) (h2 (coverage-field b "source_hash")))
    (if (string=? h1 h2)
        (list (cons "source_hash" h1)
              (merge-field "lines" (lambda (id x y) (coverage-add x y)))
              (merge-field "branches" (lambda (id x y) (coverage-merge-site id x y #t)))
              (merge-field "conditions" (lambda (id x y) (coverage-merge-site id x y #f))))
        (if allow-stale?
            (begin
              (display (string-append "coverage: warning: keeping one source version for " path "\n")
                       (current-error-port))
              ; Lexical digest order makes the result independent of input order.
              (if (string<? h1 h2) b a))
            (error "coverage: source hash mismatch" path h1 h2)))))

(define (coverage-merge paths allow-stale?)
  (when (null? paths) (error "coverage merge needs at least one profile"))
  (let loop ((rest paths) (modules '()))
    (if (null? rest)
        modules
        (loop (cdr rest)
              (coverage-join modules (coverage-read (car rest))
                (lambda (path a b) (coverage-merge-module path a b allow-stale?)))))))

(define (coverage-output path writer)
  (if (or (not path) (string=? path "-"))
      (writer (current-output-port))
      (begin
        (make-directory* (path-dirname path))
        (call-with-output-file path writer))))

(define (coverage-write-json value port)
  (json-write value port)
  (newline port))

(define (coverage-write-merged modules path)
  (coverage-output path
    (lambda (port)
      (coverage-write-json
        (list (cons "version" 1) (cons "backend" "merged") (cons "modules" modules))
        port))))

(define (coverage-merge-command args)
  (let ((inputs '()) (path #f) (allow-stale? #f))
    (args-fold args
      (list (option '(#\o "out") #t #f (lambda (o n v) (set! path v) (values)))
            (option '("allow-stale") #f #f (lambda (o n v) (set! allow-stale? #t) (values))))
      (lambda (o n v) (error "unknown coverage merge option" n))
      (lambda (value) (set! inputs (cons value inputs)) (values)))
    (coverage-write-merged (coverage-merge (reverse inputs) allow-stale?) path)
    0))

(define (coverage-command args)
  (cond
    ((null? args) (error "usage: npl coverage merge|report"))
    ((string=? (car args) "merge") (coverage-merge-command (cdr args)))
    ((string=? (car args) "report") (coverage-report-command (cdr args)))
    (else (error "unknown coverage command" (car args)))))
