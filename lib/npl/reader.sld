;; (npl reader) — Dynamically Extensible Reader, Readtables, and #!... Directives.
;;
;; Allows registering Scheme procedures as character reader macros,
;; # dispatch macros (e.g. #j{ ... } for embedded JS-in-Scheme),
;; extensible #!... reader directives via (define-reader-directive ...),
;; or full custom datum readers scoped via (current-readtable) / (with-readtable).
(define-library (npl reader)
  (export make-readtable
          copy-readtable
          readtable?
          current-readtable
          with-readtable
          set-macro-character!
          get-macro-character
          remove-macro-character!
          set-dispatch-macro-character!
          get-dispatch-macro-character
          remove-dispatch-macro-character!
          readtable-reader
          set-readtable-reader!
          read-with-readtable
          define-reader-directive
          register-reader-directive!
          unregister-reader-directive!
          reader-directive-ref
          reader-directives
          reader-skip
          reader-state?
          reader-state-fold-case?
          reader-state-fold-case-set!
          reader-state-colon-keyword?
          reader-state-colon-keyword-set!
          reader-state-neoteric?
          reader-state-neoteric-set!
          reader-state-ref
          reader-state-set!
          port-reader-state)
  (import (scheme base)
          (scheme read)
          (scheme case-lambda)
          (scheme internal reader))
  (begin
    (define-syntax define-reader-directive
      (syntax-rules ()
        ((_ (name state port args) body ...)
         (register-reader-directive! 'name (lambda (state port args) body ...)))
        ((_ (name state port) body ...)
         (register-reader-directive! 'name (lambda (state port _args) body ...)))
        ((_ name handler)
         (register-reader-directive! 'name handler))))

    (define *readtable-param* current-readtable-parameter)

    (define (current-readtable . maybe-rt)
      (if (null? maybe-rt)
          (*readtable-param*)
          (let ((rt (car maybe-rt)))
            (unless (or (not rt) (readtable? rt))
              (error 'current-readtable "expected readtable or #f" rt))
            (*readtable-param* rt))))

    (define (readtable? x)
      (and (vector? x) (= (vector-length x) 4)
           (eq? (vector-ref x 3) 'npl-readtable)))

    (define (check-rt who rt)
      (unless (readtable? rt)
        (error who "expected a readtable" rt))
      rt)

    (define (make-readtable)
      (vector '() '() #f 'npl-readtable))

    (define (copy-readtable rt)
      (check-rt 'copy-readtable rt)
      (vector (map (lambda (p) (cons (car p) (cdr p))) (vector-ref rt 0))
              (map (lambda (p) (cons (car p) (cdr p))) (vector-ref rt 1))
              (vector-ref rt 2)
              'npl-readtable))

    (define (rt-alist-set alist ch proc)
      (let loop ((xs alist) (acc '()))
        (cond
          ((null? xs) (reverse (cons (cons ch proc) acc)))
          ((char=? (caar xs) ch)
           (append (reverse acc) (cons (cons ch proc) (cdr xs))))
          (else (loop (cdr xs) (cons (car xs) acc))))))

    (define (rt-alist-remove alist ch)
      (let loop ((xs alist) (acc '()))
        (cond
          ((null? xs) (reverse acc))
          ((char=? (caar xs) ch) (append (reverse acc) (cdr xs)))
          (else (loop (cdr xs) (cons (car xs) acc))))))

    (define (rt-alist-get alist ch)
      (let ((pair (assv ch alist)))
        (and pair (cdr pair))))

    (define (set-macro-character! rt ch proc)
      (check-rt 'set-macro-character! rt)
      (unless (char? ch) (error 'set-macro-character! "expected char" ch))
      (unless (procedure? proc) (error 'set-macro-character! "expected procedure" proc))
      (vector-set! rt 0 (rt-alist-set (vector-ref rt 0) ch proc)))

    (define (get-macro-character rt ch)
      (check-rt 'get-macro-character rt)
      (unless (char? ch) (error 'get-macro-character "expected char" ch))
      (rt-alist-get (vector-ref rt 0) ch))

    (define (remove-macro-character! rt ch)
      (check-rt 'remove-macro-character! rt)
      (unless (char? ch) (error 'remove-macro-character! "expected char" ch))
      (vector-set! rt 0 (rt-alist-remove (vector-ref rt 0) ch)))

    (define (set-dispatch-macro-character! rt ch proc)
      (check-rt 'set-dispatch-macro-character! rt)
      (unless (char? ch) (error 'set-dispatch-macro-character! "expected char" ch))
      (unless (procedure? proc) (error 'set-dispatch-macro-character! "expected procedure" proc))
      (vector-set! rt 1 (rt-alist-set (vector-ref rt 1) ch proc)))

    (define (get-dispatch-macro-character rt ch)
      (check-rt 'get-dispatch-macro-character rt)
      (unless (char? ch) (error 'get-dispatch-macro-character "expected char" ch))
      (rt-alist-get (vector-ref rt 1) ch))

    (define (remove-dispatch-macro-character! rt ch)
      (check-rt 'remove-dispatch-macro-character! rt)
      (unless (char? ch) (error 'remove-dispatch-macro-character! "expected char" ch))
      (vector-set! rt 1 (rt-alist-remove (vector-ref rt 1) ch)))

    (define (readtable-reader rt)
      (check-rt 'readtable-reader rt)
      (vector-ref rt 2))

    (define (set-readtable-reader! rt proc-or-false)
      (check-rt 'set-readtable-reader! rt)
      (unless (or (not proc-or-false) (procedure? proc-or-false))
        (error 'set-readtable-reader! "expected procedure or #f" proc-or-false))
      (vector-set! rt 2 proc-or-false))

    (define (with-readtable rt thunk)
      (unless (or (not rt) (readtable? rt))
        (error 'with-readtable "expected readtable or #f" rt))
      (parameterize ((*readtable-param* rt))
        (thunk)))

    (define read-with-readtable
      (case-lambda
        ((rt) (read-with-readtable rt (current-input-port)))
        ((rt port)
         (with-readtable rt (lambda () (read port))))))))
