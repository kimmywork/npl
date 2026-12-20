(define (coverage-counts samples)
  (let loop ((rest samples) (covered 0) (total 0))
    (if (null? rest)
        (cons covered total)
        (loop (cdr rest) (+ covered (if (positive? (car rest)) 1 0)) (+ total 1)))))

(define (coverage-module-metrics module)
  (list
    (coverage-counts (map cdr (coverage-field module "lines")))
    (coverage-counts
      (apply append
        (map (lambda (entry) (vector->list (coverage-field (cdr entry) "arms")))
             (coverage-field module "branches"))))
    (coverage-counts
      (apply append
        (map (lambda (entry)
               (list (coverage-field (cdr entry) "true") (coverage-field (cdr entry) "false")))
             (coverage-field module "conditions"))))))

(define (coverage-metric-sum a b)
  (cons (+ (car a) (car b)) (+ (cdr a) (cdr b))))

(define (coverage-total rows)
  (let loop ((rest rows) (out '((0 . 0) (0 . 0) (0 . 0))))
    (if (null? rest) out
        (loop (cdr rest) (map coverage-metric-sum out (cdar rest))))))

(define (coverage-rate metric)
  (if (= (cdr metric) 0) 100 (/ (* 100 (car metric)) (cdr metric))))

(define coverage-metric-names '("line" "branch" "condition"))

(define (coverage-json-metrics stats)
  (map
    (lambda (metric-name metric)
      (cons metric-name (list (cons "covered" (car metric)) (cons "total" (cdr metric))
                              (cons "percentage" (inexact (coverage-rate metric))))))
    coverage-metric-names stats))

(define (coverage-show-metrics name stats port)
  (display name port)
  (for-each
    (lambda (metric-name metric)
      (display (string-append "  " metric-name " " (number->string (car metric)) "/"
                              (number->string (cdr metric)) " ("
                              (number->string (inexact (coverage-rate metric))) "%)") port))
    coverage-metric-names stats)
  (newline port))

(define (coverage-site-position entry)
  (let ((site (cdr entry)))
    (string-append (number->string (coverage-field site "line")) ":"
                   (number->string (coverage-field site "col")) " "
                   (coverage-field site "kind"))))

(define (coverage-arm-misses site)
  (let ((arms (coverage-field site "arms")))
    (let loop ((i 0) (out '()))
      (if (= i (vector-length arms))
          (reverse out)
          (loop (+ i 1) (if (zero? (vector-ref arms i)) (cons (number->string i) out) out))))))

(define (coverage-write-text modules rows total gates port)
  (for-each
    (lambda (entry metrics)
      (coverage-show-metrics (car entry) (cdr metrics) port)
      (let* ((module (cdr entry))
             (lines (filter-map (lambda (line) (if (zero? (cdr line)) (car line) #f))
                                (coverage-field module "lines"))))
        (unless (null? lines)
          (display (string-append "  uncovered lines: " (string-join lines ", ") "\n") port))
        (coverage-print-site-misses module "branches" coverage-arm-misses port)
        (coverage-print-site-misses module "conditions"
          (lambda (site)
            (filter-map (lambda (kind) (if (zero? (coverage-field site kind)) kind #f))
                        '("false" "true")))
          port)))
    modules rows)
  (coverage-show-metrics "TOTAL" total port)
  (for-each
    (lambda (gate)
      (display
        (string-append (if (coverage-field gate "passed") "PASS " "FAIL ")
                       (coverage-field gate "module") " " (coverage-field gate "metric")
                       " minimum " (number->string (coverage-field gate "minimum")) "%\n")
        port))
    gates))

(define (coverage-print-site-misses module category missed? port)
  (for-each
    (lambda (entry)
      (let ((misses (missed? (cdr entry))))
        (unless (null? misses)
          (display (string-append "  uncovered " category " " (coverage-site-position entry)
                                  ": " (string-join misses ", ") "\n") port))))
    (coverage-field module category)))

(define (coverage-write-lcov modules port)
  (define (record prefix parts)
    (display (string-append prefix (string-join (map number->string parts) ",") "\n") port))
  (for-each
    (lambda (entry)
      (display (string-append "SF:" (car entry) "\n") port)
      (for-each (lambda (line) (record "DA:" (list (string->number (car line)) (cdr line))))
                (list-sort (lambda (a b) (< (string->number (car a)) (string->number (car b))))
                           (coverage-field (cdr entry) "lines")))
      (let loop ((branches (coverage-object (coverage-field (cdr entry) "branches"))) (block 0))
        (unless (null? branches)
          (let* ((site (cdar branches)) (arms (coverage-field site "arms")))
            (do ((i 0 (+ i 1))) ((= i (vector-length arms)))
              (record "BRDA:" (list (coverage-field site "line") block i (vector-ref arms i)))))
          (loop (cdr branches) (+ block 1))))
      (display "end_of_record\n" port))
    modules))

(define (coverage-module-row name rows)
  (or (assoc name rows)
      (assoc (string-append "lib/" name ".sld") rows)
      (error "coverage: module not found or ignored" name)))

(define (coverage-gate request rows total)
  (let* ((scope (car request)) (metric (cadr request)) (minimum (caddr request))
         (row (if scope (coverage-module-row scope rows) (cons "TOTAL" total)))
         (stats (cdr row))
         (index (cond ((string=? metric "line") 0) ((string=? metric "branch") 1) (else 2)))
         (result (coverage-rate (list-ref stats index))))
    (list (cons "module" (car row)) (cons "metric" metric) (cons "minimum" minimum)
          (cons "actual" (inexact result)) (cons "passed" (>= result minimum)))))

(define (coverage-report-command args . project-root)
  (let ((path #f) (formats '()) (ignore '()) (scope #f) (thresholds '()))
    (define (minimum metric)
      (lambda (o n v)
        (let ((value (and v (string->number v))))
          (unless (and (real? value) (<= 0 value 100))
            (error "coverage: threshold must be between 0 and 100" v))
          (set! thresholds (cons (list scope metric value) thresholds)))
        (values)))
    (args-fold args
      (list
        (option '("format") #t #f
          (lambda (o n v)
            (unless (member v '("text" "json" "lcov")) (error "unknown coverage format" v))
            (set! formats (cons (cons v #f) formats)) (values)))
        (option '(#\o "out") #t #f
          (lambda (o n v)
            (when (null? formats) (set! formats (list (cons "text" #f))))
            (when (cdar formats) (error "coverage: duplicate destination for format" (caar formats)))
            (set-cdr! (car formats) v)
            (values)))
        (option '("ignore") #t #f (lambda (o n v) (set! ignore (cons v ignore)) (values)))
        (option '("module") #t #f (lambda (o n v) (set! scope v) (values)))
        (option '("min-line") #t #f (minimum "line"))
        (option '("min-branch") #t #f (minimum "branch"))
        (option '("min-condition") #t #f (minimum "condition")))
      (lambda (o n v) (error "unknown coverage report option" n))
      (lambda (value)
        (when path (error "coverage report takes one profile; use coverage merge first"))
        (set! path value) (values)))
    (unless path (error "coverage report requires a profile"))
    (when (null? formats) (set! formats (list (cons "text" #f))))
    (let* ((ignore-file (if (null? project-root) ".nplcovignore"
                            (path-join (car project-root) ".nplcovignore")))
           (project-rules (if (file-exists? ignore-file)
                              (profile-parse-rules (read-file-string ignore-file)) '()))
           (rules (append project-rules (reverse ignore)))
           (modules (filter-map
                      (lambda (entry)
                        (if (profile-rules-ignore? rules (car entry) #f) #f entry))
                      (coverage-object (coverage-read path))))
           (rows (map (lambda (entry) (cons (car entry) (coverage-module-metrics (cdr entry))))
                      modules))
           (total (coverage-total rows))
           (gates (map (lambda (gate) (coverage-gate gate rows total)) (reverse thresholds))))
      (for-each
        (lambda (format)
          (coverage-output (cdr format)
            (lambda (port)
              (cond
                ((string=? (car format) "text") (coverage-write-text modules rows total gates port))
                ((string=? (car format) "lcov") (coverage-write-lcov modules port))
                (else (coverage-write-json
                        (list (cons "total" (coverage-json-metrics total))
                              (cons "modules"
                                (map (lambda (r) (cons (car r) (coverage-json-metrics (cdr r)))) rows))
                              (cons "gates" (list->vector gates)))
                        port))))))
        (reverse formats))
      (if (every (lambda (gate) (coverage-field gate "passed")) gates) 0 3))))
