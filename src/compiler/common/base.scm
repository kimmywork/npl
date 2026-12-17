; Shared compiler state, list helpers, and QBE name sanitization.
; Uses (scheme base) procedures (reverse, member, assoc, equal?,
; number->radix-string) imported by (scheme internal frontend).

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

(define (and2 a b) (if a b #f))
(define (or2 a b) (if a #t b))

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
  (equal? left right))

(define DATUM-SYMBOL-TAG '(_datum_symbol_tag_))

(define (pair-shape? x) (pair? x))

(define (sym-atom? x)
  (if (pair-shape? x)
      (if (number? (car x)) (= (car x) 100) #f)
      #f))

(define (str-atom? x)
  (if (pair-shape? x)
      (if (number? (car x)) (= (car x) 101) #f)
      #f))

(define DATUM-KEYWORD-TAG '(_datum_keyword_tag_))
(define DATUM-STRING-TAG '(_datum_string_tag_))
(define DATUM-CHAR-TAG '(_datum_char_tag_))
(define DATUM-VECTOR-TAG '(_datum_vector_tag_))
(define DATUM-BYTEVECTOR-TAG '(_datum_bytevector_tag_))
(define DATUM-TRUE-TAG '(_datum_true_tag_))
(define DATUM-FALSE-TAG '(_datum_false_tag_))

(define (datum-tagged? value tag)
  (if (pair-shape? value) (eq? (car value) tag) #f))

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

(define (datum-symbol name) (cons DATUM-SYMBOL-TAG name))
(define (datum-keyword name) (cons DATUM-KEYWORD-TAG name))
(define (datum-string text) (cons DATUM-STRING-TAG text))
(define (datum-char code) (cons DATUM-CHAR-TAG code))
(define (datum-vector items) (cons DATUM-VECTOR-TAG items))
(define (datum-bytevector items) (cons DATUM-BYTEVECTOR-TAG items))
(define (datum-true) (cons DATUM-TRUE-TAG ()))
(define (datum-false) (cons DATUM-FALSE-TAG ()))

(define (datum-symbol? value) (datum-tagged? value DATUM-SYMBOL-TAG))
(define (datum-keyword? value) (datum-tagged? value DATUM-KEYWORD-TAG))
(define (datum-string? value) (datum-tagged? value DATUM-STRING-TAG))
(define (datum-char? value) (datum-tagged? value DATUM-CHAR-TAG))
(define (datum-vector? value) (datum-tagged? value DATUM-VECTOR-TAG))
(define (datum-bytevector? value)
  (datum-tagged? value DATUM-BYTEVECTOR-TAG))
(define (datum-true? value) (datum-tagged? value DATUM-TRUE-TAG))
(define (datum-false? value) (datum-tagged? value DATUM-FALSE-TAG))

(define (datum-symbol-name value) (cdr value))
(define (datum-keyword-name value) (cdr value))
(define (datum-string-text value) (cdr value))
(define (datum-char-code value) (cdr value))
(define (datum-vector-items value) (cdr value))
(define (datum-bytevector-items value) (cdr value))

; ASCII byte classification for C/QBE symbol mangling (strictly ASCII, not
; Unicode char-alphabetic?).
(define (ascii-digit? c) (if (< 47 c) (< c 58) #f))
(define (ascii-upper? c) (if (< 64 c) (< c 91) #f))
(define (ascii-lower? c) (if (< 96 c) (< c 123) #f))

; QBE-safe and injective: ASCII letters and digits are kept, every other byte
; (including _) becomes _XX in hex, so distinct names never share a symbol.
(define (sanitize s i out)
  (if (< i (string-length s))
      (let ((c (string-byte-ref s i)))
        (if (or (ascii-digit? c) (ascii-upper? c) (ascii-lower? c))
            (sanitize s (+ i 1) (string-append out (int->string c)))
            (sanitize s (+ i 1) (string-append out (sanitize-escape c)))))
      out))

(define (sanitize-hex-digits n acc)
  (string-append (number->radix-string n 16) acc))

(define (sanitize-escape c)
  (if (< c 256)
      (string-append (if (< c 16) "_0" "_") (number->radix-string c 16))
      (string-append "_u" (number->radix-string c 16) "_")))
