; Shared frontend mutable cells, error handler, display names, and list helpers.
; Uses (scheme base) procedures (reverse, member, assoc, equal?) imported by
; (scheme internal frontend).

(define (cell v) (cons v ()))
(define (cell-get c) (car c))
(define (cell-set! c v) (set-car! c v))

(define FRONTEND-ERROR-HANDLER (cell ()))

(define (with-frontend-error-handler handler thunk)
  (let ((previous (cell-get FRONTEND-ERROR-HANDLER)))
    (dynamic-wind
      (lambda () (cell-set! FRONTEND-ERROR-HANDLER handler))
      thunk
      (lambda () (cell-set! FRONTEND-ERROR-HANDLER previous)))))

(define (fatal msg)
  (if (null? (cell-get FRONTEND-ERROR-HANDLER))
      (begin
        (display "nplc: " (current-error-port))
        (display msg (current-error-port))
        (newline (current-error-port))
        (exit 21))
      ((cell-get FRONTEND-ERROR-HANDLER) msg)))

(define (rev lst) (reverse lst))

(define (rev-into lst acc) (append (reverse lst) acc))

; Shared list lookups for the frontend's string-keyed tables; one copy keeps
; the many registries (structs, macros, syntax environments) consistent.
(define (string-member? name names)
  (if (member name names string=?) #t #f))

; The (key . value) entry for KEY, or () when absent.
(define (string-assoc key entries)
  (let ((hit (assoc key entries string=?)))
    (if hit hit ())))

(define (string-assoc-value key entries)
  (let ((hit (assoc key entries string=?)))
    (if hit (cdr hit) #f)))

(define (assoc-string? key entries)
  (if (assoc key entries string=?) #t #f))

(define (number-list=? left right)
  (cond
    ((null? left) (null? right))
    ((null? right) #f)
    ((= (car left) (car right)) (number-list=? (cdr left) (cdr right)))
    (else #f)))

; Emitted local names are hygienically renamed; procedure printing wants the
; source name.  The expander records each rename here.
(define DISPLAY-NAMES (cell ()))

(define (record-display-name emitted source)
  (cell-set! DISPLAY-NAMES
             (cons (cons emitted source) (cell-get DISPLAY-NAMES)))
  emitted)

(define (display-name-of emitted)
  (let ((hit (assoc emitted (cell-get DISPLAY-NAMES) string=?)))
    (if hit (cdr hit) emitted)))
