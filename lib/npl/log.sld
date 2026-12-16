;; (npl log) — Pure-NPL Structured & Leveled Logging Library.
;;
;; Supports log levels (debug, info, warn, error, fatal, off), structured
;; key-value fields, hierarchical child loggers, pluggable handlers,
;; text and JSON formatters, and dynamic scoping via (current-logger).
(define-library (npl log)
  (export make-logger
          logger?
          logger-name
          logger-level
          logger-set-level!
          logger-handlers
          logger-add-handler!
          logger-clear-handlers!
          logger-fields
          logger-child
          log-record?
          log-record-timestamp
          log-record-level
          log-record-logger
          log-record-message
          log-record-fields
          log-level->number
          log-level-enabled?
          log-format-text
          log-format-json
          make-port-log-handler
          current-logger
          with-logger
          logger-log
          log-debug
          log-info
          log-warn
          log-error
          log-fatal)
  (import (scheme base)
          (scheme write)
          (scheme time)
          (scheme case-lambda)
          (scheme inexact))
  (begin
    ;; ---- Log Levels ----

    (define (log-level->number level)
      (case level
        ((debug) 10)
        ((info)  20)
        ((warn)  30)
        ((error) 40)
        ((fatal) 50)
        ((off)   60)
        (else (error 'log-level->number "unknown log level" level))))

    (define (log-level-label level)
      (case level
        ((debug) "DEBUG")
        ((info)  "INFO")
        ((warn)  "WARN")
        ((error) "ERROR")
        ((fatal) "FATAL")
        ((off)   "OFF")
        (else "UNKNOWN")))

    ;; ---- Records ----

    (define-record-type <log-record>
      (%make-log-record timestamp level logger message fields)
      log-record?
      (timestamp log-record-timestamp)
      (level log-record-level)
      (logger log-record-logger)
      (message log-record-message)
      (fields log-record-fields))

    (define-record-type <logger>
      (%make-logger name level handlers fields)
      logger?
      (name logger-name)
      (level logger-level %logger-set-level!)
      (handlers logger-handlers %logger-set-handlers!)
      (fields logger-fields))

    (define (check-logger who obj)
      (unless (logger? obj)
        (error who "expected a logger" obj))
      obj)

    (define (logger-set-level! lgr level)
      (check-logger 'logger-set-level! lgr)
      (log-level->number level)
      (%logger-set-level! lgr level))

    (define (logger-add-handler! lgr handler)
      (check-logger 'logger-add-handler! lgr)
      (unless (procedure? handler)
        (error 'logger-add-handler! "expected handler procedure" handler))
      (%logger-set-handlers! lgr (append (logger-handlers lgr) (list handler))))

    (define (logger-clear-handlers! lgr)
      (check-logger 'logger-clear-handlers! lgr)
      (%logger-set-handlers! lgr '()))

    (define (log-level-enabled? lgr level)
      (check-logger 'log-level-enabled? lgr)
      (>= (log-level->number level)
          (log-level->number (logger-level lgr))))

    ;; ---- Key/Value Parsing ----

    (define (alist-of-pairs? x)
      (and (list? x)
           (let loop ((xs x))
             (or (null? xs)
                 (and (pair? (car xs)) (loop (cdr xs)))))))

    (define (log-parse-fields args)
      (cond
        ((null? args) '())
        ((and (null? (cdr args)) (list? (car args)))
         (unless (alist-of-pairs? (car args))
           (error 'logger-log "expected alist of (key . value) pairs" (car args)))
         (car args))
        (else
         (let loop ((xs args) (acc '()))
           (cond
             ((null? xs) (reverse acc))
             ((null? (cdr xs))
              (error 'logger-log "odd number of key/value field arguments" args))
             (else
              (loop (cddr xs) (cons (cons (car xs) (cadr xs)) acc))))))))

    (define (log-merge-fields base extra)
      (if (null? extra)
          base
          (let loop ((xs extra) (acc base))
            (if (null? xs)
                acc
                (let* ((kv (car xs))
                       (k (car kv))
                       (filtered
                        (let fl ((ys acc) (out '()))
                          (cond
                            ((null? ys) (reverse out))
                            ((equal? (caar ys) k) (fl (cdr ys) out))
                            (else (fl (cdr ys) (cons (car ys) out)))))))
                  (loop (cdr xs) (append filtered (list kv))))))))

    ;; ---- Formatters ----

    (define (log-value->text v)
      (cond
        ((string? v) v)
        ((symbol? v) (symbol->string v))
        ((number? v) (number->string v))
        ((boolean? v) (if v "true" "false"))
        (else
         (let ((p (open-output-string)))
           (write v p)
           (get-output-string p)))))

    (define (log-format-text rec)
      (let ((out (open-output-string)))
        (write-string "[" out)
        (write-string (number->string (exact (floor (log-record-timestamp rec)))) out)
        (write-string "] " out)
        (write-string (log-level-label (log-record-level rec)) out)
        (let ((name (log-record-logger rec)))
          (when (and (string? name) (> (string-length name) 0))
            (write-string " [" out)
            (write-string name out)
            (write-string "]" out)))
        (write-string " " out)
        (write-string (log-record-message rec) out)
        (for-each
          (lambda (kv)
            (write-string " " out)
            (write-string (log-value->text (car kv)) out)
            (write-string "=" out)
            (let ((v (cdr kv)))
              (if (string? v)
                  (write v out)
                  (write-string (log-value->text v) out))))
          (log-record-fields rec))
        (get-output-string out)))

    (define (log-write-json-string s out)
      (write-char #\" out)
      (let ((n (string-length s)))
        (let loop ((i 0))
          (when (< i n)
            (let* ((c (string-ref s i))
                   (code (char->integer c)))
              (cond
                ((char=? c #\") (write-string "\\\"" out))
                ((= code #x5c) (write-string "\\\\" out))
                ((char=? c #\newline) (write-string "\\n" out))
                ((char=? c #\return) (write-string "\\r" out))
                ((char=? c #\tab) (write-string "\\t" out))
                ((< code 32)
                 (write-string "\\u00" out)
                 (let ((hex "0123456789abcdef"))
                   (write-char (string-ref hex (quotient code 16)) out)
                   (write-char (string-ref hex (remainder code 16)) out)))
                (else (write-char c out))))
            (loop (+ i 1)))))
      (write-char #\" out))

    (define (log-write-json-value v out)
      (cond
        ((not v) (write-string "false" out))
        ((eq? v #t) (write-string "true" out))
        ((eq? v 'null) (write-string "null" out))
        ((and (real? v) (finite? v))
         (write-string (number->string (if (and (exact? v) (not (integer? v)))
                                           (inexact v)
                                           v))
                       out))
        ((string? v) (log-write-json-string v out))
        ((symbol? v) (log-write-json-string (symbol->string v) out))
        (else (log-write-json-string (log-value->text v) out))))

    (define (log-format-json rec)
      (let ((out (open-output-string)))
        (write-string "{\"ts\":" out)
        (write-string (number->string (exact (floor (log-record-timestamp rec)))) out)
        (write-string ",\"level\":" out)
        (log-write-json-string (symbol->string (log-record-level rec)) out)
        (write-string ",\"logger\":" out)
        (log-write-json-string (log-record-logger rec) out)
        (write-string ",\"msg\":" out)
        (log-write-json-string (log-record-message rec) out)
        (for-each
          (lambda (kv)
            (write-char #\, out)
            (log-write-json-string (log-value->text (car kv)) out)
            (write-char #\: out)
            (log-write-json-value (cdr kv) out))
          (log-record-fields rec))
        (write-char #\} out)
        (get-output-string out)))

    ;; ---- Handlers ----

    (define make-port-log-handler
      (case-lambda
        ((port) (make-port-log-handler port log-format-text))
        ((port formatter)
         (unless (output-port? port)
           (error 'make-port-log-handler "expected output port" port))
         (unless (procedure? formatter)
           (error 'make-port-log-handler "expected formatter procedure" formatter))
         (lambda (rec)
           (write-string (formatter rec) port)
           (newline port)
           (flush-output-port port)))))

    ;; ---- Constructors & Child Loggers ----

    (define make-logger
      (case-lambda
        (() (make-logger "root" 'info (list (make-port-log-handler (current-error-port))) '()))
        ((name) (make-logger name 'info (list (make-port-log-handler (current-error-port))) '()))
        ((name level) (make-logger name level (list (make-port-log-handler (current-error-port))) '()))
        ((name level handlers) (make-logger name level handlers '()))
        ((name level handlers fields)
         (unless (string? name) (error 'make-logger "expected logger name string" name))
         (log-level->number level)
         (unless (list? handlers)
           (error 'make-logger "expected list of handler procedures" handlers))
         (for-each (lambda (h)
                     (unless (procedure? h)
                       (error 'make-logger "expected handler procedure" h)))
                   handlers)
         (unless (alist-of-pairs? fields)
           (error 'make-logger "expected alist of (key . value) pairs" fields))
         (%make-logger name level handlers fields))))

    (define (logger-child parent sub-name . kvs)
      (check-logger 'logger-child parent)
      (unless (string? sub-name)
        (error 'logger-child "expected sub-name string" sub-name))
      (let ((full-name (if (= (string-length (logger-name parent)) 0)
                           sub-name
                           (string-append (logger-name parent) "." sub-name)))
            (extra (log-parse-fields kvs)))
        (%make-logger full-name
                      (logger-level parent)
                      (logger-handlers parent)
                      (log-merge-fields (logger-fields parent) extra))))

    ;; ---- Parameter & Emission ----

    (define current-logger
      (make-parameter (make-logger)))

    (define (with-logger lgr thunk)
      (check-logger 'with-logger lgr)
      (parameterize ((current-logger lgr))
        (thunk)))

    (define (logger-log lgr level msg . kvs)
      (check-logger 'logger-log lgr)
      (when (log-level-enabled? lgr level)
        (let* ((extra (log-parse-fields kvs))
               (fields (log-merge-fields (logger-fields lgr) extra))
               (rec (%make-log-record (current-second)
                                      level
                                      (logger-name lgr)
                                      (if (string? msg) msg (log-value->text msg))
                                      fields)))
          (for-each (lambda (h) (h rec)) (logger-handlers lgr))
          rec)))

    (define (log-debug msg . kvs) (apply logger-log (current-logger) 'debug msg kvs))
    (define (log-info  msg . kvs) (apply logger-log (current-logger) 'info  msg kvs))
    (define (log-warn  msg . kvs) (apply logger-log (current-logger) 'warn  msg kvs))
    (define (log-error msg . kvs) (apply logger-log (current-logger) 'error msg kvs))
    (define (log-fatal msg . kvs) (apply logger-log (current-logger) 'fatal msg kvs))))
