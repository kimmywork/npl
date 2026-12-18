; (scheme base) core data-structure primitive wrappers with Scheme-level
; validation and CPS exception propagation (Issue #41 item 3).
;
; Both AOT compiled code (nplc) and the evaluator (npli) execute these
; wrappers, keeping validation and R7RS error construction in Scheme rather
; than relying on C runtime longjmp (npl_primitive_error).
;
; Note: car, cdr, vector-length, and vector-ref stay bound to their
; (npl internal primitive) entries because nplc already inlines their fast
; paths and propagates errors via npl_*_status + npl_raise_record (no C
; longjmp) in lib/npl/compiler/backend/inline.scm.

(define (valid-index? i len)
  (and (exact-integer? i)
       (integer-less-equal 0 i)
       (integer-less i len)))

(define (valid-byte? b)
  (and (exact-integer? b)
       (integer-less-equal 0 b)
       (integer-less-equal b 255)))

; ---------------- pairs ----------------

(define (set-car! p v)
  (if (pair? p)
      (raw-set-car! p v)
      (argument-error "set-car!" "expected a pair" p)))

(define (set-cdr! p v)
  (if (pair? p)
      (raw-set-cdr! p v)
      (argument-error "set-cdr!" "expected a pair" p)))

; ---------------- vectors ----------------

(define (vector-set! v i val)
  (cond
    ((not (vector? v))
     (argument-error "vector-set!" "expected a vector" v))
    ((not (valid-index? i (vector-length v)))
     (argument-error "vector-set!" "index out of range" i))
    (else (raw-vector-set! v i val))))

(define (list->vector xs)
  (if (list? xs)
      (raw-list->vector xs)
      (argument-error "list->vector" "expected a proper list" xs)))

; ---------------- bytevectors ----------------

(define (bytevector-length bv)
  (if (bytevector? bv)
      (raw-bytevector-length bv)
      (argument-error "bytevector-length" "expected a bytevector" bv)))

(define (bytevector-u8-ref bv i)
  (cond
    ((not (bytevector? bv))
     (argument-error "bytevector-u8-ref" "expected a bytevector" bv))
    ((not (valid-index? i (raw-bytevector-length bv)))
     (argument-error "bytevector-u8-ref" "index out of range" i))
    (else (raw-bytevector-u8-ref bv i))))

(define (bytevector-u8-set! bv i b)
  (cond
    ((not (bytevector? bv))
     (argument-error "bytevector-u8-set!" "expected a bytevector" bv))
    ((not (valid-index? i (raw-bytevector-length bv)))
     (argument-error "bytevector-u8-set!" "index out of range" i))
    ((not (valid-byte? b))
     (argument-error "bytevector-u8-set!" "expected an exact integer in 0..255" b))
    (else (raw-bytevector-u8-set! bv i b))))

; ---------------- strings ----------------

(define (string-length s)
  (if (string? s)
      (raw-string-length s)
      (argument-error "string-length" "expected a string" s)))

(define (string-ref s i)
  (cond
    ((not (string? s))
     (argument-error "string-ref" "expected a string" s))
    ((not (valid-index? i (raw-string-length s)))
     (argument-error "string-ref" "index out of range" i))
    (else (raw-string-ref s i))))

(define (string-set! s i c)
  (cond
    ((not (string? s))
     (argument-error "string-set!" "expected a string" s))
    ((not (valid-index? i (raw-string-length s)))
     (argument-error "string-set!" "index out of range" i))
    ((not (char? c))
     (argument-error "string-set!" "expected a character" c))
    (else (raw-string-set! s i c))))

(define (substring s start end)
  (cond
    ((not (string? s))
     (argument-error "substring" "expected a string" s))
    ((not (and (exact-integer? start) (exact-integer? end)
               (integer-less-equal 0 start)
               (integer-less-equal start end)
               (integer-less-equal end (raw-string-length s))))
     (argument-error "substring" "index out of range" (list start end)))
    (else (raw-substring s start end))))

; ---------------- characters & symbols ----------------

(define (char->integer c)
  (if (char? c)
      (raw-char->integer c)
      (argument-error "char->integer" "expected a character" c)))

(define (integer->char n)
  (if (and (exact-integer? n)
           (integer-less-equal 0 n)
           (integer-less-equal n #x10FFFF)
           (not (and (integer-less-equal #xD800 n)
                     (integer-less-equal n #xDFFF))))
      (raw-integer->char n)
      (argument-error "integer->char" "expected a Unicode scalar value" n)))

(define (symbol->string s)
  (if (symbol? s)
      (raw-symbol->string s)
      (argument-error "symbol->string" "expected a symbol" s)))

(define (string->symbol s)
  (if (string? s)
      (raw-string->symbol s)
      (argument-error "string->symbol" "expected a string" s)))
