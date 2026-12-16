;; Unit tests for (npl log) — structured & leveled logging.
(import (scheme base)
        (npl log)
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

;; Levels and ordering
(test-assert "level-order"
  (and (< (log-level->number 'debug) (log-level->number 'info))
       (< (log-level->number 'info) (log-level->number 'warn))
       (< (log-level->number 'warn) (log-level->number 'error))
       (< (log-level->number 'error) (log-level->number 'fatal))
       (< (log-level->number 'fatal) (log-level->number 'off))))

;; Logger construction, handlers, and level filtering
(test-assert "logger-lifecycle"
  (let* ((captured '())
         (lgr (make-logger "app" 'warn (list (lambda (r) (set! captured (cons r captured)))) '((env . "prod")))))
    (and (logger? lgr)
         (string=? "app" (logger-name lgr))
         (eq? 'warn (logger-level lgr))
         (= 1 (length (logger-handlers lgr)))
         (equal? '((env . "prod")) (logger-fields lgr))
         (log-level-enabled? lgr 'warn)
         (not (log-level-enabled? lgr 'info))
         (begin
           (logger-log lgr 'info "ignored")
           (= 0 (length captured)))
         (let ((rec (logger-log lgr 'warn "disk nearly full" 'pct 92)))
           (and (log-record? rec)
                (number? (log-record-timestamp rec))
                (eq? 'warn (log-record-level rec))
                (string=? "app" (log-record-logger rec))
                (string=? "disk nearly full" (log-record-message rec))
                (equal? '((env . "prod") (pct . 92)) (log-record-fields rec))
                (= 1 (length captured)))))))

;; Mutating level, handlers, child loggers, text & JSON formatters, with-logger
(test-assert "logger-handlers-child-and-formatters"
  (let* ((lgr (make-logger "app" 'warn '() '((env . "prod"))))
         (text-out (open-output-string))
         (json-out (open-output-string)))
    (logger-set-level! lgr 'debug)
    (logger-clear-handlers! lgr)
    (logger-add-handler! lgr (make-port-log-handler text-out log-format-text))
    (logger-add-handler! lgr (make-port-log-handler json-out log-format-json))
    (let ((child (logger-child lgr "http" 'service "api" 'env "staging")))
      (with-logger child
        (lambda ()
          (and (eq? (current-logger) child)
               (log-debug "dbg" 'k 1)
               (log-info "req" 'status 200 'ok #t)
               (log-warn "slow" 'ms 450)
               (log-error "fail" 'err "boom\nline2")
               (log-fatal "halt" 'code 9))))
      (let ((txt (get-output-string text-out))
            (js  (get-output-string json-out)))
        (and (eq? 'debug (logger-level lgr))
             (= 2 (length (logger-handlers lgr)))
             (string=? "app.http" (logger-name child))
             (%substr? txt "[app.http]")
             (%substr? txt "INFO [app.http] req")
             (%substr? txt "env=\"staging\"")
             (%substr? txt "FATAL [app.http] halt")
             (%substr? js "\"level\":\"info\"")
             (%substr? js "\"ok\":true")
             (%substr? js "boom\\nline2"))))))

;; JSON numeric edge cases (rationals, complex) & eager validation
(test-assert "json-numbers-and-eager-validation"
  (let* ((json-out (open-output-string))
         (lgr (make-logger "num" 'info
                           (list (make-port-log-handler json-out log-format-json))))
         (bad-handler (guard (e (else (error-object? e)))
                        (make-logger "x" 'info (list 123))))
         (bad-alist (guard (e (else (error-object? e)))
                      (logger-log lgr 'info "bad" '((a . 1) not-a-pair)))))
    (logger-log lgr 'info "nums" 'rat 1/2 'cplx 1+2i)
    (let ((js (get-output-string json-out)))
      (and bad-handler
           bad-alist
           (%substr? js "\"rat\":0.5")
           (%substr? js "\"cplx\":\"1+2i\"")))))

(test-end)
