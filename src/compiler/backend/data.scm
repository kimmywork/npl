; Static datum and literal data emission.

; ---------------- static data ----------------

(define DATUM-OBJS (cell (npl_make_hash_table 0 #f #f 0)))

;; Static string and symbol boxes (runtime/string.c layout): narrow (one
;; byte per character) unless a character is above 255, then wide (32-bit
;; code points, flag NPL_FLAG_WIDE = 2). Header: tag, flags, length,
;; capacity; then the characters and a terminating zero unit.
;; Character data as ", b 40, b 100, ..." (unit b) or ", w ..." (unit w).
;; Built by halving, so a text of n characters is copied O(n log n) times;
;; right-nested string-append copied the rest of the text at every character
;; (O(n^2)), which dominated self-compile once the derived syntax source
;; reached tens of thousands of characters.
(define (data-units-run unit text from to)
  (if (= from to)
      ""
      (string-append ", " unit " "
        (number->string (string-byte-ref text from))
        (data-units-run unit text (+ from 1) to))))

(define (data-units unit text from to)
  (if (<= (- to from) 8)
      (data-units-run unit text from to)
      (let ((mid (+ from (npl_number_quotient (- to from) 2))))
        (string-append (data-units unit text from mid)
                       (data-units unit text mid to)))))

(define (byte-data text index)
  (data-units "b" text index (string-length text)))

(define (word-data text index)
  (data-units "w" text index (string-length text)))

(define (wide-text? text index)
  (if (= index (string-length text))
      #f
      (if (> (string-byte-ref text index) 255)
          #t
          (wide-text? text (+ index 1)))))

; "$label = { ... }" for a static box; tag 1 string, 3 symbol; flags 1 for
; literal strings, 0 for symbols. The capacity word is length + 1 (static
; boxes are immutable, so the runtime never reads it).
(define (static-text-box lab tag flags text)
  (let ((wide (wide-text? text 0)))
    (string-append lab " = align 8 { w " (number->string tag)
      (string-append ", w " (number->string (if wide (+ flags 2) flags))
        (string-append ", w " (number->string (string-length text))
          (string-append ", w " (number->string (+ 1 (string-length text)))
            (if wide
                (string-append (word-data text 0) ", w 0 }")
                (string-append (byte-data text 0) ", b 0 }"))))))))

(define (static-text-data lab tag flags text)
  (string-append "data " (static-text-box lab tag flags text)))

(define (sym-slot-label lab)
  (string-append lab "_val"))

(define (record-sym-patch! target-lab offset sym-lab)
  (cell-set! STATIC-SYM-PATCHES
    (cons (cons target-lab (cons offset (sym-slot-label sym-lab)))
          (cell-get STATIC-SYM-PATCHES))))

(define (sym-ref-op lab)
  (let ((val (new-tmp)))
    (func-line (string-append val " =l loadl " (sym-slot-label lab)))
    val))

(define (intern-sym nm)
  (let ((found (npl_hash_table_ref (cell-get SYMS-TABLE) nm "")))
    (if (> (string-length found) 0)
        found
        (begin
          (cell-set! DATAN (+ 1 (cell-get DATAN)))
          (let ((lab (string-append "$sym_" (number->string (cell-get DATAN)))))
            (npl_hash_table_set (cell-get SYMS-TABLE) nm lab)
            (cell-set! SYMS (cons (cons nm lab) (cell-get SYMS)))
            (data-line (static-text-data lab 3 129 nm))
            (data-line (string-append (sym-slot-label lab) " = align 8 { l " lab "+5 }"))
            lab)))))

(define (intern-keyword nm)
  (let ((found (npl_hash_table_ref (cell-get KEYWORDS-TABLE) nm "")))
    (if (> (string-length found) 0)
        found
        (begin
          (cell-set! DATAN (+ 1 (cell-get DATAN)))
          (let ((lab (string-append "$kw_" (number->string (cell-get DATAN)))))
            (npl_hash_table_set (cell-get KEYWORDS-TABLE) nm lab)
            (cell-set! KEYWORDS (cons (cons nm lab) (cell-get KEYWORDS)))
            (data-line (static-text-data lab 34 129 nm))
            (data-line (string-append (sym-slot-label lab) " = align 8 { l " lab "+5 }"))
            lab)))))

(define (fresh-string-label text)
  (cell-set! DATAN (+ 1 (cell-get DATAN)))
  (let ((lab (string-append "$s_" (number->string (cell-get DATAN)))))
    ; flags 129 = NPL_FLAG_LITERAL | NPL_FLAG_STATIC
    (data-line (static-text-data lab 1 129 text))
    lab))

(define (fresh-string-op text)
  (label-ref-op (fresh-string-label text)))

(define (label-constant lab)
  (string-append lab "+5"))

(define (label-ref-op lab)
  (let ((address (new-tmp)))
    (func-line (string-append address " =l copy " lab))
    (let ((tagged (new-tmp)))
      (func-line (string-append tagged " =l add " address ", 5"))
      tagged)))

(define (pair-label-constant lab)
  (string-append lab "+1"))

(define (pair-label-ref-op lab)
  (let ((address (new-tmp)))
    (func-line (string-append address " =l copy " lab))
    (let ((tagged (new-tmp)))
      (func-line (string-append tagged " =l add " address ", 1"))
      tagged)))

; One static BOX_CLOSURE (tag 4, NPL_FLAG_LITERAL 1) per top-level function
; or primitive value so value references allocate zero heap closures and
; preserve R7RS eq?/eqv? procedure identity.
(define (intern-static-closure key fn-symbol arity display-name primitive?)
  (let ((existing (npl_hash_table_ref (cell-get STATIC-CLOSURES) key "")))
    (if (> (string-length existing) 0)
        existing
        (begin
          (cell-set! DATAN (+ 1 (cell-get DATAN)))
          (let ((lab (string-append "$cl_" (number->string (cell-get DATAN))))
                (name-lab (intern-sym display-name))
                (flags (if primitive? "385" "129")))
            (npl_hash_table_set (cell-get STATIC-CLOSURES) key lab)
            (data-line
              (string-append lab " = align 8 { w 4, w " flags ", l $" fn-symbol
                             ", l 2, l " (number->string arity)
                             ", l 0, l 0, l " (label-constant name-lab) " }"))
            (record-sym-patch! lab 48 name-lab)
            lab)))))

(define (datum-object-label table object)
  (npl_hash_table_ref table object ""))

(define (walk-datum d)
  (cond
    ((null? d) "2")
    ((number? d) (integer-literal-op d #f))
    ((datum-symbol? d) (sym-ref-op (intern-sym (datum-symbol-name d))))
    ((datum-keyword? d) (sym-ref-op (intern-keyword (datum-keyword-name d))))
    ((datum-string? d) (fresh-string-op (datum-string-text d)))
    ((datum-char? d)
     (number->string (+ (* (datum-char-code d) 256) 14)))
    ((datum-vector? d) (label-ref-op (ensure-static-vector d)))
    ((datum-bytevector? d)
     (label-ref-op (ensure-static-bytevector d)))
    ((datum-true? d) "6")
    ((datum-false? d) "10")
    ((pair-shape? d)
     (let ((known (datum-object-label (cell-get DATUM-OBJS) d)))
       (if (> (string-length known) 0)
           (pair-label-ref-op known)
           (build-static-pair d))))
    (else
      (begin
        (display "nplc: bad datum: " (current-error-port))
        (display d (current-error-port))
        (newline (current-error-port))
        (fatal "bad datum")))))

(define (walk-boxed d)
  (case (car d)
    ((100) (sym-ref-op (intern-sym (cdr d))))
    ((205) (sym-ref-op (intern-keyword (cdr d))))
    ((101) (fresh-string-op (cdr d)))
    ((102) (number->string (+ (* (cdr d) 256) 14)))
    ((103) (label-ref-op (ensure-static-vector d)))
    ((104) (label-ref-op (ensure-static-bytevector d)))
    ((106) "6")
    ((107) "10")
    (else (build-static-pair d))))

(define (walk-static-datum datum)
  (cond
    ((null? datum) "2")
    ((number? datum) (integer-literal-op datum #t))
    ((datum-symbol? datum)
     (label-constant (intern-sym (datum-symbol-name datum))))
    ((datum-keyword? datum)
     (label-constant (intern-keyword (datum-keyword-name datum))))
    ((datum-string? datum)
     (label-constant (fresh-string-label (datum-string-text datum))))
    ((datum-char? datum)
     (number->string (+ (* (datum-char-code datum) 256) 14)))
    ((datum-vector? datum)
     (label-constant (ensure-static-vector datum)))
    ((datum-bytevector? datum)
     (label-constant (ensure-static-bytevector datum)))
    ((datum-true? datum) "6")
    ((datum-false? datum) "10")
    ((pair-shape? datum)
     (let ((known (datum-object-label (cell-get DATUM-OBJS) datum)))
       (if (> (string-length known) 0)
           (pair-label-constant known)
           (pair-label-constant (ensure-static-pair datum)))))
    (else
      (begin
        (display "nplc: bad static datum: " (current-error-port))
        (display datum (current-error-port))
        (newline (current-error-port))
        (fatal "bad static datum")))))

(define (join-data-pairs pieces)
  (if (null? pieces)
      ()
      (if (null? (cdr pieces))
          pieces
          (cons (string-append (car pieces) (car (cdr pieces)))
                (join-data-pairs (cdr (cdr pieces)))))))

(define (join-data-pieces pieces)
  (if (null? pieces)
      ""
      (if (null? (cdr pieces))
          (car pieces)
          (join-data-pieces (join-data-pairs pieces)))))

(define (record-datum-sym-patch! lab offset item)
  (cond
    ((datum-symbol? item)
     (record-sym-patch! lab offset (intern-sym (datum-symbol-name item))))
    ((datum-keyword? item)
     (record-sym-patch! lab offset (intern-keyword (datum-keyword-name item))))
    (else 0)))

(define (static-vector-items-acc lab index items acc)
  (if (null? items)
      (join-data-pieces (rev acc))
      (begin
        (record-datum-sym-patch! lab (+ 16 (* index 8)) (car items))
        (static-vector-items-acc
          lab (+ index 1) (cdr items)
          (cons (string-append ", l " (walk-static-datum (car items))) acc)))))

(define (static-vector-items lab items)
  (static-vector-items-acc lab 0 items ()))

(define (literal-vector-items datum)
  (if (datum-vector? datum)
      (datum-vector-items datum)
      (car (cdr datum))))

(define (ensure-static-vector datum)
  (let ((known (datum-object-label (cell-get DATUM-OBJS) datum)))
    (if (> (string-length known) 0)
        known
        (begin
          (cell-set! DATAN (+ 1 (cell-get DATAN)))
          (let ((lab (string-append "$v_" (number->string (cell-get DATAN)))))
            (npl_hash_table_set (cell-get DATUM-OBJS) datum lab)
            (let ((items (literal-vector-items datum)))
              (let ((count (count-up items 0)))
                (data-line
                  (string-append lab " = align 8 { w 2, w 129, w "
                    (number->string count) ", w " (number->string count)
                    (static-vector-items lab items) " }"))
                lab)))))))

(define (bytevector-items-acc items acc)
  (if (null? items)
      (join-data-pieces (rev acc))
      (let ((value (car items)))
        (if (not (number? value))
            (fatal "bytevector literal needs exact integer bytes"))
        (if (if (< value 0) #t (> value 255))
            (fatal "bytevector literal byte out of range"))
        (bytevector-items-acc
          (cdr items)
          (cons (string-append ", b " (number->string value)) acc)))))

(define (bytevector-items items)
  (bytevector-items-acc items ()))

(define (literal-bytevector-items datum)
  (if (datum-bytevector? datum)
      (datum-bytevector-items datum)
      (car (cdr datum))))

(define (ensure-static-bytevector datum)
  (let ((known (datum-object-label (cell-get DATUM-OBJS) datum)))
    (if (> (string-length known) 0)
        known
        (begin
          (cell-set! DATAN (+ 1 (cell-get DATAN)))
          (let ((lab (string-append "$bv_" (number->string (cell-get DATAN)))))
            (npl_hash_table_set (cell-get DATUM-OBJS) datum lab)
            (let ((items (literal-bytevector-items datum)))
              (let ((count (count-up items 0)))
                (data-line
                  (string-append lab " = align 8 { w 6, w 129, w "
                    (number->string count) ", w " (number->string count)
                    (bytevector-items items) " }"))
                lab)))))))

(define (ensure-static-pair datum)
  (cell-set! DATAN (+ 1 (cell-get DATAN)))
  (let ((lab (string-append "$q_" (number->string (cell-get DATAN)))))
    (npl_hash_table_set (cell-get DATUM-OBJS) datum lab)
    (record-datum-sym-patch! lab 0 (car datum))
    (record-datum-sym-patch! lab 8 (cdr datum))
    (let ((car-op (walk-static-datum (car datum))))
      (let ((cdr-op (walk-static-datum (cdr datum))))
        (data-line
          (string-append lab " = align 8 { l " car-op
                         ", l " cdr-op " }"))
        lab))))

(define (build-static-pair d)
  (pair-label-ref-op (ensure-static-pair d)))
