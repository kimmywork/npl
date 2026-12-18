; Deterministic, bijective module symbol mangling (P1.1).
;
; Every library key (e.g. "npl/http" or "srfi/18") maps to a load-order-
; independent module identifier using length-prefixed sanitized segments:
;
;   (npl http)    -> M3_npl4_http        prefix: npl__M3_npl4_http__
;   (srfi 18)     -> M4_srfi2_18         prefix: npl__M4_srfi2_18__
;   (a b_c)       -> M1_a5_b_5fc         prefix: npl__M1_a5_b_5fc__
;   (a_b c)       -> M5_a_5fb1_c         prefix: npl__M5_a_5fb1_c__
;
; Because `sanitize` escapes every non-alphanumeric byte
; (including `_` -> `_5f`), no sanitized segment contains `__`, and the
; `<len>_` prefix unambiguously bounds segments even when they start with
; digits (such as SRFI numbers).

; ASCII byte classification for C/QBE symbol mangling (strictly ASCII, not
; Unicode char-alphabetic?).
(define (ascii-digit? c) (if (< 47 c) (< c 58) #f))
(define (ascii-upper? c) (if (< 64 c) (< c 91) #f))
(define (ascii-lower? c) (if (< 96 c) (< c 123) #f))

(define (sanitize-hex-digits n acc)
  (string-append (number->radix-string n 16) acc))

(define (sanitize-escape c)
  (if (< c 256)
      (string-append (if (< c 16) "_0" "_") (number->radix-string c 16))
      (string-append "_u" (number->radix-string c 16) "_")))

; QBE-safe and injective: ASCII letters and digits are kept, every other byte
; (including _) becomes _XX in hex, so distinct names never share a symbol.
(define (sanitize s i out)
  (let ((n (string-length s)))
    (let loop ((idx i) (pieces (if (= (string-length out) 0) '() (cons out '()))))
      (if (< idx n)
          (let ((c (string-byte-ref s idx)))
            (loop (+ idx 1)
                  (cons (if (or (ascii-digit? c) (ascii-upper? c) (ascii-lower? c))
                            (int->string c)
                            (sanitize-escape c))
                        pieces)))
          (apply string-append (reverse pieces))))))

(define MANGLE-LIB-PREFIX "npl__M")

(define (mangle-has-prefix? text prefix)
  (let ((plen (string-length prefix)))
    (if (< (string-length text) plen)
        #f
        (string=? prefix (substring text 0 plen)))))

(define (mangle-library-symbol? name)
  (mangle-has-prefix? name MANGLE-LIB-PREFIX))

(define (mangle-segment segment)
  (let ((encoded (sanitize segment 0 "")))
    (string-append
      (number->string (string-length encoded))
      (string-append "_" encoded))))

; Split a "/"-separated library key into length-prefixed mangled segments.
(define (mangle-library-key-segments key index start out)
  (if (= index (string-length key))
      (string-append out (mangle-segment (substring key start index)))
      (if (= (string-byte-ref key index) 47)
          (mangle-library-key-segments
            key (+ index 1) (+ index 1)
            (string-append out (mangle-segment (substring key start index))))
          (mangle-library-key-segments key (+ index 1) start out))))

; Canonical module ID without surrounding delimiters, e.g. "M3_npl4_http".
(define (mangle-library-key-id key)
  (string-append "M" (mangle-library-key-segments key 0 0 "")))

; Prefix attached to every definition emitted for the library key.
(define (mangle-library-prefix key)
  (string-append "npl__"
    (string-append (mangle-library-key-id key) "__")))

; Module-level idempotent initializer and guard symbol names.
(define (mangle-library-init-name key)
  (string-append "npl__init__" (mangle-library-key-id key)))

(define (mangle-library-inited-name key)
  (string-append "npl__inited__" (mangle-library-key-id key)))

; Deterministic private initializer name within a single library.
(define (mangle-library-private-init prefix seq)
  (string-append prefix
    (string-append "init_" (number->string seq))))

; Preserve already-mangled library symbols (npl__M...) without double-escaping
; underscores; only non-[A-Za-z0-9_] bytes (e.g. $arity suffix) are escaped.
; Plain top-level symbols still go through `sanitize` (which escapes `_` to
; `_5f`), so they can never collide with a `npl__M` symbol.
(define (mangle-keep-underscores s i out)
  (let ((n (string-length s)))
    (let loop ((idx i) (pieces (if (= (string-length out) 0) '() (cons out '()))))
      (if (< idx n)
          (let ((c (string-byte-ref s idx)))
            (loop (+ idx 1)
                  (cons (if (or (ascii-digit? c) (ascii-upper? c) (ascii-lower? c) (= c 95))
                            (int->string c)
                            (sanitize-escape c))
                        pieces)))
          (apply string-append (reverse pieces))))))

(define (mangle-backend-ident nm)
  (if (mangle-library-symbol? nm)
      (mangle-keep-underscores nm 0 "")
      (sanitize nm 0 "")))
