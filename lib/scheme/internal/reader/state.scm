; Per-port reader state, active readtable parameter, and extensible
; #!... reader directive registry for (scheme internal reader).

(define (ascii-downcase-char ch)
  (let ((cp (char->integer ch)))
    (if (and (>= cp 65) (<= cp 90))
        (integer->char (+ cp 32))
        ch)))

(define (ascii-downcase-string s)
  (let* ((n (string-length s))
         (out (make-string n)))
    (do ((i 0 (+ i 1))) ((= i n) out)
      (string-set! out i (ascii-downcase-char (string-ref s i))))))

(define *backslash-char* #\\)
(define *unspecified-sentinel* (if #f #f))
(define *reader-skip-sentinel* (list 'reader-skip))

(define (reader-skip) *reader-skip-sentinel*)

(define (reader-skip-value? v)
  (or (eq? v *reader-skip-sentinel*)
      (eq? v *unspecified-sentinel*)))

(define (raise-read-error msg)
  (raise (npl_make_record 'npl-error-object 'read msg '())))

(define current-readtable-parameter (make-parameter #f))

(define (reader-active-readtable)
  (let ((rt (current-readtable-parameter)))
    (if (and (vector? rt) (>= (vector-length rt) 3))
        rt
        #f)))

(define-record-type <reader-state>
  (%make-reader-state fold-case? colon-keyword? neoteric? props)
  reader-state?
  (fold-case? reader-state-fold-case? reader-state-fold-case-set!)
  (colon-keyword? reader-state-colon-keyword? reader-state-colon-keyword-set!)
  (neoteric? reader-state-neoteric? reader-state-neoteric-set!)
  (props %reader-state-props %reader-state-props-set!))

(define (make-reader-state)
  (%make-reader-state #f #f #f '()))

(define (reader-state-ref st key . maybe-default)
  (let ((hit (assq key (%reader-state-props st))))
    (cond
      (hit (cdr hit))
      ((pair? maybe-default) (car maybe-default))
      (else #f))))

(define (reader-state-set! st key val)
  (let ((hit (assq key (%reader-state-props st))))
    (if hit
        (set-cdr! hit val)
        (%reader-state-props-set! st (cons (cons key val) (%reader-state-props st))))))

; Per-port reader state is stored directly on the port object (traced by GC)
; so discarded ports are collected automatically without leaking memory and
; lookups are O(1) and thread-safe per port.
(define *default-reader-state* (make-reader-state))

(define (port-reader-state port)
  (unless (input-port? port)
    (error 'port-reader-state "expected input port" port))
  (let ((st (npl_port_reader_state port)))
    (if (reader-state? st)
        st
        (let ((fresh (make-reader-state)))
          (npl_port_reader_state_set port fresh)
          fresh))))

(define (port-reader-state-ro port)
  (let ((st (npl_port_reader_state port)))
    (if (reader-state? st) st *default-reader-state*)))

; ---- Extensible Reader Directive Registry ----
; Directives are keyed by lowercase symbol name.
; Handler signature: (handler state port args)
;   - state: mutable <reader-state> for the current port
;   - port:  current input port
;   - args:  list of argument datums (empty '() for bare #!name)
; Return value: (reader-skip) or unspecified to continue reading the next datum;
; any other value is returned directly as the read datum.

(define *reader-directives* '())

(define (normalize-directive-name name who)
  (cond
    ((symbol? name) (string->symbol (ascii-downcase-string (symbol->string name))))
    ((string? name) (string->symbol (ascii-downcase-string name)))
    (else (error who "expected directive name symbol or string" name))))

(define (register-reader-directive! name handler)
  (unless (procedure? handler)
    (error 'register-reader-directive! "expected procedure" handler))
  (let* ((key (normalize-directive-name name 'register-reader-directive!))
         (hit (assq key *reader-directives*)))
    (if hit
        (set-cdr! hit handler)
        (set! *reader-directives* (cons (cons key handler) *reader-directives*)))
    key))

(define (unregister-reader-directive! name)
  (let ((key (normalize-directive-name name 'unregister-reader-directive!)))
    (set! *reader-directives*
          (let loop ((xs *reader-directives*) (acc '()))
            (cond
              ((null? xs) (reverse acc))
              ((eq? (caar xs) key) (loop (cdr xs) acc))
              (else (loop (cdr xs) (cons (car xs) acc))))))))

(define (reader-directive-ref name)
  (let* ((key (normalize-directive-name name 'reader-directive-ref))
         (hit (assq key *reader-directives*)))
    (and hit (cdr hit))))

(define (reader-directives)
  (map car *reader-directives*))

; Register built-in R7RS / NPL reader directives through the same registry.
(define (check-no-directive-args name args)
  (unless (null? args)
    (raise-read-error
      (string-append "directive #!" name " takes no arguments"))))

(register-reader-directive! 'fold-case
  (lambda (st port args)
    (check-no-directive-args "fold-case" args)
    (reader-state-fold-case-set! st #t)
    (reader-skip)))

(register-reader-directive! 'no-fold-case
  (lambda (st port args)
    (check-no-directive-args "no-fold-case" args)
    (reader-state-fold-case-set! st #f)
    (reader-skip)))

(register-reader-directive! 'colon-keyword
  (lambda (st port args)
    (check-no-directive-args "colon-keyword" args)
    (reader-state-colon-keyword-set! st #t)
    (reader-skip)))

(register-reader-directive! 'no-colon-keyword
  (lambda (st port args)
    (check-no-directive-args "no-colon-keyword" args)
    (reader-state-colon-keyword-set! st #f)
    (reader-skip)))

(register-reader-directive! 'srfi-88
  (lambda (st port args)
    (check-no-directive-args "srfi-88" args)
    (reader-state-colon-keyword-set! st #t)
    (reader-skip)))

(register-reader-directive! 'curly-infix
  (lambda (st port args)
    (cond
      ((null? args)
       (reader-state-neoteric-set! st #t))
      ((and (null? (cdr args)) (eq? (car args) 'neoteric))
       (reader-state-neoteric-set! st #t))
      ((and (null? (cdr args)) (eq? (car args) 'no-neoteric))
       (reader-state-neoteric-set! st #f))
      (else
       (raise-read-error "unknown #!(curly-infix ...) option")))
    (reader-skip)))

(register-reader-directive! 'no-curly-infix
  (lambda (st port args)
    (check-no-directive-args "no-curly-infix" args)
    (reader-state-neoteric-set! st #f)
    (reader-skip)))

(define-record-type <read-ctx>
  (%make-read-ctx port state rt labels has-placeholder? in-directive? last-dotted? buf)
  read-ctx?
  (port ctx-port)
  (state ctx-state ctx-state-set!)
  (rt ctx-rt ctx-rt-set!)
  (labels ctx-labels ctx-labels-set!)
  (has-placeholder? ctx-has-placeholder? ctx-has-placeholder-set!)
  (in-directive? ctx-in-directive?)
  (last-dotted? ctx-last-dotted? ctx-last-dotted-set!)
  (buf ctx-buf ctx-buf-set!))

