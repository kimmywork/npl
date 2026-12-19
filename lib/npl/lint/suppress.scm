;; Rule-named inline suppression directive parser and filter for (npl lint).
;;
;; Supported comment directives:
;;   ; npl-lint-disable-line <rule-id>...
;;   ; npl-lint-disable-next-line <rule-id>...
;;   ; npl-lint-disable <rule-id>...
;;   ; npl-lint-enable <rule-id>...
;;
;; Missing rule IDs, unknown rule IDs, and unpaired enable directives produce
;; non-suppressible `linter/suppression` error diagnostics.

(define (lint-find-comment-start line)
  (let ((len (string-length line)))
    (let loop ((i 0) (in-string? #f) (escaped? #f))
      (cond
        ((>= i len) #f)
        (escaped? (loop (+ i 1) in-string? #f))
        (in-string?
         (let ((ch (string-ref line i)))
           (cond
             ((char=? ch #\\) (loop (+ i 1) #t #t))
             ((char=? ch #\") (loop (+ i 1) #f #f))
             (else (loop (+ i 1) #t #f)))))
        (else
         (let ((ch (string-ref line i)))
           (cond
             ((char=? ch #\") (loop (+ i 1) #t #f))
             ((char=? ch #\;) i)
             ((and (char=? ch #\#) (< (+ i 1) len) (char=? (string-ref line (+ i 1)) #\\))
              (loop (+ i 3) #f #f))
             (else (loop (+ i 1) #f #f)))))))))

(define (lint-strip-leading-semicolons text)
  (let ((len (string-length text)))
    (let loop ((i 0))
      (cond
        ((>= i len) "")
        ((or (char=? (string-ref text i) #\;)
             (char-whitespace? (string-ref text i)))
         (loop (+ i 1)))
        (else (substring text i len))))))

(define (lint-split-words text)
  (filter (lambda (s) (not (string=? s "")))
          (string-tokenize text)))

(define (lint-parse-directive-line line)
  (let ((idx (lint-find-comment-start line)))
    (and idx
         (let* ((body (lint-strip-leading-semicolons
                        (substring line idx (string-length line))))
                (words (lint-split-words body)))
           (and (pair? words)
                (let ((head (car words)))
                  (cond
                    ((string=? head "npl-lint-disable-line")
                     (list 'disable-line (+ idx 1) (cdr words)))
                    ((string=? head "npl-lint-disable-next-line")
                     (list 'disable-next-line (+ idx 1) (cdr words)))
                    ((string=? head "npl-lint-disable")
                     (list 'disable (+ idx 1) (cdr words)))
                    ((string=? head "npl-lint-enable")
                     (list 'enable (+ idx 1) (cdr words)))
                    (else #f))))))))

(define (lint-suppression-error path line col msg)
  (make-lint-diagnostic path line col 'error 'linter/suppression msg))

(define (lint-unsuppressible-rule? rule-id)
  (and (memq rule-id '(linter/internal-error linter/suppression)) #t))

(define (lint-known-rule-id? known-ids id-str)
  (and (member id-str known-ids) #t))

(define (lint-collect-suppressions path lines known-ids)
  (let* ((n (vector-length lines))
         (active '())
         (line-map '())
         (next-line-map '())
         (errors '()))
    (define (add-line-rule! map-name line-no id-sym)
      (if (eq? map-name 'line)
          (let ((p (assv line-no line-map)))
            (if p
                (unless (memq id-sym (cdr p))
                  (set-cdr! p (cons id-sym (cdr p))))
                (set! line-map (cons (cons line-no (list id-sym)) line-map))))
          (let ((p (assv line-no next-line-map)))
            (if p
                (unless (memq id-sym (cdr p))
                  (set-cdr! p (cons id-sym (cdr p))))
                (set! next-line-map (cons (cons line-no (list id-sym)) next-line-map))))))
    (define (suppressed-by-region? line-no id-sym)
      (let ((p (assq id-sym active)))
        (and p #t)))
    ;; Track per-line snapshot of region suppressions
    (let ((region-per-line (make-vector n '())))
      (let loop ((i 0))
        (when (< i n)
          (let* ((line-no (+ i 1))
                 (parsed (lint-parse-directive-line (vector-ref lines i))))
            (when parsed
              (let ((kind (car parsed))
                    (col (cadr parsed))
                    (args (caddr parsed)))
                (cond
                  ((null? args)
                   (set! errors
                         (cons (lint-suppression-error
                                 path line-no col
                                 (string-append "suppression directive '"
                                                (symbol->string kind)
                                                "' requires at least one rule id"))
                               errors)))
                  (else
                   (for-each
                     (lambda (id-str)
                       (if (not (lint-known-rule-id? known-ids id-str))
                           (set! errors
                                 (cons (lint-suppression-error
                                         path line-no col
                                         (string-append "unknown rule id in suppression directive: "
                                                        id-str))
                                       errors))
                           (let ((id-sym (string->symbol id-str)))
                             (cond
                               ((eq? kind 'disable-line)
                                (add-line-rule! 'line line-no id-sym))
                               ((eq? kind 'disable-next-line)
                                (add-line-rule! 'next (+ line-no 1) id-sym))
                               ((eq? kind 'disable)
                                (unless (memq id-sym active)
                                  (set! active (cons id-sym active))))
                               ((eq? kind 'enable)
                                (if (memq id-sym active)
                                    (set! active (filter (lambda (x) (not (eq? x id-sym))) active))
                                    (set! errors
                                          (cons (lint-suppression-error
                                                  path line-no col
                                                  (string-append "unpaired npl-lint-enable for rule: "
                                                                 id-str))
                                                errors))))))))
                     args)))))
            (vector-set! region-per-line i active)
            (loop (+ i 1)))))
      (list region-per-line line-map next-line-map (reverse errors)))))

(define (lint-diagnostic-suppressed? d suppressions)
  (let ((id (lint-diagnostic-rule-id d)))
    (if (lint-unsuppressible-rule? id)
        #f
        (let* ((region-per-line (car suppressions))
               (line-map (cadr suppressions))
               (next-line-map (caddr suppressions))
               (line-no (lint-diagnostic-line d))
               (n (vector-length region-per-line))
               (idx (max 0 (min (- n 1) (- line-no 1)))))
          (or (and (> n 0) (memq id (vector-ref region-per-line idx)) #t)
              (let ((lp (assv line-no line-map)))
                (and lp (memq id (cdr lp)) #t))
              (let ((np (assv line-no next-line-map)))
                (and np (memq id (cdr np)) #t)))))))
