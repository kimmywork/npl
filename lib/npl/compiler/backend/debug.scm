; Read-only Debug Descriptor table emission (P2.3 Debugger M1 + source locs).
;
; Emits a static read-only table of NplDebugDesc entries (one per top-level
; compiled function in the current program or module) and registers the slice
; once at startup/module-init via npl_debug_register_descriptors.
;
; NplDebugDesc layout (32 bytes, 4 x 64-bit words):
;   word 0: $_npl_fn_<mangled>    (CPS entry address)
;   word 1: $_npl_dfn_<mangled>   (direct entry address, or 0 if none)
;   word 2: $npl_dbg_str_<tag>_<id> (pooled NUL-terminated UTF-8 display name)
;   word 3: $npl_dbg_str_<tag>_<id> (pooled NUL-terminated "file:line:col", or 0)

(define DEBUG-DESCS (cell ()))
(define DEBUG-SOURCE-LOCS (cell ()))
(define DEBUG-STRING-POOL (cell #f))
(define DEBUG-STRING-N (cell 0))

(define (debug-basename-at path i)
  (if (< i 0)
      path
      (let ((b (string-byte-ref path i)))
        (if (if (= b 47) #t (if (= b (+ 91 1)) (npl_platform_feature "windows") #f)) ; 92 = backslash
            (substring path (+ i 1) (string-length path))
            (debug-basename-at path (- i 1))))))

(define (debug-basename path)
  (debug-basename-at path (- (string-length path) 1)))

(define (debug-ident-byte? b)
  (cond
    ((= b 32) #f)
    ((= b 9) #f)
    ((= b 10) #f)
    ((= b 13) #f)
    ((= b 40) #f)
    ((= b 41) #f)
    ((= b 34) #f)
    ((= b 59) #f)
    (else #t)))

(define (debug-skip-line-comment text i len)
  (if (>= i len)
      i
      (if (= (string-byte-ref text i) 10)
          i
          (debug-skip-line-comment text (+ i 1) len))))

(define (debug-skip-block-comment text i len line col depth)
  (if (or (= depth 0) (>= (+ i 1) len))
      (cons i (cons line col))
      (let ((b0 (string-byte-ref text i))
            (b1 (string-byte-ref text (+ i 1))))
        (cond
          ((and (= b0 35) (= b1 124))
           (debug-skip-block-comment text (+ i 2) len line (+ col 2) (+ depth 1)))
          ((and (= b0 124) (= b1 35))
           (debug-skip-block-comment text (+ i 2) len line (+ col 2) (- depth 1)))
          ((= b0 10)
           (debug-skip-block-comment text (+ i 1) len (+ line 1) 1 depth))
          (else
           (debug-skip-block-comment text (+ i 1) len line (+ col 1) depth))))))

(define (debug-skip-ws text i len line col)
  (if (>= i len)
      (cons i (cons line col))
      (let ((b (string-byte-ref text i)))
        (cond
          ((= b 10) (debug-skip-ws text (+ i 1) len (+ line 1) 1))
          ((or (= b 32) (or (= b 9) (= b 13)))
           (debug-skip-ws text (+ i 1) len line (+ col 1)))
          ((= b 59)
           (debug-skip-ws text (debug-skip-line-comment text (+ i 1) len) len line col))
          ((if (= b 35) (if (< (+ i 1) len) (= (string-byte-ref text (+ i 1)) 124) #f) #f)
           (let ((res (debug-skip-block-comment text (+ i 2) len line (+ col 2) 1)))
             (debug-skip-ws text (car res) len (car (cdr res)) (cdr (cdr res)))))
          (else (cons i (cons line col)))))))

(define (debug-skip-string text i len line col)
  (if (>= i len)
      (cons i (cons line col))
      (let ((b (string-byte-ref text i)))
        (cond
          ((= b 34) (cons (+ i 1) (cons line (+ col 1))))
          ((= b (+ 91 1)) ; 92 = backslash
           (if (< (+ i 1) len)
               (if (= (string-byte-ref text (+ i 1)) 10)
                   (debug-skip-string text (+ i 2) len (+ line 1) 1)
                   (debug-skip-string text (+ i 2) len line (+ col 2)))
               (cons (+ i 1) (cons line (+ col 1)))))
          ((= b 10) (debug-skip-string text (+ i 1) len (+ line 1) 1))
          (else (debug-skip-string text (+ i 1) len line (+ col 1)))))))

(define (debug-scan-ident-end text i len)
  (if (< i len)
      (if (debug-ident-byte? (string-byte-ref text i))
          (debug-scan-ident-end text (+ i 1) len)
          i)
      i))

(define (debug-read-lib-segs text i len line col acc)
  (let ((s (debug-skip-ws text i len line col)))
    (let ((p (car s)) (l (car (cdr s))) (c (cdr (cdr s))))
      (if (>= p len)
          (cons (rev acc) s)
          (let ((b (string-byte-ref text p)))
            (if (= b 41)
                (cons (rev acc) (cons (+ p 1) (cons l (+ c 1))))
                (if (debug-ident-byte? b)
                    (let ((end (debug-scan-ident-end text p len)))
                      (debug-read-lib-segs
                        text end len l (+ c (- end p))
                        (cons (substring text p end) acc)))
                    (cons (rev acc) s))))))))

(define (debug-record-loc! key loc)
  (cell-set! DEBUG-SOURCE-LOCS (cons (cons key loc) (cell-get DEBUG-SOURCE-LOCS))))

(define (debug-format-loc base line col)
  (string-append base ":" (number->string line) ":" (number->string col)))

(define (debug-scan-source text base i len line col depth lib-prefix)
  (if (>= i len)
      0
      (let ((b (string-byte-ref text i)))
        (cond
          ((= b 10) (debug-scan-source text base (+ i 1) len (+ line 1) 1 depth lib-prefix))
          ((or (= b 32) (or (= b 9) (= b 13)))
           (debug-scan-source text base (+ i 1) len line (+ col 1) depth lib-prefix))
          ((= b 59)
           (debug-scan-source text base (debug-skip-line-comment text (+ i 1) len)
                              len line col depth lib-prefix))
          ((= b 34)
           (let ((res (debug-skip-string text (+ i 1) len line (+ col 1))))
             (debug-scan-source text base (car res) len (car (cdr res)) (cdr (cdr res))
                                depth lib-prefix)))
          ((= b 35)
           (if (if (< (+ i 1) len) (= (string-byte-ref text (+ i 1)) 124) #f)
               (let ((res (debug-skip-block-comment text (+ i 2) len line (+ col 2) 1)))
                 (debug-scan-source text base (car res) len (car (cdr res)) (cdr (cdr res))
                                    depth lib-prefix))
               (if (if (< (+ i 1) len) (= (string-byte-ref text (+ i 1)) (+ 91 1)) #f) ; 92 = backslash
                   (let ((next-i (if (< (+ i 2) len) (+ i 3) (+ i 2))))
                     (debug-scan-source text base next-i len line (+ col (- next-i i))
                                        depth lib-prefix))
                   (debug-scan-source text base (+ i 1) len line (+ col 1) depth lib-prefix))))
          ((= b 41)
           (let ((nd (if (> depth 0) (- depth 1) 0)))
             (debug-scan-source text base (+ i 1) len line (+ col 1) nd
                                (if (= nd 0) "" lib-prefix))))
          ((= b 40)
           (let ((s1 (debug-skip-ws text (+ i 1) len line (+ col 1))))
             (let ((p1 (car s1)) (l1 (car (cdr s1))) (c1 (cdr (cdr s1))))
               (if (if (< p1 len) (debug-ident-byte? (string-byte-ref text p1)) #f)
                   (let ((end1 (debug-scan-ident-end text p1 len)))
                     (let ((head (substring text p1 end1))
                           (c-after (+ c1 (- end1 p1))))
                       (cond
                         ((and (= depth 0) (string=? head "define-library"))
                          (let ((s2 (debug-skip-ws text end1 len l1 c-after)))
                            (let ((p2 (car s2)) (l2 (car (cdr s2))) (c2 (cdr (cdr s2))))
                              (if (if (< p2 len) (= (string-byte-ref text p2) 40) #f)
                                  (let ((r (debug-read-lib-segs text (+ p2 1) len l2 (+ c2 1) ())))
                                    (let ((segs (car r))
                                          (rest (cdr r)))
                                      (let ((prefix (if (null? segs)
                                                        ""
                                                        (string-append (string-join segs "/") ":"))))
                                        (debug-scan-source text base (car rest) len
                                                           (car (cdr rest)) (cdr (cdr rest))
                                                           (+ depth 1) prefix))))
                                  (debug-scan-source text base p2 len l2 c2 (+ depth 1) lib-prefix)))))
                         ((and (string=? head "define")
                               (or (= depth 0)
                                   (and (= depth 2) (> (string-length lib-prefix) 0))))
                          (let ((s2 (debug-skip-ws text end1 len l1 c-after)))
                            (let ((p2 (car s2)) (l2 (car (cdr s2))) (c2 (cdr (cdr s2))))
                              (let ((p3 (if (if (< p2 len) (= (string-byte-ref text p2) 40) #f)
                                            (let ((s3 (debug-skip-ws text (+ p2 1) len l2 (+ c2 1))))
                                              (car s3))
                                            p2)))
                                (if (if (< p3 len) (debug-ident-byte? (string-byte-ref text p3)) #f)
                                    (let ((end3 (debug-scan-ident-end text p3 len)))
                                      (let ((pname (substring text p3 end3))
                                            (loc (debug-format-loc base line col)))
                                        (debug-record-loc! (string-append lib-prefix pname) loc)))
                                    0))
                              (debug-scan-source text base end1 len l1 c-after
                                                 (+ depth 1) lib-prefix))))
                         (else
                          (debug-scan-source text base end1 len l1 c-after
                                             (+ depth 1) lib-prefix)))))
                   (debug-scan-source text base p1 len l1 c1 (+ depth 1) lib-prefix)))))
          (else
           (debug-scan-source text base (+ i 1) len line (+ col 1) depth lib-prefix))))))

(define (debug-index-source! path text)
  (debug-scan-source text (debug-basename path) 0 (string-length text) 1 1 0 ""))

(define (debug-lookup-loc-alist key xs)
  (if (null? xs)
      #f
      (if (string=? (car (car xs)) key)
          (cdr (car xs))
          (debug-lookup-loc-alist key (cdr xs)))))

(define (debug-lookup-source-loc name)
  (let ((locs (cell-get DEBUG-SOURCE-LOCS)))
    (let ((hit (debug-lookup-loc-alist name locs)))
      (if hit hit (debug-lookup-loc-alist (debug-demangle-name name) locs)))))

(cell-set! SOURCE-LOC-HOOK debug-index-source!)

(define (debug-reset!)
  (cell-set! DEBUG-DESCS ())
  (cell-set! DEBUG-STRING-POOL (npl_make_hash_table 3 #f #f 0))
  (cell-set! DEBUG-STRING-N 0)
  (cell-set! SOURCE-LOC-HOOK debug-index-source!))

(define (debug-register-fn! name)
  (let ((loc (debug-lookup-source-loc name)))
    (cell-set! DEBUG-DESCS (cons (cons name (cons #f loc)) (cell-get DEBUG-DESCS)))))

(define (debug-mark-direct-list xs name)
  (if (null? xs)
      ()
      (if (string=? (car (car xs)) name)
          (cons (cons name (cons #t (cdr (cdr (car xs))))) (cdr xs))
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

(define (debug-ensure-string-pool!)
  (let ((pool (cell-get DEBUG-STRING-POOL)))
    (if pool
        pool
        (let ((fresh (npl_make_hash_table 3 #f #f 0)))
          (cell-set! DEBUG-STRING-POOL fresh)
          fresh))))

(define (debug-display-cstring-section!)
  (cond
    ((npl_platform_feature "darwin")
     (display "section \"__TEXT\" \"__cstring,cstring_literals\"")
     (newline))
    ((npl_platform_feature "windows") 0)
    (else
     (display "section \".rodata.str1.1\" \"aMS\"")
     (newline))))

(define (debug-intern-string! tag text)
  (let* ((pool (debug-ensure-string-pool!))
         (found (npl_hash_table_ref pool text #f)))
    (if found
        found
        (let* ((id (cell-get DEBUG-STRING-N))
               (lab (string-append "$npl_dbg_str_" tag "_" (number->string id))))
          (cell-set! DEBUG-STRING-N (+ id 1))
          (npl_hash_table_set pool text lab)
          (debug-display-cstring-section!)
          (display "data ")
          (display lab)
          (display " = align 1 { ")
          (print-debug-cstr-bytes text 0 (string-length text))
          (display " }")
          (newline)
          lab))))

(define (print-debug-strings tag descs)
  (if (null? descs)
      ()
      (let* ((dname (debug-demangle-name (car (car descs))))
             (loc (cdr (cdr (car descs))))
             (name-lab (debug-intern-string! tag dname))
             (loc-lab (if loc (debug-intern-string! tag loc) #f)))
        (cons (cons name-lab loc-lab)
              (print-debug-strings tag (cdr descs))))))

(define (print-debug-table-items descs labels first?)
  (if (null? descs)
      0
      (let ((name (car (car descs)))
            (has-direct? (car (cdr (car descs))))
            (name-lab (car (car labels)))
            (loc-lab (cdr (car labels))))
        (if first? 0 (display ", "))
        (display "l $")
        (display (function-symbol name))
        (display ", l ")
        (if has-direct?
            (begin
              (display "$")
              (display (direct-function-symbol name)))
            (display "0"))
        (display ", l ")
        (display name-lab)
        (display ", l ")
        (if loc-lab
            (display loc-lab)
            (display "0"))
        (print-debug-table-items (cdr descs) (cdr labels) #f))))

(define (print-debug-desc-table tag descs)
  (if (or (cell-get OMIT-DESCRIPTORS) (null? descs))
      0
      (let ((labels (print-debug-strings tag descs)))
        (display "data $npl_dbg_t_")
        (display tag)
        (display " = { ")
        (print-debug-table-items descs labels #t)
        (display " }")
        (newline))))

(define (print-debug-desc-reg tag descs)
  (if (or (cell-get OMIT-DESCRIPTORS) (null? descs))
      0
      (begin
        (display "call $npl_debug_register_descriptors(l $npl_dbg_t_")
        (display tag)
        (display ", l ")
        (display (length descs))
        (display ")")
        (newline))))
