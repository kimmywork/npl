;;; lib/npl/fmt/config.scm — Pure-data configuration loader for `npl fmt`
;;; Follows `lib/npl/lint/config.scm` pure-data convention (never evals project code).

(define-record-type <fmt-config>
  (%make-fmt-config line-width if-style indent-specs)
  fmt-config?
  (line-width fmt-config-line-width)
  (if-style fmt-config-if-style)         ; 'modern (2/2, default) | 'standard (4/4)
  (indent-specs fmt-config-indent-specs)) ; alist of (symbol . spec)

(define *default-line-width* 80)
(define *default-if-style* 'modern)

(define (make-fmt-config . args)
  (let loop ((rest args)
             (width *default-line-width*)
             (if-style *default-if-style*)
             (specs '()))
    (cond
      ((null? rest)
       (%make-fmt-config width if-style specs))
      ((null? (cdr rest))
       (error "make-fmt-config: odd number of keyword arguments"))
      (else
       (let ((k (car rest))
             (v (cadr rest)))
         (cond
           ((eq? k 'line-width) (loop (cddr rest) v if-style specs))
           ((eq? k 'if-style) (loop (cddr rest) width v specs))
           ((eq? k 'indent-specs) (loop (cddr rest) width if-style v))
           (else (error "make-fmt-config: unknown option" k))))))))

(define (default-fmt-config)
  (%make-fmt-config *default-line-width* *default-if-style* '()))

(define (fmt-config-with-width cfg width)
  (%make-fmt-config width
                    (fmt-config-if-style cfg)
                    (fmt-config-indent-specs cfg)))

(define (fmt-config-with-if-style cfg style)
  (%make-fmt-config (fmt-config-line-width cfg)
                    style
                    (fmt-config-indent-specs cfg)))

(define (fmt-config-with-indent-spec cfg name spec)
  (%make-fmt-config (fmt-config-line-width cfg)
                    (fmt-config-if-style cfg)
                    (cons (cons name spec)
                          (fmt-config-indent-specs cfg))))

(define (valid-indent-spec? spec)
  (or (and (integer? spec) (exact? spec) (>= spec 0))
      (memq spec '(defun lambda let let* cond case do guard if
                   define-library define-record-type syntax-rules))
      (and (pair? spec)
           (eq? (car spec) 'body)
           (pair? (cdr spec))
           (null? (cddr spec))
           (integer? (cadr spec))
           (>= (cadr spec) 0))))

(define (parse-if-style-value v)
  (cond
    ((or (eq? v 'modern)
         (and (symbol? v) (string=? (symbol->string v) "2/2"))
         (and (string? v) (string=? v "2/2")))
     'modern)
    ((or (eq? v 'standard)
         (and (symbol? v) (string=? (symbol->string v) "4/4"))
         (and (string? v) (string=? v "4/4")))
     'standard)
    (else #f)))

;;; Parse pure-data S-expression config forms:
;;;   (line-width 80)
;;;   (if-style modern)          ; 'modern / "2/2" / |2/2| or 'standard / "4/4" / |4/4|
;;;   (define-indent-spec with-lock 1)
;;;   (define-indent-spec define-handler defun)
;;;   (define-indent-spec match (body 1))
;;; Returns (values config #f) on success, or (values #f error-message) on invalid config.
(define (fmt-parse-config-forms forms)
  (let loop ((rest forms)
             (width *default-line-width*)
             (if-style *default-if-style*)
             (specs '()))
    (if (null? rest)
        (values (%make-fmt-config width if-style (reverse specs)) #f)
        (let ((form (car rest)))
          (cond
            ((not (and (list? form) (pair? form) (symbol? (car form))))
             (values #f (string-append "invalid config form: expected list starting with symbol")))
            ((eq? (car form) 'line-width)
             (if (and (= (length form) 2)
                      (integer? (cadr form))
                      (exact? (cadr form))
                      (>= (cadr form) 20))
                 (loop (cdr rest) (cadr form) if-style specs)
                 (values #f "invalid line-width: expected exact integer >= 20")))
            ((eq? (car form) 'if-style)
             (let ((normalized (and (= (length form) 2)
                                    (parse-if-style-value (cadr form)))))
               (if normalized
                   (loop (cdr rest) width normalized specs)
                   (values #f "invalid if-style: expected 'modern (\"2/2\") or 'standard (\"4/4\")"))))
            ((eq? (car form) 'define-indent-spec)
             (if (and (= (length form) 3)
                      (symbol? (cadr form))
                      (valid-indent-spec? (caddr form)))
                 (loop (cdr rest)
                       width
                       if-style
                       (cons (cons (cadr form) (caddr form)) specs))
                 (values #f "invalid define-indent-spec: expected (define-indent-spec <symbol> <spec>)")))
            (else
             (values #f (string-append "unknown config key: "
                                       (symbol->string (car form))))))))))

(define (fmt-read-all-forms port)
  (let loop ((acc '()))
    (let ((datum (read port)))
      (if (eof-object? datum)
          (reverse acc)
          (loop (cons datum acc))))))

;;; Load config from file path (pure data via `read`, never `eval`).
;;; Returns (values config #f) or (values #f error-message).
(define (fmt-load-config path)
  (guard (exn
           (else
            (values #f (string-append "failed to read fmt config " path ": "
                                      (if (error-object? exn)
                                          (error-object-message exn)
                                          "parse error")))))
    (call-with-input-file path
      (lambda (port)
        (let ((forms (fmt-read-all-forms port)))
          (fmt-parse-config-forms forms))))))
