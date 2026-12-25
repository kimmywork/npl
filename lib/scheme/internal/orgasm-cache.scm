; File-backed bytecode cache for ORGASM chunks under $NPL_HOME/cache/orgasm/.
;
; Enabled by default whenever NPL_HOME is set (set NPL_NO_ORGASM_CACHE=1 to bypass).
; Only caches guard-free chunks (length 6: #(code-bv consts name fixed rest? max-regs))
; that contain no global environment cell opcodes (OP_GET_GLOBAL / OP_SET_GLOBAL),
; no cyclic constants, and only serializable literal/nested-chunk constants.
; Preserves shared DAG references, restores literal immutability on decode,
; verifies ABI tag and exact key match on read, deletes stale/corrupt cache files
; automatically, creates $NPL_HOME/cache/orgasm on demand, and writes atomically
; via temp file + rename with guaranteed port cleanup.

(define ORGASM-CACHE-ABI-TAG "orgasm-v4-mir:")
(define *orgasm-cache-tmp-seq* 0)

(define (orgasm-first-iface-dir)
  (let ((env (get-environment-variable "NPL_IFACE_PATH")))
    (if (and env (> (string-length env) 0))
        (let ((n (string-length env))
              (sep (if (npl_platform_feature "windows") #\; #\:)))
          (let loop ((i 0))
            (if (= i n)
                env
                (let ((c (string-ref env i)))
                  (if (char=? c sep)
                      (if (> i 0) (substring env 0 i) #f)
                      (loop (+ i 1)))))))
        #f)))

(define (orgasm-cache-dir)
  (let ((disable (get-environment-variable "NPL_NO_ORGASM_CACHE"))
        (override (get-environment-variable "NPL_ORGASM_CACHE_DIR"))
        (home (get-environment-variable "NPL_HOME")))
    (cond
      ((and disable (> (string-length disable) 0)) #f)
      ((and override (> (string-length override) 0)) override)
      ((and home (> (string-length home) 0))
       (string-append home "/cache/orgasm"))
      (else
       (let ((iface-dir (orgasm-first-iface-dir)))
         (if iface-dir
             (string-append iface-dir "/.orgasm-cache")
             #f))))))

; Build a deterministic cache key incorporating all loaded .nplm iface-hashes
; so any module interface change automatically invalidates dependent chunks.
(define (orgasm-cache-make-key kind name formals opt)
  (let ((p (open-output-string)))
    (write (list kind name formals (nplm-loaded-hashes) opt) p)
    (get-output-string p)))

; 53-bit-safe polynomial rolling hash formatted as hex string.
(define (orgasm-cache-hash-string s)
  (let ((n (string-length s)))
    (let loop ((i 0) (h1 5381) (h2 2166136261))
      (if (= i n)
          (string-append (number->string h1 16) "_" (number->string h2 16))
          (let ((c (char->integer (string-ref s i))))
            (loop (+ i 1)
                  (remainder (+ (* h1 33) c) 4294967291)
                  (remainder (+ (* h2 131) c) 4294967291)))))))

(define (orgasm-cache-path key-str)
  (let ((dir (orgasm-cache-dir)))
    (if dir
        (string-append dir "/"
                       (orgasm-cache-hash-string (string-append ORGASM-CACHE-ABI-TAG key-str))
                       ".orgasm")
        #f)))

(define (orgasm-chunk-like? v)
  (and (vector? v)
       (= (vector-length v) 6)
       (bytevector? (vector-ref v 0))
       (vector? (vector-ref v 1))
       (or (not (vector-ref v 2)) (string? (vector-ref v 2)) (symbol? (vector-ref v 2)))
       (exact-integer? (vector-ref v 3))
       (boolean? (vector-ref v 4))
       (exact-integer? (vector-ref v 5))))

; Reject any chunk whose bytecode references live global binding cells
; (OP_GET_GLOBAL = 3, OP_SET_GLOBAL = 4).
(define (orgasm-bytecode-has-global-cell? code-bv)
  (let ((n (bytevector-length code-bv)))
    (if (not (= (remainder n 4) 0))
        #t
        (let loop ((off 0))
          (if (>= off n)
              #f
              (let ((op (bytevector-u8-ref code-bv off)))
                (if (or (= op ORGASM-OP-GET-GLOBAL)
                        (= op ORGASM-OP-SET-GLOBAL))
                    #t
                    (loop (+ off 4)))))))))

(define (orgasm-chunk-serializable-walk? chunk active done)
  (cond
    ((not (orgasm-chunk-like? chunk)) #f)
    ((%orgasm-ht-contains? active chunk) #f)
    ((%orgasm-ht-contains? done chunk) #t)
    ((orgasm-bytecode-has-global-cell? (vector-ref chunk 0)) #f)
    (else
     (%orgasm-ht-set! active chunk #t)
     (let* ((consts (vector-ref chunk 1))
            (ok (let loop ((i 0))
                  (if (= i (vector-length consts))
                      #t
                      (let ((v (vector-ref consts i)))
                        (and (if (orgasm-chunk-like? v)
                                 (orgasm-chunk-serializable-walk? v active done)
                                 (orgasm-const-serializable? v active done))
                             (loop (+ i 1))))))))
       (%orgasm-ht-delete! active chunk)
       (when ok (%orgasm-ht-set! done chunk #t))
       ok))))

(define (orgasm-chunk-serializable? chunk)
  (let ((active (%orgasm-make-ht 0 #f #f 16))
        (done (%orgasm-make-ht 0 #f #f 16)))
    (orgasm-chunk-serializable-walk? chunk active done)))

(define (orgasm-const-serializable? v active done)
  (cond
    ((or (null? v) (boolean? v) (number? v) (char? v)
         (string? v) (symbol? v) (bytevector? v))
     #t)
    ((pair? v)
     (cond
       ((%orgasm-ht-contains? active v) #f)
       ((%orgasm-ht-contains? done v) #t)
       (else
        (%orgasm-ht-set! active v #t)
        (let ((ok (and (orgasm-const-serializable? (car v) active done)
                       (orgasm-const-serializable? (cdr v) active done))))
          (%orgasm-ht-delete! active v)
          (when ok (%orgasm-ht-set! done v #t))
          ok))))
    ((vector? v)
     (cond
       ((%orgasm-ht-contains? active v) #f)
       ((%orgasm-ht-contains? done v) #t)
       ((orgasm-chunk-like? v)
        (orgasm-chunk-serializable-walk? v active done))
       (else
        (%orgasm-ht-set! active v #t)
        (let* ((n (vector-length v))
               (ok (let loop ((i 0))
                     (if (= i n)
                         #t
                         (and (orgasm-const-serializable? (vector-ref v i) active done)
                              (loop (+ i 1)))))))
          (%orgasm-ht-delete! active v)
          (when ok (%orgasm-ht-set! done v #t))
          ok))))
    (else #f)))

; DAG-preserving encoder: state is (vector next-id eq-hashtable)
(define (orgasm-cache-encode-bv bv)
  (let ((n (bytevector-length bv)))
    (let loop ((i 0) (acc '()))
      (if (= i n)
          (list 'bv (reverse acc))
          (loop (+ i 1) (cons (bytevector-u8-ref bv i) acc))))))

(define (orgasm-cache-encode-const v state)
  (cond
    ((null? v) '(null))
    ((boolean? v) (list 'bool v))
    ((number? v) (list 'num v))
    ((char? v) (list 'char (char->integer v)))
    ((string? v) (list 'str v))
    ((symbol? v) (list 'sym (symbol->string v)))
    ((bytevector? v) (orgasm-cache-encode-bv v))
    ((pair? v)
     (let* ((ht (vector-ref state 1))
            (hit (%orgasm-ht-ref ht v #f)))
       (if hit
           (list 'ref hit)
           (let ((id (vector-ref state 0)))
             (vector-set! state 0 (+ id 1))
             (%orgasm-ht-set! ht v id)
             (list 'pair id
                   (orgasm-cache-encode-const (car v) state)
                   (orgasm-cache-encode-const (cdr v) state))))))
    ((vector? v)
     (let* ((ht (vector-ref state 1))
            (hit (%orgasm-ht-ref ht v #f)))
       (if hit
           (list 'ref hit)
           (let ((id (vector-ref state 0)))
             (vector-set! state 0 (+ id 1))
             (%orgasm-ht-set! ht v id)
             (if (orgasm-chunk-like? v)
                 (list 'chunk id (orgasm-cache-encode-chunk v state))
                 (let ((n (vector-length v)))
                   (let loop ((i 0) (acc '()))
                     (if (= i n)
                         (list 'vec id (reverse acc))
                         (loop (+ i 1)
                               (cons (orgasm-cache-encode-const (vector-ref v i) state)
                                     acc))))))))))
    (else (error "orgasm-cache: unserializable constant"))))

(define (orgasm-cache-encode-chunk chunk state)
  (let* ((consts (vector-ref chunk 1))
         (n (vector-length consts))
         (enc-consts
           (let loop ((i 0) (acc '()))
             (if (= i n)
                 (reverse acc)
                 (loop (+ i 1)
                       (cons (orgasm-cache-encode-const (vector-ref consts i) state)
                             acc))))))
    (list (orgasm-cache-encode-bv (vector-ref chunk 0))
          enc-consts
          (vector-ref chunk 2)
          (vector-ref chunk 3)
          (vector-ref chunk 4)
          (vector-ref chunk 5))))

(define (orgasm-cache-decode-bv d)
  (let* ((bytes (cadr d))
         (bv (make-bytevector (length bytes) 0)))
    (let loop ((bs bytes) (i 0))
      (if (null? bs) bv
          (begin (bytevector-u8-set! bv i (car bs))
                 (loop (cdr bs) (+ i 1)))))))

; table is (vector entries-alist)
(define (orgasm-cache-decode-const d table)
  (let ((tag (car d)))
    (cond
      ((eq? tag 'null) '())
      ((eq? tag 'bool) (cadr d))
      ((eq? tag 'num) (cadr d))
      ((eq? tag 'char) (integer->char (cadr d)))
      ((eq? tag 'str) (npl_freeze_literal (cadr d)))
      ((eq? tag 'sym) (string->symbol (cadr d)))
      ((eq? tag 'bv) (npl_freeze_literal (orgasm-cache-decode-bv d)))
      ((eq? tag 'ref)
       (let* ((ht (vector-ref table 0))
              (missing (vector-ref table 1))
              (hit (%orgasm-ht-ref ht (cadr d) missing)))
         (if (eq? hit missing)
             (error "orgasm-cache: invalid ref id" (cadr d))
             hit)))
      ((eq? tag 'pair)
       (let* ((id (cadr d))
              (a (orgasm-cache-decode-const (caddr d) table))
              (b (orgasm-cache-decode-const (cadddr d) table))
              (p (npl_freeze_literal (cons a b))))
         (%orgasm-ht-set! (vector-ref table 0) id p)
         p))
      ((eq? tag 'vec)
       (let* ((id (cadr d))
              (v (npl_freeze_literal
                   (list->vector (map (lambda (x) (orgasm-cache-decode-const x table))
                                      (caddr d))))))
         (%orgasm-ht-set! (vector-ref table 0) id v)
         v))
      ((eq? tag 'chunk)
       (let* ((id (cadr d))
              (c (orgasm-cache-decode-chunk (caddr d) table)))
         (%orgasm-ht-set! (vector-ref table 0) id c)
         c))
      (else (error "orgasm-cache: unknown constant tag" tag)))))

(define (orgasm-cache-decode-chunk d table)
  (let* ((code-bv (orgasm-cache-decode-bv (list-ref d 0)))
         (consts (list->vector (map (lambda (x) (orgasm-cache-decode-const x table))
                                    (list-ref d 1))))
         (name (list-ref d 2))
         (fixed (list-ref d 3))
         (rest? (list-ref d 4))
         (max-regs (list-ref d 5)))
    (vector code-bv consts name fixed rest? max-regs)))

(define (orgasm-cache-remove-stale! path)
  (guard (e (else #f))
    (when (file-exists? path)
      (delete-file path))))

(define (orgasm-cache-read key-str)
  (let ((path (orgasm-cache-path key-str)))
    (if (and path (file-exists? path))
        (let ((port #f))
          ;; Never unlink the live cache pathname on read/decode rejection:
          ;; another concurrent writer may have atomically published a fresh
          ;; entry at this pathname since open-input-file; falling back to
          ;; compilation will atomically replace any stale/corrupt file.
          (guard (e (else #f))
            (dynamic-wind
              (lambda () (set! port (open-input-file path)))
              (lambda ()
                (let ((data (read port)))
                  (if (and (pair? data)
                           (eq? (car data) 'orgasm-chunk-v2)
                           (= (length data) 4)
                           (string? (list-ref data 1))
                           (string=? (list-ref data 1) ORGASM-CACHE-ABI-TAG)
                           (string? (list-ref data 2))
                           (string=? (list-ref data 2) key-str))
                      (let ((table (vector (%orgasm-make-ht 0 #f #f 16) (cons 'missing '()))))
                        (orgasm-cache-decode-chunk (list-ref data 3) table))
                      #f)))
              (lambda ()
                (when port
                  (let ((p port))
                    (set! port #f)
                    (guard (e (else #f)) (close-input-port p))))))))
        #f)))

(define (orgasm-cache-write! key-str chunk)
  (let ((dir (orgasm-cache-dir))
        (path (orgasm-cache-path key-str)))
    (when (and dir path (orgasm-chunk-serializable? chunk))
      (guard (e (else #f))
        (when (%orgasm-ensure-dir dir)
          (let* ((state (vector 0 (%orgasm-make-ht 0 #f #f 16)))
                 (payload (list 'orgasm-chunk-v2
                                ORGASM-CACHE-ABI-TAG
                                key-str
                                (orgasm-cache-encode-chunk chunk state)))
                 (opened (%orgasm-open-temp-file (string-append path ".tmp"))))
            (when (pair? opened)
              (let ((tmp (car opened))
                    (port (cdr opened))
                    (ok #f))
                (dynamic-wind
                  (lambda () #f)
                  (lambda ()
                    (write payload port)
                    (newline port)
                    (flush-output-port port)
                    (set! ok #t))
                  (lambda ()
                    (when port
                      (let ((p port))
                        (set! port #f)
                        (guard (e (else #f)) (close-output-port p))))
                    (if ok
                        (unless (%orgasm-atomic-rename tmp path)
                          (orgasm-cache-remove-stale! tmp))
                        (orgasm-cache-remove-stale! tmp))))))))))))
