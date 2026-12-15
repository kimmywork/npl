;; (npl cli args-fold) — SRFI 37 args-fold: a program argument processor.
(define-library (npl cli args-fold)
  (export args-fold
          option
          option-names
          option-required-arg?
          option-optional-arg?
          option-processor)
  (import (scheme base)
          (only (npl string) string-index))
  (begin
    (define-record-type <option>
      (%make-option names required-arg? optional-arg? processor)
      option?
      (names option-names)
      (required-arg? option-required-arg?)
      (optional-arg? option-optional-arg?)
      (processor option-processor))

    (define (option names required-arg? optional-arg? processor)
      (unless (list? names)
        (error 'option "option names must be a list" names))
      (unless (procedure? processor)
        (error 'option "option processor must be a procedure" processor))
      (%make-option names (and required-arg? #t) (and optional-arg? #t) processor))

    (define (find-option name options)
      (let loop ((opts options))
        (cond
          ((null? opts) #f)
          ((member name (option-names (car opts))) (car opts))
          (else (loop (cdr opts))))))

    (define (args-fold args options unrecognized-option-proc operand-proc . seeds)
      (define (find-or-temp name)
        (or (find-option name options)
            (option (list name) #f #f unrecognized-option-proc)))

      ;; Consume all remaining strings as operands (after "--")
      (define (scan-operands rest seeds)
        (if (null? rest)
            (apply values seeds)
            (call-with-values
              (lambda () (apply operand-proc (car rest) seeds))
              (lambda next-seeds (scan-operands (cdr rest) next-seeds)))))

      ;; Parse a cluster of short options "-abc..." starting at index `idx`
      (define (scan-short-options str idx rest seeds)
        (let ((len (string-length str)))
          (if (>= idx len)
              (scan-args rest seeds)
              (let* ((name (string-ref str idx))
                     (opt (find-or-temp name))
                     (proc (option-processor opt))
                     (has-rest (< (+ idx 1) len)))
                (cond
                  ;; Short option takes required or optional arg and characters remain
                  ((and has-rest
                        (or (option-required-arg? opt)
                            (option-optional-arg? opt)))
                   (let ((arg (substring str (+ idx 1) len)))
                     (call-with-values
                       (lambda () (apply proc opt name arg seeds))
                       (lambda next-seeds (scan-args rest next-seeds)))))
                  ;; Short option requires arg from next argv element
                  ((and (option-required-arg? opt) (pair? rest))
                   (call-with-values
                     (lambda () (apply proc opt name (car rest) seeds))
                     (lambda next-seeds (scan-args (cdr rest) next-seeds))))
                  ;; Flag or missing optional/required arg
                  (else
                   (call-with-values
                     (lambda () (apply proc opt name #f seeds))
                     (lambda next-seeds
                       (scan-short-options str (+ idx 1) rest next-seeds)))))))))

      ;; Main left-to-right scan
      (define (scan-args args seeds)
        (if (null? args)
            (apply values seeds)
            (let* ((arg (car args))
                   (rest (cdr args))
                   (len (string-length arg)))
              (cond
                ;; "--" terminates option parsing
                ((string=? arg "--")
                 (scan-operands rest seeds))
                ;; Long option "--name" or "--name=value"
                ((and (> len 2)
                      (char=? (string-ref arg 0) #\-)
                      (char=? (string-ref arg 1) #\-))
                 (let ((eq-pos (string-index arg #\= 2)))
                   (if (and eq-pos (> eq-pos 2))
                       (let* ((name (substring arg 2 eq-pos))
                              (val (substring arg (+ eq-pos 1) len))
                              (opt (find-or-temp name)))
                         (call-with-values
                           (lambda () (apply (option-processor opt) opt name val seeds))
                           (lambda next-seeds (scan-args rest next-seeds))))
                       (let* ((name (substring arg 2 len))
                              (opt (find-or-temp name)))
                         (if (and (option-required-arg? opt) (pair? rest))
                             (call-with-values
                               (lambda ()
                                 (apply (option-processor opt) opt name (car rest) seeds))
                               (lambda next-seeds (scan-args (cdr rest) next-seeds)))
                             (call-with-values
                               (lambda ()
                                 (apply (option-processor opt) opt name #f seeds))
                               (lambda next-seeds (scan-args rest next-seeds))))))))
                ;; Short option cluster "-x..." (single "-" is an operand)
                ((and (> len 1)
                      (char=? (string-ref arg 0) #\-))
                 (scan-short-options arg 1 rest seeds))
                ;; Plain operand
                (else
                 (call-with-values
                   (lambda () (apply operand-proc arg seeds))
                   (lambda next-seeds (scan-args rest next-seeds))))))))

      (scan-args args seeds))))
