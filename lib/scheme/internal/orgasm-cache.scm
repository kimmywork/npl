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

(define ORGASM-CACHE-ABI-TAG "orgasm-v2:")
(define *orgasm-cache-tmp-seq* 0)

(define (orgasm-cache-dir)
  (let ((disable (get-environment-variable "NPL_NO_ORGASM_CACHE"))
        (home (get-environment-variable "NPL_HOME")))
    (cond
      ((and disable (> (string-length disable) 0)) #f)
      ((and home (> (string-length home) 0))
       (string-append home "/cache/orgasm"))
      (else #f))))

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

(define (orgasm-chunk-serializable? chunk)
  (and (orgasm-chunk-like? chunk)
       (not (orgasm-bytecode-has-global-cell? (vector-ref chunk 0)))
       (let ((consts (vector-ref chunk 1)))
         (let loop ((i 0))
           (if (= i (vector-length consts))
               #t
               (let ((v (vector-ref consts i)))
                 (and (if (orgasm-chunk-like? v)
                          (orgasm-chunk-serializable? v)
                          (orgasm-const-serializable? v '()))
                      (loop (+ i 1)))))))))

(define (orgasm-const-serializable? v stack)
  (cond
    ((or (null? v) (boolean? v) (number? v) (char? v)
         (string? v) (symbol? v) (bytevector? v))
     #t)
    ((pair? v)
     (if (memq v stack)
         #f
         (let ((next (cons v stack)))
           (and (orgasm-const-serializable? (car v) next)
                (orgasm-const-serializable? (cdr v) next)))))
    ((vector? v)
     (if (memq v stack)
         #f
         (if (orgasm-chunk-like? v)
             (orgasm-chunk-serializable? v)
             (let ((next (cons v stack))
                   (n (vector-length v)))
               (let loop ((i 0))
                 (if (= i n)
                     #t
                     (and (orgasm-const-serializable? (vector-ref v i) next)
                          (loop (+ i 1)))))))))
    (else #f)))

; DAG-preserving encoder: state is (vector next-id seen-alist)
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
     (let ((hit (assq v (vector-ref state 1))))
       (if hit
           (list 'ref (cdr hit))
           (let ((id (vector-ref state 0)))
             (vector-set! state 0 (+ id 1))
             (vector-set! state 1 (cons (cons v id) (vector-ref state 1)))
             (list 'pair id
                   (orgasm-cache-encode-const (car v) state)
                   (orgasm-cache-encode-const (cdr v) state))))))
    ((vector? v)
     (let ((hit (assq v (vector-ref state 1))))
       (if hit
           (list 'ref (cdr hit))
           (let ((id (vector-ref state 0)))
             (vector-set! state 0 (+ id 1))
             (vector-set! state 1 (cons (cons v id) (vector-ref state 1)))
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
       (let ((hit (assv (cadr d) (vector-ref table 0))))
         (if hit (cdr hit) (error "orgasm-cache: invalid ref id" (cadr d)))))
      ((eq? tag 'pair)
       (let* ((id (cadr d))
              (a (orgasm-cache-decode-const (caddr d) table))
              (b (orgasm-cache-decode-const (cadddr d) table))
              (p (npl_freeze_literal (cons a b))))
         (vector-set! table 0 (cons (cons id p) (vector-ref table 0)))
         p))
      ((eq? tag 'vec)
       (let* ((id (cadr d))
              (v (npl_freeze_literal
                   (list->vector (map (lambda (x) (orgasm-cache-decode-const x table))
                                      (caddr d))))))
         (vector-set! table 0 (cons (cons id v) (vector-ref table 0)))
         v))
      ((eq? tag 'chunk)
       (let* ((id (cadr d))
              (c (orgasm-cache-decode-chunk (caddr d) table)))
         (vector-set! table 0 (cons (cons id c) (vector-ref table 0)))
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
          (guard (e (else
                     (orgasm-cache-remove-stale! path)
                     #f))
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
                      (let ((table (vector '())))
                        (orgasm-cache-decode-chunk (list-ref data 3) table))
                      (begin
                        (orgasm-cache-remove-stale! path)
                        #f))))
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
          (set! *orgasm-cache-tmp-seq* (+ *orgasm-cache-tmp-seq* 1))
          (let* ((tmp (string-append path ".tmp." (number->string *orgasm-cache-tmp-seq*)))
                 (state (vector 0 '()))
                 (payload (list 'orgasm-chunk-v2
                                ORGASM-CACHE-ABI-TAG
                                key-str
                                (orgasm-cache-encode-chunk chunk state)))
                 (port #f)
                 (ok #f))
            (dynamic-wind
              (lambda () (set! port (open-output-file tmp)))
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
                    (orgasm-cache-remove-stale! tmp))))))))))
