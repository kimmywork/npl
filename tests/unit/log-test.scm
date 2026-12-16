;; Unit tests for (npl log) — structured & leveled logging.
(import (scheme base)
        (npl log)
        (npl json)
        (npl test))

(define (%substr? hay needle)
  (let ((hn (string-length hay))
        (nn (string-length needle)))
    (if (> nn hn)
        #f
        (let loop ((i 0))
          (cond
            ((> (+ i nn) hn) #f)
            ((string=? (substring hay i (+ i nn)) needle) #t)
            (else (loop (+ i 1))))))))

(test-begin "npl-log")

;; ---- 1. Levels, ordering, 'off suppression, and invalid level errors ----

(test-assert "level-numbers-and-ordering"
  (and (= 10 (log-level->number 'debug))
       (= 20 (log-level->number 'info))
       (= 30 (log-level->number 'warn))
       (= 40 (log-level->number 'error))
       (= 50 (log-level->number 'fatal))
       (= 60 (log-level->number 'off))
       (< (log-level->number 'debug) (log-level->number 'info))
       (< (log-level->number 'info) (log-level->number 'warn))
       (< (log-level->number 'warn) (log-level->number 'error))
       (< (log-level->number 'error) (log-level->number 'fatal))
       (< (log-level->number 'fatal) (log-level->number 'off))))

(test-error "unknown-level-symbol" (log-level->number 'trace))
(test-error "unknown-level-string" (log-level->number "info"))
(test-error "unknown-level-number" (log-level->number 20))

(test-assert "off-level-suppresses-all-records"
  (let* ((seen '())
         (lgr (make-logger "quiet" 'off (list (lambda (r) (set! seen (cons r seen)))))))
    (for-each (lambda (lvl) (logger-log lgr lvl "msg"))
              '(debug info warn error fatal))
    (and (not (log-level-enabled? lgr 'fatal))
         (log-level-enabled? lgr 'off)
         (null? seen))))

;; ---- 2. All make-logger arities & eager validation ----

(test-assert "make-logger-all-arities"
  (let ((l0 (make-logger))
        (l1 (make-logger "svc"))
        (l2 (make-logger "svc" 'debug))
        (l3 (make-logger "svc" 'warn '()))
        (l4 (make-logger "svc" 'error '() '((k . 1)))))
    (and (logger? l0) (string=? "root" (logger-name l0)) (eq? 'info (logger-level l0))
         (logger? l1) (string=? "svc" (logger-name l1))  (eq? 'info (logger-level l1))
         (logger? l2) (eq? 'debug (logger-level l2))     (= 1 (length (logger-handlers l2)))
         (logger? l3) (eq? 'warn (logger-level l3))      (null? (logger-handlers l3))
         (logger? l4) (eq? 'error (logger-level l4))     (equal? '((k . 1)) (logger-fields l4))
         (not (logger? "not-a-logger"))
         (not (log-record? l0)))))

(test-error "make-logger-non-string-name" (make-logger 123))
(test-error "make-logger-invalid-level" (make-logger "x" 'bogus))
(test-error "make-logger-non-list-handlers" (make-logger "x" 'info 42))
(test-error "make-logger-non-proc-handler" (make-logger "x" 'info (list 123)))
(test-error "make-logger-bad-fields-not-list" (make-logger "x" 'info '() 99))
(test-error "make-logger-bad-fields-not-alist" (make-logger "x" 'info '() '((a . 1) bad)))
(test-error "make-port-log-handler-non-port" (make-port-log-handler "not-a-port"))
(test-error "make-port-log-handler-non-proc" (make-port-log-handler (open-output-string) "not-proc"))

;; ---- 3. Handler ordering, mutation, child inheritance & field overrides ----

(test-assert "handler-order-clear-and-validation"
  (let* ((order '())
         (lgr (make-logger "ord" 'info '())))
    (logger-add-handler! lgr (lambda (r) (set! order (cons 'h1 order))))
    (logger-add-handler! lgr (lambda (r) (set! order (cons 'h2 order))))
    (logger-log lgr 'info "first")
    (let ((after-first (reverse order)))
      (logger-clear-handlers! lgr)
      (logger-log lgr 'info "second")
      (logger-set-level! lgr 'debug)
      (and (equal? '(h1 h2) after-first)
           (equal? '(h1 h2) (reverse order))
           (null? (logger-handlers lgr))
           (eq? 'debug (logger-level lgr))
           (test-raises? (lambda () (logger-set-level! lgr 'bogus)))
           (test-raises? (lambda () (logger-set-level! "x" 'info)))
           (test-raises? (lambda () (logger-add-handler! lgr "not-proc")))
           (test-raises? (lambda () (logger-clear-handlers! "x")))))))

(test-assert "child-logger-nesting-empty-parent-and-field-override"
  (let* ((captured '())
         (root (make-logger "" 'info (list (lambda (r) (set! captured (cons r captured)))) '((env . "prod") (a . 1))))
         (c1 (logger-child root "api" 'a 2 'b 3))
         (c2 (logger-child c1 "auth" '((b . 30) (c . 40)))))
    (let ((rec (logger-log c2 'info 'non-string-msg 'c 400 'd 500)))
      (and ;; Empty parent name must not produce leading dot
           (string=? "api" (logger-name c1))
           (string=? "api.auth" (logger-name c2))
           ;; Parent fields untouched
           (equal? '((env . "prod") (a . 1)) (logger-fields root))
           ;; Child overrides applied in order
           (equal? '((env . "prod") (a . 2) (b . 3)) (logger-fields c1))
           (equal? '((env . "prod") (a . 2) (b . 30) (c . 40)) (logger-fields c2))
           ;; Per-call kv overrides child fields; non-string msg converted
           (log-record? rec)
           (number? (log-record-timestamp rec))
           (eq? 'info (log-record-level rec))
           (string=? "api.auth" (log-record-logger rec))
           (string=? "non-string-msg" (log-record-message rec))
           (equal? '((env . "prod") (a . 2) (b . 30) (c . 400) (d . 500))
                   (log-record-fields rec))
           ;; Invalid child / log kv calls
           (test-raises? (lambda () (logger-child root 123)))
           (test-raises? (lambda () (logger-log c2 'info "odd" 'k)))
           (test-raises? (lambda () (logger-log c2 'info "bad-al" '((x . 1) not-pair))))
           (test-raises? (lambda () (logger-log c2 'bogus "bad-lvl")))))))

;; ---- 4. Dynamic scoping (with-logger) & exception safety ----

(test-assert "with-logger-nesting-and-exception-restore"
  (let* ((orig (current-logger))
         (out (open-output-string))
         (l1 (make-logger "l1" 'debug (list (make-port-log-handler out))))
         (l2 (make-logger "l2" 'debug '())))
    (let ((nested
           (with-logger l1
             (lambda ()
               (log-debug "d")
               (log-info "i")
               (log-warn "w")
               (log-error "e")
               (log-fatal "f")
               (let* ((saw-l2 #f)
                      (boom
                       (guard (e
                                ((and (error-object? e)
                                      (string=? (error-object-message e) "boom"))
                                 #t)
                                (else #f))
                         (with-logger l2
                           (lambda ()
                             (set! saw-l2 (eq? (current-logger) l2))
                             (error "boom"))))))
                 (and saw-l2 boom (eq? (current-logger) l1)))))))
      (let ((txt (get-output-string out)))
        (and nested
             (eq? orig (current-logger))
             (test-raises? (lambda () (with-logger "not-logger" (lambda () #t))))
             (%substr? txt "DEBUG [l1] d")
             (%substr? txt "INFO [l1] i")
             (%substr? txt "WARN [l1] w")
             (%substr? txt "ERROR [l1] e")
             (%substr? txt "FATAL [l1] f"))))))

;; ---- 5. Text & JSON formatting edge cases (parsed via (npl json)) ----

(test-assert "text-formatter-empty-name-and-value-types"
  (let* ((out (open-output-string))
         (lgr (make-logger "" 'info (list (make-port-log-handler out log-format-text)))))
    (logger-log lgr 'info "hello" 's "a b" 'sym 'foo 'n 42 'ok #t 'no #f 'lst '(1 2))
    (let ((txt (get-output-string out)))
      (and (not (%substr? txt "[]"))
           (%substr? txt "INFO hello")
           (%substr? txt "s=\"a b\"")
           (%substr? txt "sym=foo")
           (%substr? txt "n=42")
           (%substr? txt "ok=true")
           (%substr? txt "no=false")
           (%substr? txt "lst=(1 2)")))))

(test-assert "json-formatter-escapes-numbers-and-valid-json-parse"
  (let* ((out (open-output-string))
         (lgr (make-logger "json\"\\test" 'info
                           (list (make-port-log-handler out log-format-json))))
         (ctrl (string (integer->char 0) (integer->char 1) (integer->char 8)
                       (integer->char 31) #\newline #\return #\tab #\" #\\)))
    (logger-log lgr 'info (string-append "中文🚀" ctrl)
                'int 0
                'neg -99
                'flt 3.25
                'rat 1/2
                'inf +inf.0
                'ninf -inf.0
                'nan +nan.0
                'cplx 1+2i
                't #t
                'f #f
                'nil 'null
                'sym 'bar
                'vec #(1 2))
    (let* ((raw (get-output-string out))
           (parsed (string->json raw))
           (get (lambda (k) (cdr (assq k parsed)))))
      (and (list? parsed)
           (integer? (get 'ts))
           (string=? "info" (get 'level))
           (string=? "json\"\\test" (get 'logger))
           (string=? (string-append "中文🚀" ctrl) (get 'msg))
           (= 0 (get 'int))
           (= -99 (get 'neg))
           (= 3.25 (get 'flt))
           (= 0.5 (get 'rat))
           (string? (get 'inf))
           (string? (get 'ninf))
           (string? (get 'nan))
           (string=? "1+2i" (get 'cplx))
           (eq? #t (get 't))
           (eq? #f (get 'f))
           (eq? 'null (get 'nil))
           (string=? "bar" (get 'sym))
           (string=? "#(1 2)" (get 'vec))))))

(test-end "npl-log")
(finish-tests "npl-log")
