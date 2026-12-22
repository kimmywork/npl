;; (npl port custom) — SRFI 181 Custom Ports and Transcoders.
(define-library (npl port custom)
  (export make-custom-binary-input-port
          make-custom-textual-input-port
          make-custom-binary-output-port
          make-custom-textual-output-port
          make-custom-binary-input/output-port
          make-file-error
          make-codec
          latin-1-codec
          utf-8-codec
          utf-16-codec
          unknown-encoding-error?
          unknown-encoding-error-name
          make-transcoder
          native-transcoder
          native-eol-style
          transcoded-port
          bytevector->string
          string->bytevector
          i/o-decoding-error?
          i/o-encoding-error?
          i/o-encoding-error-char)
  (import (scheme base)
          (scheme char)
          (scheme case-lambda)
          (npl ffi))
  (begin
    (define-c-primitive (%make-custom-port (mode any) (callbacks any)) any
      "npl_make_custom_port")

    ;; Mode bitmasks matching runtime/port.h
    (define MODE-INPUT 1)
    (define MODE-OUTPUT 2)
    (define MODE-TEXTUAL 16)
    (define MODE-BINARY 32)

    ;; ---- Conditions / Errors ----

    (define-record-type <unknown-encoding-error>
      (%make-unknown-encoding-error name)
      unknown-encoding-error?
      (name unknown-encoding-error-name))

    (define-record-type <i/o-decoding-error>
      (%make-decoding-error message)
      i/o-decoding-error?
      (message decoding-error-message))

    (define-record-type <i/o-encoding-error>
      (%make-encoding-error message char)
      i/o-encoding-error?
      (message encoding-error-message)
      (char i/o-encoding-error-char))

    (define (make-file-error . objs)
      (guard (e (else e))
        (apply error "file error" objs)))

    ;; ---- Custom Port Constructors ----
    ;; Callback vector layout: #(id read-or-io get-pos set-pos close flush write!)

    (define (make-custom-binary-input-port id read! get-pos set-pos close)
      (%make-custom-port (+ MODE-INPUT MODE-BINARY)
                         (vector id read! get-pos set-pos close #f #f)))

    (define (make-custom-textual-input-port id read! get-pos set-pos close)
      (%make-custom-port (+ MODE-INPUT MODE-TEXTUAL)
                         (vector id read! get-pos set-pos close #f #f)))

    ;;> \procedure{(make-custom-binary-output-port id write! get-pos set-pos close [flush])}
    ;;> The write callback reports bytes consumed. NPL retries a positive
    ;;> short write while the port is open. If the callback closes the port
    ;;> with bytes remaining, the write raises a file error without a retry.
    (define make-custom-binary-output-port
      (case-lambda
        ((id write! get-pos set-pos close)
         (make-custom-binary-output-port id write! get-pos set-pos close #f))
        ((id write! get-pos set-pos close flush)
         (%make-custom-port (+ MODE-OUTPUT MODE-BINARY)
                            (vector id write! get-pos set-pos close flush write!)))))

    ;;> \procedure{(make-custom-textual-output-port id write! get-pos set-pos close [flush])}
    ;;> The write callback reports characters consumed. NPL retries a positive
    ;;> short write while the port is open. If the callback closes the port
    ;;> with characters remaining, the write raises a file error without a retry.
    (define make-custom-textual-output-port
      (case-lambda
        ((id write! get-pos set-pos close)
         (make-custom-textual-output-port id write! get-pos set-pos close #f))
        ((id write! get-pos set-pos close flush)
         (%make-custom-port (+ MODE-OUTPUT MODE-TEXTUAL)
                            (vector id write! get-pos set-pos close flush write!)))))

    ;;> \procedure{(make-custom-binary-input/output-port id read! write! get-pos set-pos close [flush])}
    ;;> The write callback follows the binary output constructor's contract:
    ;;> if it closes the port on a short write, no remaining bytes are retried.
    (define make-custom-binary-input/output-port
      (case-lambda
        ((id read! write! get-pos set-pos close)
         (make-custom-binary-input/output-port id read! write! get-pos set-pos close #f))
        ((id read! write! get-pos set-pos close flush)
         (%make-custom-port (+ MODE-INPUT MODE-OUTPUT MODE-BINARY)
                            (vector id read! get-pos set-pos close flush write!)))))

    ;; ---- Codecs & Transcoders ----

    (define-record-type <codec>
      (%make-codec kind name)
      codec?
      (kind codec-kind)
      (name codec-name))

    (define *utf-8-codec* (%make-codec 'utf-8 "UTF-8"))
    (define *latin-1-codec* (%make-codec 'latin-1 "ISO-8859-1"))
    (define *utf-16-codec* (%make-codec 'utf-16 "UTF-16"))

    (define (utf-8-codec) *utf-8-codec*)
    (define (latin-1-codec) *latin-1-codec*)
    (define (utf-16-codec) *utf-16-codec*)

    (define (make-codec name)
      (unless (string? name)
        (error 'make-codec "expected codec name string" name))
      (let ((norm (string-downcase name)))
        (cond
          ((or (string=? norm "utf-8") (string=? norm "utf8")) *utf-8-codec*)
          ((or (string=? norm "iso-8859-1") (string=? norm "latin-1")
               (string=? norm "latin1") (string=? norm "iso8859-1"))
           *latin-1-codec*)
          ((or (string=? norm "utf-16") (string=? norm "utf16")) *utf-16-codec*)
          (else (raise (%make-unknown-encoding-error name))))))

    (define-record-type <transcoder>
      (%make-transcoder codec eol-style handling-mode)
      transcoder?
      (codec transcoder-codec)
      (eol-style transcoder-eol-style)
      (handling-mode transcoder-handling-mode))

    (define (native-eol-style) 'lf)

    (define make-transcoder
      (case-lambda
        ((codec) (make-transcoder codec (native-eol-style) 'replace))
        ((codec eol-style) (make-transcoder codec eol-style 'replace))
        ((codec eol-style handling-mode)
         (unless (codec? codec)
           (error 'make-transcoder "expected a codec" codec))
         (unless (memq eol-style '(none lf crlf))
           (error 'make-transcoder "invalid eol-style" eol-style))
         (unless (memq handling-mode '(ignore replace raise))
           (error 'make-transcoder "invalid handling-mode" handling-mode))
         (%make-transcoder codec eol-style handling-mode))))

    (define *native-transcoder*
      (%make-transcoder *utf-8-codec* 'lf 'replace))

    (define (native-transcoder) *native-transcoder*)

    ;; ---- Bytevector <-> String Transcoding ----

    (define (decode-latin-1 bv)
      (let* ((n (bytevector-length bv))
             (s (make-string n)))
        (let loop ((i 0))
          (if (= i n)
              s
              (begin
                (string-set! s i (integer->char (bytevector-u8-ref bv i)))
                (loop (+ i 1)))))))

    (define (encode-latin-1 str mode)
      (let ((n (string-length str))
            (out (open-output-bytevector)))
        (let loop ((i 0))
          (if (= i n)
              (get-output-bytevector out)
              (let* ((ch (string-ref str i))
                     (cp (char->integer ch)))
                (cond
                  ((<= cp 255) (write-u8 cp out))
                  ((eq? mode 'raise)
                   (raise (%make-encoding-error "non-latin-1 character" ch)))
                  ((eq? mode 'ignore) #f)
                  (else (write-u8 63 out))) ; '?'
                (loop (+ i 1)))))))

    (define (decode-utf-16 bv mode)
      (let ((n (bytevector-length bv)))
        (if (= n 0)
            ""
            (let* ((has-bom (and (>= n 2)
                                 (or (and (= (bytevector-u8-ref bv 0) #xFE)
                                          (= (bytevector-u8-ref bv 1) #xFF))
                                     (and (= (bytevector-u8-ref bv 0) #xFF)
                                          (= (bytevector-u8-ref bv 1) #xFE)))))
                   (le? (and has-bom (= (bytevector-u8-ref bv 0) #xFF)))
                   (start (if has-bom 2 0))
                   (out (open-output-string)))
              (let loop ((i start))
                (cond
                  ((>= i n) (get-output-string out))
                  ((= (+ i 1) n)
                   (cond
                     ((eq? mode 'raise)
                      (raise (%make-decoding-error "truncated UTF-16 bytevector")))
                     ((eq? mode 'ignore) (get-output-string out))
                     (else
                      (write-char (integer->char #xFFFD) out)
                      (get-output-string out))))
                  (else
                   (let* ((b0 (bytevector-u8-ref bv i))
                          (b1 (bytevector-u8-ref bv (+ i 1)))
                          (u (if le? (+ b0 (* b1 256)) (+ (* b0 256) b1))))
                     (cond
                       ((and (<= #xD800 u #xDBFF) (< (+ i 3) n))
                        (let* ((b2 (bytevector-u8-ref bv (+ i 2)))
                               (b3 (bytevector-u8-ref bv (+ i 3)))
                               (u2 (if le? (+ b2 (* b3 256)) (+ (* b2 256) b3))))
                          (if (<= #xDC00 u2 #xDFFF)
                              (begin
                                (write-char (integer->char
                                              (+ #x10000
                                                 (* (- u #xD800) 1024)
                                                 (- u2 #xDC00)))
                                            out)
                                (loop (+ i 4)))
                              (cond
                                ((eq? mode 'raise)
                                 (raise (%make-decoding-error "invalid UTF-16 surrogate pair")))
                                ((eq? mode 'ignore) (loop (+ i 2)))
                                (else
                                 (write-char (integer->char #xFFFD) out)
                                 (loop (+ i 2)))))))
                       ((<= #xD800 u #xDFFF)
                        (cond
                          ((eq? mode 'raise)
                           (raise (%make-decoding-error "unpaired UTF-16 surrogate")))
                          ((eq? mode 'ignore) (loop (+ i 2)))
                          (else
                           (write-char (integer->char #xFFFD) out)
                           (loop (+ i 2)))))
                       (else
                        (write-char (integer->char u) out)
                        (loop (+ i 2))))))))))))

    (define (encode-utf-16 str)
      (let ((out (open-output-bytevector)))
        (write-u8 #xFE out)
        (write-u8 #xFF out)
        (let ((n (string-length str)))
          (let loop ((i 0))
            (if (= i n)
                (get-output-bytevector out)
                (let ((cp (char->integer (string-ref str i))))
                  (if (< cp #x10000)
                      (begin
                        (write-u8 (quotient cp 256) out)
                        (write-u8 (modulo cp 256) out))
                      (let* ((v (- cp #x10000))
                             (hi (+ #xD800 (quotient v 1024)))
                             (lo (+ #xDC00 (modulo v 1024))))
                        (write-u8 (quotient hi 256) out)
                        (write-u8 (modulo hi 256) out)
                        (write-u8 (quotient lo 256) out)
                        (write-u8 (modulo lo 256) out)))
                  (loop (+ i 1))))))))

    ;; #t when every byte is a well-formed scalar value. Overlongs, surrogates,
    ;; and code points above U+10FFFF are invalid. A well-formed vector can use
    ;; the native utf8->string path for every handling mode.
    (define (utf8-well-formed? bv)
      (let ((n (bytevector-length bv)))
        (let loop ((i 0))
          (if (>= i n)
              #t
              (let ((b0 (bytevector-u8-ref bv i)))
                (cond
                  ((< b0 #x80) (loop (+ i 1)))
                  ((and (<= #xC2 b0 #xDF) (< (+ i 1) n)
                        (= (quotient (bytevector-u8-ref bv (+ i 1)) 64) 2))
                   (loop (+ i 2)))
                  ((and (<= #xE0 b0 #xEF) (< (+ i 2) n)
                        (= (quotient (bytevector-u8-ref bv (+ i 1)) 64) 2)
                        (= (quotient (bytevector-u8-ref bv (+ i 2)) 64) 2))
                   (let* ((b1 (bytevector-u8-ref bv (+ i 1)))
                          (b2 (bytevector-u8-ref bv (+ i 2)))
                          (cp (+ (* (- b0 #xE0) 4096)
                                 (* (- b1 #x80) 64)
                                 (- b2 #x80))))
                     (if (or (< cp #x800) (<= #xD800 cp #xDFFF))
                         #f
                         (loop (+ i 3)))))
                  ((and (<= #xF0 b0 #xF4) (< (+ i 3) n)
                        (= (quotient (bytevector-u8-ref bv (+ i 1)) 64) 2)
                        (= (quotient (bytevector-u8-ref bv (+ i 2)) 64) 2)
                        (= (quotient (bytevector-u8-ref bv (+ i 3)) 64) 2))
                   (let* ((b1 (bytevector-u8-ref bv (+ i 1)))
                          (b2 (bytevector-u8-ref bv (+ i 2)))
                          (b3 (bytevector-u8-ref bv (+ i 3)))
                          (cp (+ (* (- b0 #xF0) 262144)
                                 (* (- b1 #x80) 4096)
                                 (* (- b2 #x80) 64)
                                 (- b3 #x80))))
                     (if (or (< cp #x10000) (> cp #x10FFFF))
                         #f
                         (loop (+ i 4)))))
                  (else #f)))))))

    (define (decode-utf-8-lossy bv mode)
      (let ((n (bytevector-length bv))
            (out (open-output-string)))
        (define (skip-or-replace i)
          (unless (eq? mode 'ignore)
            (write-char (integer->char #xFFFD) out))
          (loop (+ i 1)))
        (define (loop i)
          (if (>= i n)
              (get-output-string out)
              (let ((b0 (bytevector-u8-ref bv i)))
                (cond
                  ((< b0 #x80)
                   (write-char (integer->char b0) out)
                   (loop (+ i 1)))
                  ((and (<= #xC2 b0 #xDF) (< (+ i 1) n)
                        (= (quotient (bytevector-u8-ref bv (+ i 1)) 64) 2))
                   (let ((cp (+ (* (- b0 #xC0) 64)
                                (- (bytevector-u8-ref bv (+ i 1)) #x80))))
                     (write-char (integer->char cp) out)
                     (loop (+ i 2))))
                  ((and (<= #xE0 b0 #xEF) (< (+ i 2) n)
                        (= (quotient (bytevector-u8-ref bv (+ i 1)) 64) 2)
                        (= (quotient (bytevector-u8-ref bv (+ i 2)) 64) 2))
                   (let* ((b1 (bytevector-u8-ref bv (+ i 1)))
                          (b2 (bytevector-u8-ref bv (+ i 2)))
                          (cp (+ (* (- b0 #xE0) 4096)
                                 (* (- b1 #x80) 64)
                                 (- b2 #x80))))
                     (if (or (< cp #x800) (<= #xD800 cp #xDFFF))
                         (skip-or-replace i)
                         (begin (write-char (integer->char cp) out)
                                (loop (+ i 3))))))
                  ((and (<= #xF0 b0 #xF4) (< (+ i 3) n)
                        (= (quotient (bytevector-u8-ref bv (+ i 1)) 64) 2)
                        (= (quotient (bytevector-u8-ref bv (+ i 2)) 64) 2)
                        (= (quotient (bytevector-u8-ref bv (+ i 3)) 64) 2))
                   (let* ((b1 (bytevector-u8-ref bv (+ i 1)))
                          (b2 (bytevector-u8-ref bv (+ i 2)))
                          (b3 (bytevector-u8-ref bv (+ i 3)))
                          (cp (+ (* (- b0 #xF0) 262144)
                                 (* (- b1 #x80) 4096)
                                 (* (- b2 #x80) 64)
                                 (- b3 #x80))))
                     (if (or (< cp #x10000) (> cp #x10FFFF))
                         (skip-or-replace i)
                         (begin (write-char (integer->char cp) out)
                                (loop (+ i 4))))))
                  (else (skip-or-replace i))))))
        (loop 0)))

    (define (decode-utf-8 bv mode)
      (cond
        ((utf8-well-formed? bv) (utf8->string bv))
        ((eq? mode 'raise)
         (raise (%make-decoding-error "invalid UTF-8 sequence")))
        (else (decode-utf-8-lossy bv mode))))

    (define (normalize-eol-in str eol)
      (if (eq? eol 'none)
          str
          (let ((out (open-output-string))
                (n (string-length str)))
            (let loop ((i 0))
              (if (= i n)
                  (get-output-string out)
                  (let ((c (string-ref str i)))
                    (if (and (char=? c #\return)
                             (< (+ i 1) n)
                             (char=? (string-ref str (+ i 1)) #\newline))
                        (begin (write-char #\newline out) (loop (+ i 2)))
                        (begin (write-char c out) (loop (+ i 1))))))))))

    (define (normalize-eol-out str eol)
      (if (not (eq? eol 'crlf))
          str
          (let ((out (open-output-string))
                (n (string-length str)))
            (let loop ((i 0))
              (if (= i n)
                  (get-output-string out)
                  (let ((c (string-ref str i)))
                    (if (char=? c #\newline)
                        (begin (write-char #\return out) (write-char #\newline out))
                        (write-char c out))
                    (loop (+ i 1))))))))

    (define (bytevector->string bv transcoder)
      (unless (bytevector? bv)
        (error 'bytevector->string "expected bytevector" bv))
      (unless (transcoder? transcoder)
        (error 'bytevector->string "expected transcoder" transcoder))
      (let* ((kind (codec-kind (transcoder-codec transcoder)))
             (mode (transcoder-handling-mode transcoder))
             (raw (case kind
                    ((utf-8) (decode-utf-8 bv mode))
                    ((latin-1) (decode-latin-1 bv))
                    ((utf-16) (decode-utf-16 bv mode))
                    (else (error 'bytevector->string "unsupported codec" kind)))))
        (normalize-eol-in raw (transcoder-eol-style transcoder))))

    (define (string->bytevector str transcoder)
      (unless (string? str)
        (error 'string->bytevector "expected string" str))
      (unless (transcoder? transcoder)
        (error 'string->bytevector "expected transcoder" transcoder))
      (let* ((kind (codec-kind (transcoder-codec transcoder)))
             (mode (transcoder-handling-mode transcoder))
             (s (normalize-eol-out str (transcoder-eol-style transcoder))))
        (case kind
          ((utf-8) (string->utf8 s))
          ((latin-1) (encode-latin-1 s mode))
          ((utf-16) (encode-utf-16 s))
          (else (error 'string->bytevector "unsupported codec" kind)))))

    ;; ---- Transcoded Port ----

    (define (transcoded-port binary-port transcoder)
      (unless (binary-port? binary-port)
        (error 'transcoded-port "expected binary port" binary-port))
      (unless (transcoder? transcoder)
        (error 'transcoded-port "expected transcoder" transcoder))
      (let ((kind (codec-kind (transcoder-codec transcoder)))
            (eol (transcoder-eol-style transcoder))
            (mode (transcoder-handling-mode transcoder)))
        (cond
          ((input-port? binary-port)
           (let ((utf16-init? #f)
                 (utf16-le? #f)
                 (pending-u16 #f)
                 (pending-u8 #f)
                 (pending-raw '())
                 (pending-char #f))
             (define (read-u16-unit)
               (if pending-u16
                   (let ((u pending-u16))
                     (set! pending-u16 #f)
                     u)
                   (let ((b0 (read-u8 binary-port)))
                     (if (eof-object? b0)
                         b0
                         (let ((b1 (read-u8 binary-port)))
                           (if (eof-object? b1)
                               (if (eq? mode 'raise)
                                   (raise (%make-decoding-error "truncated UTF-16"))
                                   'truncated)
                               (if (not utf16-init?)
                                   (begin
                                     (set! utf16-init? #t)
                                     (cond
                                       ((and (= b0 #xFE) (= b1 #xFF))
                                        (set! utf16-le? #f)
                                        (read-u16-unit))
                                       ((and (= b0 #xFF) (= b1 #xFE))
                                        (set! utf16-le? #t)
                                        (read-u16-unit))
                                       (else
                                        (+ (* b0 256) b1))))
                                   (if utf16-le?
                                       (+ b0 (* b1 256))
                                       (+ (* b0 256) b1)))))))))
             (define (read-u8*)
               (if pending-u8
                   (let ((b pending-u8))
                     (set! pending-u8 #f)
                     b)
                   (read-u8 binary-port)))
             (define (queue-decoded! decoded)
               (let ((n (string-length decoded)))
                 (let loop ((i (- n 1)) (acc pending-raw))
                   (if (< i 1)
                       (set! pending-raw acc)
                       (loop (- i 1) (cons (string-ref decoded i) acc))))))
             (define (read-raw-char)
               (if (pair? pending-raw)
                   (let ((c (car pending-raw)))
                     (set! pending-raw (cdr pending-raw))
                     c)
                   (read-raw-byte)))
             (define (read-raw-byte)
               (case kind
                 ((latin-1)
                  (let ((b (read-u8 binary-port)))
                    (if (eof-object? b) b (integer->char b))))
                 ((utf-8)
                  (let utf8-loop ()
                    (let ((b0 (read-u8*)))
                      (cond
                        ((eof-object? b0) b0)
                        ((< b0 #x80) (integer->char b0))
                        (else
                         (let ((need (cond ((<= #xC2 b0 #xDF) 1)
                                           ((<= #xE0 b0 #xEF) 2)
                                           ((<= #xF0 b0 #xF4) 3)
                                           (else 0))))
                           (define (recover)
                             (cond
                               ((eq? mode 'raise)
                                (raise (%make-decoding-error "invalid UTF-8 sequence")))
                               ((eq? mode 'ignore) (utf8-loop))
                               (else (integer->char #xFFFD))))
                           (define (emit bv)
                             (let* ((decoded (decode-utf-8 bv mode))
                                    (n (string-length decoded)))
                               (if (= n 0)
                                   (utf8-loop)
                                   (begin
                                     (when (> n 1) (queue-decoded! decoded))
                                     (string-ref decoded 0)))))
                           (if (= need 0)
                               (recover)
                               (let ((bv (make-bytevector (+ need 1))))
                                 (bytevector-u8-set! bv 0 b0)
                                 (let collect ((k 1))
                                   (if (> k need)
                                       (emit bv)
                                       (let ((bk (read-u8*)))
                                         (cond
                                           ((eof-object? bk) (recover))
                                           ((not (<= #x80 bk #xBF))
                                            (set! pending-u8 bk)
                                            (recover))
                                           (else
                                            (bytevector-u8-set! bv k bk)
                                            (collect (+ k 1)))))))))))))))
                 (else
                  (let ((u (read-u16-unit)))
                    (cond
                      ((eof-object? u) u)
                      ((eq? u 'truncated)
                       (if (eq? mode 'ignore) (read-raw-char) (integer->char #xFFFD)))
                      ((<= #xD800 u #xDBFF)
                       (let ((u2 (read-u16-unit)))
                         (if (and (integer? u2) (<= #xDC00 u2 #xDFFF))
                             (integer->char (+ #x10000
                                               (* (- u #xD800) 1024)
                                               (- u2 #xDC00)))
                             (begin
                               (when (integer? u2)
                                 (set! pending-u16 u2))
                               (cond
                                 ((eq? mode 'raise)
                                  (raise (%make-decoding-error "invalid UTF-16 surrogate pair")))
                                 ((eq? mode 'ignore) (read-raw-char))
                                 (else (integer->char #xFFFD)))))))
                      ((<= #xDC00 u #xDFFF)
                       (cond
                         ((eq? mode 'raise)
                          (raise (%make-decoding-error "unpaired UTF-16 surrogate")))
                         ((eq? mode 'ignore) (read-raw-char))
                         (else (integer->char #xFFFD))))
                      (else (integer->char u)))))))
             (define (read-one)
               (if pending-char
                   (let ((c pending-char))
                     (set! pending-char #f)
                     c)
                   (let ((c (read-raw-char)))
                     (if (and (not (eq? eol 'none))
                              (char? c)
                              (char=? c #\return))
                         (let ((next (read-raw-char)))
                           (if (and (char? next) (char=? next #\newline))
                               #\newline
                               (begin
                                 (when (char? next)
                                   (set! pending-char next))
                                 #\return)))
                         c))))
             (make-custom-textual-input-port
               "transcoded-input"
               (lambda (str start count)
                 (let loop ((i 0))
                   (if (= i count)
                       i
                       (let ((ch (read-one)))
                         (if (eof-object? ch)
                             i
                             (begin
                               (string-set! str (+ start i) ch)
                               (loop (+ i 1))))))))
               #f
               #f
               (lambda () (close-port binary-port)))))
          ((output-port? binary-port)
           (make-custom-textual-output-port
             "transcoded-output"
             (lambda (str start count)
               (let* ((sub (substring str start (+ start count)))
                      (bv (string->bytevector sub transcoder)))
                 (write-bytevector bv binary-port)
                 count))
             #f
             #f
             (lambda () (close-port binary-port))
             (lambda () (flush-output-port binary-port))))
          (else
           (error 'transcoded-port "port is neither input nor output" binary-port)))))))
