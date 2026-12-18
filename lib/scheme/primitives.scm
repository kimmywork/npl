; (scheme base) core data-structure primitive wrappers with Scheme-level
; validation and CPS exception propagation (Issue #41 item 3).
;
; Both AOT compiled code (nplc) and the evaluator (npli) execute these
; wrappers, keeping validation and R7RS error construction in Scheme rather
; than relying on C runtime longjmp (npl_primitive_error).
;
; Validation uses npl_integer_p + raw-less-equal / raw-less (which nplc
; inlines to fixnum comparisons without allocating variadic rest lists) so
; hot loops stay fast.
;
; Note: car, cdr, vector-length, and vector-ref stay bound to their
; (npl internal primitive) entries because nplc already inlines their fast
; paths and propagates errors via npl_*_status + npl_raise_record (no C
; longjmp) in lib/npl/compiler/backend/inline.scm.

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
  (if (vector? v)
      (if (and (npl_integer_p i)
               (raw-less-equal 0 i)
               (raw-less i (vector-length v)))
          (raw-vector-set! v i val)
          (argument-error "vector-set!" "index out of range" i))
      (argument-error "vector-set!" "expected a vector" v)))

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
  (if (bytevector? bv)
      (if (and (npl_integer_p i)
               (raw-less-equal 0 i)
               (raw-less i (raw-bytevector-length bv)))
          (raw-bytevector-u8-ref bv i)
          (argument-error "bytevector-u8-ref" "index out of range" i))
      (argument-error "bytevector-u8-ref" "expected a bytevector" bv)))

(define (bytevector-u8-set! bv i b)
  (if (bytevector? bv)
      (if (and (npl_integer_p i)
               (raw-less-equal 0 i)
               (raw-less i (raw-bytevector-length bv)))
          (if (and (npl_integer_p b)
                   (raw-less-equal 0 b)
                   (raw-less-equal b 255))
              (raw-bytevector-u8-set! bv i b)
              (argument-error "bytevector-u8-set!" "expected a byte" b))
          (argument-error "bytevector-u8-set!" "index out of range" i))
      (argument-error "bytevector-u8-set!" "expected a bytevector" bv)))

; ---------------- strings ----------------

(define (string-length s)
  (if (string? s)
      (raw-string-length s)
      (argument-error "string-length" "expected a string" s)))

(define (string-ref s i)
  (if (string? s)
      (if (and (npl_integer_p i)
               (raw-less-equal 0 i)
               (raw-less i (raw-string-length s)))
          (raw-string-ref s i)
          (argument-error "string-ref" "index out of range" i))
      (argument-error "string-ref" "expected a string" s)))

(define (string-set! s i c)
  (if (string? s)
      (if (and (npl_integer_p i)
               (raw-less-equal 0 i)
               (raw-less i (raw-string-length s)))
          (if (char? c)
              (raw-string-set! s i c)
              (argument-error "string-set!" "expected a character" c))
          (argument-error "string-set!" "index out of range" i))
      (argument-error "string-set!" "expected a string" s)))

(define (substring s start end)
  (if (string? s)
      (if (and (npl_integer_p start)
               (npl_integer_p end)
               (raw-less-equal 0 start)
               (raw-less-equal start end)
               (raw-less-equal end (raw-string-length s)))
          (raw-substring s start end)
          (argument-error "substring" "index out of range" (list start end)))
      (argument-error "substring" "expected a string" s)))

; ---------------- characters & symbols ----------------

(define (char->integer c)
  (if (char? c)
      (raw-char->integer c)
      (argument-error "char->integer" "expected a character" c)))

(define (integer->char n)
  (if (and (npl_integer_p n)
           (raw-less-equal 0 n)
           (raw-less-equal n #x10FFFF)
           (not (and (raw-less-equal #xD800 n)
                     (raw-less-equal n #xDFFF))))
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
