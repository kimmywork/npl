; Read-only Debug Descriptor table emission (P2.3 Debugger M1).
;
; Emits a static read-only table of NplDebugDesc entries (one per top-level
; compiled function in the current program or module) and registers the slice
; once at startup/module-init via npl_debug_register_descriptors.
;
; NplDebugDesc layout (32 bytes, 4 x 64-bit words):
;   word 0: $_npl_fn_<mangled>    (CPS entry address)
;   word 1: $_npl_dfn_<mangled>   (direct entry address, or 0 if none)
;   word 2: $npl_dbg_s_<tag>_<i>  (NUL-terminated UTF-8 display name)
;   word 3: 0                     (reserved / module name)

(define DEBUG-DESCS (cell ()))

(define (debug-reset!)
  (cell-set! DEBUG-DESCS ()))

(define (debug-register-fn! name)
  (cell-set! DEBUG-DESCS (cons (cons name #f) (cell-get DEBUG-DESCS))))

(define (debug-mark-direct-list xs name)
  (if (null? xs)
      ()
      (if (string=? (car (car xs)) name)
          (cons (cons name #t) (cdr xs))
          (cons (car xs) (debug-mark-direct-list (cdr xs) name)))))

(define (debug-mark-direct! name)
  (cell-set! DEBUG-DESCS (debug-mark-direct-list (cell-get DEBUG-DESCS) name)))

(define (debug-hex-digit b)
  (cond
    ((if (>= b 48) (<= b 57) #f) (- b 48))
    ((if (>= b 97) (<= b 102) #f) (+ 10 (- b 97)))
    ((if (>= b 65) (<= b 70) #f) (+ 10 (- b 65)))
    (else -1)))

(define (debug-digit? b)
  (if (>= b 48) (<= b 57) #f))

(define (debug-unescape-ident text index len)
  (if (>= index len)
      ""
      (let ((b (string-byte-ref text index)))
        (if (if (= b 95) (<= (+ index 3) len) #f)
            (let ((h1 (debug-hex-digit (string-byte-ref text (+ index 1))))
                  (h2 (debug-hex-digit (string-byte-ref text (+ index 2)))))
              (if (if (>= h1 0) (>= h2 0) #f)
                  (let ((code (+ (* h1 16) h2)))
                    (if (if (>= code 32) (< code 127) #f)
                        (string-append (npl_make_string 1 (integer->char code))
                          (debug-unescape-ident text (+ index 3) len))
                        (string-append "_"
                          (debug-unescape-ident text (+ index 1) len))))
                  (string-append "_"
                    (debug-unescape-ident text (+ index 1) len))))
            (string-append (substring text index (+ index 1))
              (debug-unescape-ident text (+ index 1) len))))))

(define (debug-parse-int text index len acc)
  (if (if (< index len) (debug-digit? (string-byte-ref text index)) #f)
      (debug-parse-int text (+ index 1) len
        (+ (* acc 10) (- (string-byte-ref text index) 48)))
      (cons acc index)))

; Decode "npl__M6_scheme4_base__foo_2dbar" -> "scheme/base:foo-bar".
(define (debug-demangle-mod-segs text index len first?)
  (if (>= index len)
      ""
      (if (if (<= (+ index 2) len)
              (if (= (string-byte-ref text index) 95)
                  (= (string-byte-ref text (+ index 1)) 95)
                  #f)
              #f)
          (string-append ":"
            (debug-unescape-ident text (+ index 2) len))
          (let ((parsed (debug-parse-int text index len 0)))
            (let ((seg-len (car parsed))
                  (after-digits (cdr parsed)))
              (if (if (> seg-len 0)
                      (if (< after-digits len)
                          (if (= (string-byte-ref text after-digits) 95)
                              (<= (+ after-digits 1 seg-len) len)
                              #f)
                          #f)
                      #f)
                  (let ((seg (substring text (+ after-digits 1)
                                        (+ after-digits 1 seg-len))))
                    (string-append (if first? "" "/")
                      (debug-unescape-ident seg 0 (string-length seg))
                      (debug-demangle-mod-segs text (+ after-digits 1 seg-len) len #f)))
                  (debug-unescape-ident text index len)))))))

(define (debug-demangle-name name)
  (let ((len (string-length name)))
    (if (if (>= len 6) (string=? (substring name 0 6) "npl__M") #f)
        (debug-demangle-mod-segs name 6 len #t)
        name)))

(define (print-debug-cstr-bytes text index len)
  (if (>= index len)
      (display "b 0")
      (begin
        (display "b ")
        (display (string-byte-ref text index))
        (display ", ")
        (print-debug-cstr-bytes text (+ index 1) len))))

(define (print-debug-strings tag descs index)
  (if (null? descs)
      0
      (let ((dname (debug-demangle-name (car (car descs)))))
        (display "data $npl_dbg_s_")
        (display tag)
        (display "_")
        (display index)
        (display " = { ")
        (print-debug-cstr-bytes dname 0 (string-length dname))
        (display " }")
        (newline)
        (print-debug-strings tag (cdr descs) (+ index 1)))))

(define (print-debug-table-items tag descs index first?)
  (if (null? descs)
      0
      (let ((name (car (car descs)))
            (has-direct? (cdr (car descs))))
        (if first? 0 (display ", "))
        (display "l $")
        (display (function-symbol name))
        (display ", l ")
        (if has-direct?
            (begin
              (display "$")
              (display (direct-function-symbol name)))
            (display "0"))
        (display ", l $npl_dbg_s_")
        (display tag)
        (display "_")
        (display index)
        (display ", l 0")
        (print-debug-table-items tag (cdr descs) (+ index 1) #f))))

(define (print-debug-desc-table tag descs)
  (if (null? descs)
      0
      (begin
        (print-debug-strings tag descs 0)
        (display "data $npl_dbg_t_")
        (display tag)
        (display " = { ")
        (print-debug-table-items tag descs 0 #t)
        (display " }")
        (newline))))

(define (print-debug-desc-reg tag descs)
  (if (null? descs)
      0
      (begin
        (display "call $npl_debug_register_descriptors(l $npl_dbg_t_")
        (display tag)
        (display ", l ")
        (display (count-up descs 0))
        (display ")")
        (newline))))
