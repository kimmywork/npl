;; Configuration defaults, pure-data reader, recursive merge, and validation for (npl lint).

(define *default-lint-excludes*
  '(".git" ".npl" "build" "target" "external" "node_modules" ".cache"))

(define (lint-rule-default-enabled? rule)
  (not (eq? (lint-rule-layer rule) 'syntax)))

(define (lint-rule-extra-defaults rule)
  (cond
    ((eq? (lint-rule-id rule) 'style/sexpr-depth) '((max-depth . 8)))
    (else (lint-rule-default-options rule))))

(define (lint-default-rule-entry rule)
  (cons (lint-rule-id rule)
        (append
          `((enabled . ,(lint-rule-default-enabled? rule))
            (severity . ,(lint-rule-severity rule)))
          (map (lambda (pair) (cons (car pair) (cdr pair)))
               (lint-rule-extra-defaults rule)))))

(define (lint-default-config rules)
  `((exclude . ,*default-lint-excludes*)
    (rules . ,(map lint-default-rule-entry rules))))

(define (lint-config-excludes config)
  (let ((pair (assq 'exclude config)))
    (if pair (cdr pair) *default-lint-excludes*)))

(define (lint-config-rule-entry config rule-id)
  (let* ((rules-pair (assq 'rules config))
         (rules-alist (if rules-pair (cdr rules-pair) '())))
    (let ((entry (assq rule-id rules-alist)))
      (if entry (cdr entry) '()))))

(define (lint-rule-enabled? config rule-id)
  (let* ((entry (lint-config-rule-entry config rule-id))
         (pair (assq 'enabled entry)))
    (if pair (cdr pair) #t)))

(define (lint-rule-option config rule-id key fallback)
  (let* ((entry (lint-config-rule-entry config rule-id))
         (pair (assq key entry)))
    (if pair (cdr pair) fallback)))

(define (lint-find-rule rules rule-id)
  (find (lambda (r) (eq? (lint-rule-id r) rule-id)) rules))

(define (lint-pair-list-entry? item)
  (and (pair? item) (symbol? (car item)) (pair? (cdr item)) (null? (cddr item))))

(define (lint-validate-rule-option rule key val)
  (cond
    ((eq? key 'enabled)
     (unless (boolean? val)
       (lint-config-fail "rule option 'enabled' must be a boolean" (lint-rule-id rule) val)))
    ((eq? key 'severity)
     (unless (lint-valid-severity? val)
       (lint-config-fail "rule option 'severity' must be error, warning, or info"
                         (lint-rule-id rule) val)))
    ((memq key (lint-rule-config-keys rule))
     (unless (and (exact-integer? val) (> val 0))
       (lint-config-fail "rule threshold option must be a positive integer"
                         (lint-rule-id rule) key val)))
    (else
     (lint-config-fail "unknown rule configuration key" (lint-rule-id rule) key))))

(define (lint-merge-alist base updates)
  (let loop ((rest updates) (acc base))
    (if (null? rest)
        acc
        (let* ((kv (car rest))
               (k (car kv)))
          (loop (cdr rest)
                (cons kv (filter (lambda (p) (not (eq? (car p) k))) acc)))))))

(define (lint-merge-rule-entry base rule raw-opts)
  (let loop ((rest raw-opts) (acc base))
    (if (null? rest)
        acc
        (let ((item (car rest)))
          (unless (lint-pair-list-entry? item)
            (lint-config-fail "expected (key value) entry in rule config" (lint-rule-id rule) item))
          (let ((k (car item))
                (v (cadr item)))
            (lint-validate-rule-option rule k v)
            (loop (cdr rest) (lint-merge-alist acc (list (cons k v)))))))))

(define (lint-merge-rules base-rules raw-rules rules)
  (unless (list? raw-rules)
    (lint-config-fail "'rules' section must be a list" raw-rules))
  (let loop ((rest raw-rules) (acc base-rules))
    (if (null? rest)
        acc
        (let ((entry (car rest)))
          (unless (and (pair? entry) (symbol? (car entry)) (list? (cdr entry)))
            (lint-config-fail "expected (rule-id (key value) ...) in rules" entry))
          (let* ((id (car entry))
                 (rule (lint-find-rule rules id)))
            (unless rule
              (lint-config-fail "unknown rule id in config" id))
            (let* ((old (let ((p (assq id acc))) (if p (cdr p) '())))
                   (merged (lint-merge-rule-entry old rule (cdr entry))))
              (loop (cdr rest)
                    (lint-merge-alist acc (list (cons id merged))))))))))

(define (lint-merge-excludes base-excludes raw-excludes)
  (unless (and (list? raw-excludes) (every string? raw-excludes))
    (lint-config-fail "'exclude' must be a list of directory name strings" raw-excludes))
  (let loop ((rest raw-excludes) (acc (reverse base-excludes)))
    (if (null? rest)
        (reverse acc)
        (let ((item (car rest)))
          (loop (cdr rest) (if (member item acc) acc (cons item acc)))))))

(define (lint-merge-config base raw rules)
  (unless (list? raw)
    (lint-config-fail "lint config must be a list of (key ...) entries" raw))
  (let ((excludes (lint-config-excludes base))
        (rules-alist (let ((p (assq 'rules base))) (if p (cdr p) '()))))
    (for-each
      (lambda (entry)
        (unless (and (pair? entry) (symbol? (car entry)))
          (lint-config-fail "invalid lint config entry" entry))
        (let ((key (car entry))
              (val (cdr entry)))
          (cond
            ((eq? key 'exclude)
             (set! excludes (lint-merge-excludes excludes val)))
            ((eq? key 'rules)
             (set! rules-alist (lint-merge-rules rules-alist val rules)))
            (else
             (lint-config-fail "unknown lint config key" key)))))
      raw)
    `((exclude . ,excludes)
      (rules . ,rules-alist))))

(define (lint-read-config-file path rules)
  (unless (fs-file? path)
    (lint-config-fail "config file not found" path))
  (let ((datum
         (guard (exn (else (lint-config-fail "failed to read config file" path
                                             (if (error-object? exn)
                                                 (error-object-message exn)
                                                 exn))))
           (call-with-input-file path
             (lambda (port)
               (let ((d (read port)))
                 (when (eof-object? d)
                   (lint-config-fail "config file is empty" path))
                 (let ((extra (read port)))
                   (unless (eof-object? extra)
                     (lint-config-fail "expected a single top-level datum in config file" path)))
                 d))))))
    (lint-merge-config (lint-default-config rules) datum rules)))

(define (lint-with-extra-excludes config extra-excludes)
  (if (null? extra-excludes)
      config
      `((exclude . ,(lint-merge-excludes (lint-config-excludes config) extra-excludes))
        (rules . ,(let ((p (assq 'rules config))) (if p (cdr p) '()))))))
