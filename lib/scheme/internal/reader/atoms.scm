; Atomic literal readers (strings, characters, symbols, keywords, numbers)
; for (scheme internal reader).

; O(1) ASCII character class table:
;   1 = whitespace (also a delimiter and directive delimiter)
;   2 = token delimiter: ( ) [ ] { } " ; | ' ` ,
;   4 = directive-only delimiter: #
(define *char-class*
  (let ((bv (make-bytevector 128 0)))
    (for-each (lambda (cp) (bytevector-u8-set! bv cp 1))
              '(32 9 10 13 12 11))
    (for-each (lambda (ch) (bytevector-u8-set! bv (char->integer ch) 2))
              '(#\( #\) #\[ #\] #\{ #\} #\" #\; #\| #\' #\` #\,))
    (bytevector-u8-set! bv (char->integer #\#) 4)
    bv))

; O(1) ASCII hex digit lookup table (255 = invalid).
(define *hex-table*
  (let ((bv (make-bytevector 128 255)))
    (do ((i 0 (+ i 1))) ((= i 10))
      (bytevector-u8-set! bv (+ 48 i) i))
    (do ((i 0 (+ i 1))) ((= i 6))
      (bytevector-u8-set! bv (+ 65 i) (+ 10 i))
      (bytevector-u8-set! bv (+ 97 i) (+ 10 i)))
    bv))

(define (reader-whitespace? ch)
  (and (char? ch)
       (let ((cp (char->integer ch)))
         (and (< cp 128) (= (bytevector-u8-ref *char-class* cp) 1)))))

(define (reader-delimiter? ch)
  (if (eof-object? ch)
      #t
      (let ((cp (char->integer ch)))
        (if (< cp 128)
            (let ((cls (bytevector-u8-ref *char-class* cp)))
              (or (= cls 1) (= cls 2)))
            #f))))

; Directive name delimiters: all token delimiters plus '#'.
(define (directive-delimiter? ch)
  (if (eof-object? ch)
      #t
      (let ((cp (char->integer ch)))
        (and (< cp 128) (not (= (bytevector-u8-ref *char-class* cp) 0))))))

(define (hex-digit-value ch)
  (and (char? ch)
       (let ((cp (char->integer ch)))
         (and (< cp 128)
              (let ((d (bytevector-u8-ref *hex-table* cp)))
                (if (= d 255) #f d))))))

(define (valid-unicode-scalar? cp)
  (and (>= cp 0) (<= cp #x10FFFF)
       (not (and (>= cp #xD800) (<= cp #xDFFF)))))

; Reusable scratch string buffer on <read-ctx> so atom reads do not allocate
; a fresh string port per token.
(define (buf-grow! ctx buf cap needed)
  (let loop ((new-cap (* cap 2)))
    (if (< needed new-cap)
        (let ((nb (make-string new-cap #\space)))
          (do ((i 0 (+ i 1))) ((= i cap))
            (string-set! nb i (string-ref buf i)))
          (ctx-buf-set! ctx nb)
          nb)
        (loop (* new-cap 2)))))

(define (buf-push! ctx len ch)
  (let* ((buf (ctx-buf ctx))
         (cap (string-length buf))
         (b (if (< len cap) buf (buf-grow! ctx buf cap len))))
    (string-set! b len ch)
    (+ len 1)))

(define (buf-extract ctx len)
  (let* ((buf (ctx-buf ctx))
         (out (substring buf 0 len)))
    (when (> (string-length buf) 4096)
      (ctx-buf-set! ctx (make-string 64 #\space)))
    out))

(define (read-hex-scalar port who)
  (let loop ((val 0) (count 0))
    (let ((ch (peek-char port)))
      (cond
        ((eof-object? ch)
         (raise-read-error (string-append who ": unterminated hex escape")))
        ((char=? ch #\;)
         (read-char port)
         (if (= count 0)
             (raise-read-error (string-append who ": empty hex escape"))
             (if (valid-unicode-scalar? val)
                 (integer->char val)
                 (raise-read-error (string-append who ": invalid unicode scalar value")))))
        (else
         (let ((d (hex-digit-value ch)))
           (if d
               (begin
                 (read-char port)
                 (let ((next (+ (* val 16) d)))
                   (if (> next #x10FFFF)
                       (raise-read-error (string-append who ": hex escape out of range"))
                       (loop next (+ count 1)))))
               (raise-read-error (string-append who ": invalid hex escape")))))))))

(define (read-intraline-ws port)
  (let loop ()
    (let ((ch (peek-char port)))
      (when (and (char? ch) (or (char=? ch #\space) (char=? ch #\tab)))
        (read-char port)
        (loop)))))

(define (read-string-literal ctx port)
  (let loop ((len 0))
    (let ((ch (read-char port)))
      (cond
        ((eof-object? ch)
         (raise-read-error "unterminated string literal"))
        ((char=? ch #\")
         (buf-extract ctx len))
        ((char=? ch *backslash-char*)
         (let ((esc (read-char port)))
           (cond
             ((eof-object? esc)
              (raise-read-error "unterminated string escape"))
             ((char=? esc #\a) (loop (buf-push! ctx len #\alarm)))
             ((char=? esc #\b) (loop (buf-push! ctx len #\backspace)))
             ((char=? esc #\t) (loop (buf-push! ctx len #\tab)))
             ((char=? esc #\n) (loop (buf-push! ctx len #\newline)))
             ((char=? esc #\r) (loop (buf-push! ctx len #\return)))
             ((char=? esc #\") (loop (buf-push! ctx len #\")))
             ((char=? esc *backslash-char*) (loop (buf-push! ctx len *backslash-char*)))
             ((char=? esc #\|) (loop (buf-push! ctx len #\|)))
             ((or (char=? esc #\x) (char=? esc #\X))
              (loop (buf-push! ctx len (read-hex-scalar port "string"))))
             ((or (char=? esc #\space) (char=? esc #\tab)
                  (char=? esc #\newline) (char=? esc #\return))
              ; R7RS intraline whitespace line continuation
              (let skip-eol ((c esc))
                (cond
                  ((or (char=? c #\space) (char=? c #\tab))
                   (let ((nx (read-char port)))
                     (if (eof-object? nx)
                         (raise-read-error "unterminated string continuation")
                         (skip-eol nx))))
                  ((char=? c #\return)
                   (when (and (char? (peek-char port)) (char=? (peek-char port) #\newline))
                     (read-char port))
                   (read-intraline-ws port)
                   (loop len))
                  ((char=? c #\newline)
                   (read-intraline-ws port)
                   (loop len))
                  (else
                   (raise-read-error "invalid string line continuation")))))
             (else
              (raise-read-error "unknown string escape")))))
        (else
         (loop (buf-push! ctx len ch)))))))

(define *named-chars*
  '(("alarm" . #\alarm)
    ("backspace" . #\backspace)
    ("delete" . #\delete)
    ("escape" . #\escape)
    ("newline" . #\newline)
    ("nul" . #\null)
    ("null" . #\null)
    ("return" . #\return)
    ("space" . #\space)
    ("tab" . #\tab)
    ("vtab" . #\x0b)
    ("page" . #\x0c)))

(define (read-char-literal ctx port)
  (let ((first (read-char port)))
    (when (eof-object? first)
      (raise-read-error "unexpected EOF in character literal"))
    (if (reader-delimiter? (peek-char port))
        first
        (let loop ((len (buf-push! ctx 0 first)))
          (let ((ch (peek-char port)))
            (if (reader-delimiter? ch)
                (let* ((name (buf-extract ctx len))
                       (lower (ascii-downcase-string name))
                       (hit (assoc lower *named-chars*)))
                  (cond
                    (hit (cdr hit))
                    ((and (> len 1)
                          (char=? (string-ref lower 0) #\x))
                     (let hloop ((i 1) (val 0))
                       (if (= i len)
                           (if (valid-unicode-scalar? val)
                               (integer->char val)
                               (raise-read-error "invalid unicode character scalar"))
                           (let ((d (hex-digit-value (string-ref lower i))))
                             (if (and d (<= (+ (* val 16) d) #x10FFFF))
                                 (hloop (+ i 1) (+ (* val 16) d))
                                 (raise-read-error "invalid hex character literal"))))))
                    (else
                     (raise-read-error (string-append "unknown character name: #\\" name)))))
                (loop (buf-push! ctx len (read-char port)))))))))

; Read a |...| barred identifier segment (opening '|' already consumed).
; Returns the updated buffer length.
(define (read-barred-segment! ctx port len)
  (let loop ((len len))
    (let ((ch (read-char port)))
      (cond
        ((eof-object? ch)
         (raise-read-error "unterminated |...| identifier"))
        ((char=? ch #\|) len)
        ((char=? ch *backslash-char*)
         (let ((esc (read-char port)))
           (cond
             ((eof-object? esc)
              (raise-read-error "unterminated escape in |...| identifier"))
             ((char=? esc #\a) (loop (buf-push! ctx len #\alarm)))
             ((char=? esc #\b) (loop (buf-push! ctx len #\backspace)))
             ((char=? esc #\t) (loop (buf-push! ctx len #\tab)))
             ((char=? esc #\n) (loop (buf-push! ctx len #\newline)))
             ((char=? esc #\r) (loop (buf-push! ctx len #\return)))
             ((char=? esc #\|) (loop (buf-push! ctx len #\|)))
             ((char=? esc *backslash-char*) (loop (buf-push! ctx len *backslash-char*)))
             ((char=? esc #\") (loop (buf-push! ctx len #\")))
             ((or (char=? esc #\x) (char=? esc #\X))
              (loop (buf-push! ctx len (read-hex-scalar port "symbol"))))
             (else
              (raise-read-error "unknown escape in |...| identifier")))))
        (else
         (loop (buf-push! ctx len ch)))))))

; Fast pre-filter: unprefixed R7RS numbers can only start with '0'..'9',
; '+'/'-' (when length > 1), or '.' followed by '0'..'9'.
(define (maybe-number-token? tok len)
  (and (> len 0)
       (let ((c0 (char->integer (string-ref tok 0))))
         (or (and (>= c0 48) (<= c0 57))
             (and (> len 1)
                  (or (= c0 43) (= c0 45)
                      (and (= c0 46)
                           (let ((c1 (char->integer (string-ref tok 1))))
                             (and (>= c1 48) (<= c1 57))))))))))

; Read a general token (symbol, number, or colon-keyword).
; Handles mixed barred identifiers like foo|a b|bar.
(define (read-token-atom ctx port state first-ch)
  (when (char=? first-ch *backslash-char*)
    (raise-read-error "unexpected '\\' in identifier"))
  (let* ((fold? (reader-state-fold-case? state))
         (has-bar? (char=? first-ch #\|))
         (len0 (if has-bar?
                   (read-barred-segment! ctx port 0)
                   (buf-push! ctx 0 (if fold? (ascii-downcase-char first-ch) first-ch)))))
    (let loop ((len len0) (bar? has-bar?))
      (let ((ch (peek-char port)))
        (cond
          ((eof-object? ch)
           (finish-token-atom ctx state len bar?))
          ((char=? ch #\|)
           (read-char port)
           (loop (read-barred-segment! ctx port len) #t))
          ((reader-delimiter? ch)
           (finish-token-atom ctx state len bar?))
          ((char=? ch *backslash-char*)
           (raise-read-error "unexpected '\\' in identifier"))
          (else
           (read-char port)
           (loop (buf-push! ctx len (if fold? (ascii-downcase-char ch) ch)) bar?)))))))

(define (finish-token-atom ctx state len bar?)
  (let ((tok (buf-extract ctx len)))
    (cond
      (bar? (string->symbol tok))
      ((and (= len 1) (char=? (string-ref tok 0) #\.))
       (raise-read-error "unexpected '.'"))
      ((and (reader-state-colon-keyword? state)
            (>= len 2)
            (char=? (string-ref tok (- len 1)) #\:))
       (string->keyword (substring tok 0 (- len 1))))
      ((maybe-number-token? tok len)
       (let ((num (npl_number_from_string tok)))
         (if num
             num
             (let* ((c0 (char->integer (string-ref tok 0)))
                    (c1 (if (> len 1) (char->integer (string-ref tok 1)) 0))
                    (c2 (if (> len 2) (char->integer (string-ref tok 2)) 0))
                    (digit? (lambda (c) (and (>= c 48) (<= c 57)))))
               (if (or (digit? c0)
                       (and (= c0 46) (digit? c1))
                       (and (or (= c0 43) (= c0 45))
                            (or (digit? c1)
                                (and (= c1 46) (digit? c2)))))
                   (raise-read-error (string-append "invalid number: " tok))
                   (string->symbol tok))))))
      (else
       (string->symbol tok)))))

; Read a keyword after "#:" has been consumed.
(define (read-hash-keyword ctx port state)
  (let ((ch (peek-char port)))
    (when (or (eof-object? ch)
              (and (reader-delimiter? ch) (not (char=? ch #\|))))
      (raise-read-error "expected keyword name after #:"))
    (let ((fold? (reader-state-fold-case? state)))
      (let loop ((len 0))
        (let ((c (peek-char port)))
          (cond
            ((eof-object? c)
             (string->keyword (buf-extract ctx len)))
            ((char=? c #\|)
             (read-char port)
             (loop (read-barred-segment! ctx port len)))
            ((reader-delimiter? c)
             (string->keyword (buf-extract ctx len)))
            (else
             (read-char port)
             (loop (buf-push! ctx len (if fold? (ascii-downcase-char c) c))))))))))
