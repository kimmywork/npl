;; (npl json) — Pure-NPL RFC 8259 / SRFI 180 JSON parser and serializer.
(define-library (npl json)
  (export json-error? json-error-reason
          json-null json-null? json-object-key-type
          json-nesting-depth-limit json-number-of-character-limit
          json-read json-write
          string->json json->string
          json-fold json-generator json-accumulator
          json-lines-read json-sequence-read
          ;; Exact numbers & raw lexical preservation
          json-number-type
          json-raw-number? make-json-raw-number
          json-raw-number-string json-raw-number->decimal json-raw-number->number
          ;; RFC 8785 JSON Canonicalization Scheme (JCS)
          json-canonicalize json->canonical-string
          ;; RFC 6901 JSON Pointer
          json-pointer-error? json-pointer-error-reason
          json-pointer-parse json-pointer-format json-pointer-get)
  (import (scheme base)
          (scheme char)
          (scheme inexact)
          (scheme case-lambda)
          (only (npl hashtable)
                make-hash-table hash-table-ref/default hash-table-set!)
          (npl decimal))
  (begin
    (define-record-type <json-error>
      (make-json-error reason)
      json-error?
      (reason json-error-reason))

    (define (json-raise msg)
      (raise (make-json-error msg)))

    (define json-null (make-parameter 'null))
    (define (json-null? obj)
      (eq? obj (json-null)))
    (define json-object-key-type (make-parameter 'symbol))
    (define json-nesting-depth-limit (make-parameter +inf.0))
    (define json-number-of-character-limit (make-parameter +inf.0))
    (define json-number-type (make-parameter 'inexact))

    (define-record-type <json-raw-number>
      (%make-json-raw-number lexeme)
      json-raw-number?
      (lexeme %json-raw-number-lexeme))

    (define (json-raw-number-string rn)
      (unless (json-raw-number? rn)
        (error "json-raw-number-string: expected json-raw-number" rn))
      (string-copy (%json-raw-number-lexeme rn)))

    ;; RFC 8259 §6 number grammar: [ "-" ] int [ frac ] [ exp ]
    (define (valid-json-number-string? str)
      (let ((n (string-length str)))
        (define (d? ch) (and (char>=? ch #\0) (char<=? ch #\9)))
        (define (scan-digits i)
          (if (and (< i n) (d? (string-ref str i)))
              (scan-digits (+ i 1))
              i))
        (if (= n 0)
            #f
            (let* ((i (if (char=? (string-ref str 0) #\-) 1 0)))
              (and (< i n)
                   (let ((i (cond
                              ((char=? (string-ref str i) #\0) (+ i 1))
                              ((and (char>=? (string-ref str i) #\1)
                                    (char<=? (string-ref str i) #\9))
                               (scan-digits (+ i 1)))
                              (else #f))))
                     (and i
                          (let ((i (if (and (< i n) (char=? (string-ref str i) #\.))
                                       (let ((j (scan-digits (+ i 1))))
                                         (if (> j (+ i 1)) j #f))
                                       i)))
                            (and i
                                 (let ((i (if (and (< i n)
                                                   (or (char=? (string-ref str i) #\e)
                                                       (char=? (string-ref str i) #\E)))
                                              (let* ((j (+ i 1))
                                                     (j (if (and (< j n)
                                                                 (or (char=? (string-ref str j) #\+)
                                                                     (char=? (string-ref str j) #\-)))
                                                            (+ j 1) j))
                                                     (k (scan-digits j)))
                                                (if (> k j) k #f))
                                              i)))
                                   (and i (= i n))))))))))))

    (define (make-json-raw-number str)
      (unless (and (string? str) (valid-json-number-string? str))
        (json-raise "make-json-raw-number: invalid JSON number syntax"))
      (%make-json-raw-number (string-copy str)))

    (define (json-raw-number->decimal rn)
      (unless (json-raw-number? rn)
        (error "json-raw-number->decimal: expected json-raw-number" rn))
      (string->decimal (%json-raw-number-lexeme rn)))

    (define (json-raw-number->number rn)
      (unless (json-raw-number? rn)
        (error "json-raw-number->number: expected json-raw-number" rn))
      (string->number (%json-raw-number-lexeme rn)))

    ;; ---- Input source abstraction (port or char generator) ----

    ;; One-character lookahead belongs to the generator procedure, not to a
    ;; single <json-src> wrapper: json-read and a recreated json-generator
    ;; must see the character already peeked by the previous top-level read.
    ;; The cache vector is #(has-peek? peeked-char-or-eof).
    (define generator-caches (make-hash-table eq?))

    (define (generator-cache gen)
      (or (hash-table-ref/default generator-caches gen #f)
          (let ((cache (vector #f #f)))
            (hash-table-set! generator-caches gen cache)
            cache)))

    (define-record-type <json-src>
      (%make-json-src port gen cache count limit)
      json-src?
      (port src-port)
      (gen src-gen)
      (cache src-cache)
      (count src-count src-count-set!)
      (limit src-limit))

    (define (make-json-src port-or-gen)
      (let ((limit (json-number-of-character-limit)))
        (cond
          ((input-port? port-or-gen)
           (%make-json-src port-or-gen #f #f 0 limit))
          ((procedure? port-or-gen)
           (%make-json-src #f port-or-gen (generator-cache port-or-gen) 0 limit))
          (else
           (json-raise "expected textual input port or character generator")))))

    (define (src-peek-char src)
      (let ((p (src-port src)))
        (if p
            (peek-char p)
            (let ((cache (src-cache src)))
              (if (vector-ref cache 0)
                  (vector-ref cache 1)
                  (let ((ch ((src-gen src))))
                    (unless (or (eof-object? ch) (char? ch))
                      (json-raise "character generator must yield char or eof-object"))
                    (vector-set! cache 0 #t)
                    (vector-set! cache 1 ch)
                    ch))))))

    (define (src-read-char src)
      (let ((ch (let ((p (src-port src)))
                  (if p
                      (read-char p)
                      (let* ((cache (src-cache src))
                             (cached? (vector-ref cache 0)))
                        (if cached?
                            (let ((c (vector-ref cache 1)))
                              ;; Keep a cached eof as the generator's terminal
                              ;; state; consume cached characters.
                              (if (eof-object? c)
                                  c
                                  (begin
                                    (vector-set! cache 0 #f)
                                    (vector-set! cache 1 #f)
                                    c)))
                            (let ((c ((src-gen src))))
                              (unless (or (eof-object? c) (char? c))
                                (json-raise "character generator must yield char or eof-object"))
                              c)))))))
        (when (char? ch)
          (let ((next (+ (src-count src) 1))
                (lim (src-limit src)))
            (src-count-set! src next)
            (when (and (number? lim) (> next lim))
              (json-raise "JSON input exceeds json-number-of-character-limit"))))
        ch))

    ;; ---- Output sink abstraction (port or accumulator) ----

    (define (validate-sink sink)
      (unless (or (output-port? sink) (procedure? sink))
        (json-raise "expected textual output port or accumulator procedure"))
      sink)

    (define (sink-write-char ch sink)
      (if (output-port? sink)
          (write-char ch sink)
          (sink ch)))

    (define (sink-write-string str sink)
      (if (output-port? sink)
          (write-string str sink)
          (sink str)))

    (define (sink-write-substring str start end sink)
      (if (output-port? sink)
          (write-string str sink start end)
          (sink (substring str start end))))

    ;; ---- Reader ----

    (define (json-ws? ch)
      (or (char=? ch #\space)
          (char=? ch #\tab)
          (char=? ch #\newline)
          (char=? ch #\return)))

    (define (json-skip-ws src)
      (let ((ch (src-peek-char src)))
        (when (and (char? ch) (json-ws? ch))
          (src-read-char src)
          (json-skip-ws src))))

    (define (hex-digit-val ch)
      (cond
        ((and (char>=? ch #\0) (char<=? ch #\9))
         (- (char->integer ch) (char->integer #\0)))
        ((and (char>=? ch #\a) (char<=? ch #\f))
         (+ 10 (- (char->integer ch) (char->integer #\a))))
        ((and (char>=? ch #\A) (char<=? ch #\F))
         (+ 10 (- (char->integer ch) (char->integer #\A))))
        (else #f)))

    (define (read-hex4 src)
      (let loop ((i 0) (acc 0))
        (if (= i 4)
            acc
            (let ((ch (src-read-char src)))
              (when (eof-object? ch)
                (json-raise "unexpected EOF in \\u escape"))
              (let ((v (hex-digit-val ch)))
                (unless v (json-raise "invalid hex digit in \\u escape"))
                (loop (+ i 1) (+ (* acc 16) v)))))))

    (define json-escape-char (string-ref "\\" 0))

    (define (read-json-string src)
      (let ((open (src-read-char src)))
        (unless (and (char? open) (char=? open #\"))
          (json-raise "expected '\"'")))
      (let ((out (open-output-string)))
        (let loop ()
          (let ((ch (src-read-char src)))
            (cond
              ((eof-object? ch) (json-raise "unterminated JSON string"))
              ((char=? ch #\") (get-output-string out))
              ((< (char->integer ch) #x20)
               (json-raise "unescaped control character in JSON string"))
              ((char=? ch json-escape-char)
               (let ((esc (src-read-char src)))
                 (when (eof-object? esc)
                   (json-raise "unterminated escape in JSON string"))
                 (case esc
                   ((#\") (write-char #\" out))
                   ((#\\) (write-char #\\ out))
                   ((#\/) (write-char #\/ out))
                   ((#\b) (write-char #\backspace out))
                   ((#\f) (write-char (integer->char 12) out))
                   ((#\n) (write-char #\newline out))
                   ((#\r) (write-char #\return out))
                   ((#\t) (write-char #\tab out))
                   ((#\u)
                    (let ((u1 (read-hex4 src)))
                      (cond
                        ((and (>= u1 #xD800) (<= u1 #xDBFF))
                         (let ((c1 (src-read-char src)) (c2 (src-read-char src)))
                           (unless (and (char? c1) (char=? c1 json-escape-char)
                                        (char? c2) (char=? c2 #\u))
                             (json-raise "expected low surrogate after high surrogate"))
                           (let ((u2 (read-hex4 src)))
                             (unless (and (>= u2 #xDC00) (<= u2 #xDFFF))
                               (json-raise "invalid low surrogate"))
                             (write-char
                               (integer->char
                                 (+ #x10000
                                    (* (- u1 #xD800) #x400)
                                    (- u2 #xDC00)))
                               out))))
                        ((and (>= u1 #xDC00) (<= u1 #xDFFF))
                         (json-raise "unpaired low surrogate"))
                        (else
                         (write-char (integer->char u1) out)))))
                   (else (json-raise "invalid escape sequence in JSON string"))))
               (loop))
              (else
               (write-char ch out)
               (loop)))))))

    (define (expect-literal src expected value)
      (let ((len (string-length expected)))
        (let loop ((i 0))
          (if (= i len)
              value
              (let ((ch (src-read-char src)))
                (if (and (char? ch) (char=? ch (string-ref expected i)))
                    (loop (+ i 1))
                    (json-raise (string-append "invalid literal, expected " expected))))))))

    (define (digit? ch)
      (and (char? ch) (char>=? ch #\0) (char<=? ch #\9)))

    (define (read-json-number src)
      (let ((out (open-output-string)))
        (define (consume!)
          (let ((c (src-read-char src)))
            (write-char c out)
            c))
        (when (and (char? (src-peek-char src)) (char=? (src-peek-char src) #\-))
          (consume!))
        (let ((ch (src-peek-char src)))
          (cond
            ((not (digit? ch)) (json-raise "invalid JSON number"))
            ((char=? ch #\0)
             (consume!)
             (when (digit? (src-peek-char src))
               (json-raise "leading zeros not allowed in JSON number")))
            (else
             (let loop ()
               (when (digit? (src-peek-char src))
                 (consume!)
                 (loop))))))
        (let ((is-float #f))
          (when (and (char? (src-peek-char src)) (char=? (src-peek-char src) #\.))
            (set! is-float #t)
            (consume!)
            (unless (digit? (src-peek-char src))
              (json-raise "expected digit after decimal point"))
            (let loop ()
              (when (digit? (src-peek-char src))
                (consume!)
                (loop))))
          (when (and (char? (src-peek-char src))
                     (or (char=? (src-peek-char src) #\e)
                         (char=? (src-peek-char src) #\E)))
            (set! is-float #t)
            (consume!)
            (when (and (char? (src-peek-char src))
                       (or (char=? (src-peek-char src) #\+)
                           (char=? (src-peek-char src) #\-)))
              (consume!))
            (unless (digit? (src-peek-char src))
              (json-raise "expected digit in exponent"))
            (let ((significant 0) (seen-nonzero #f))
              (let loop ()
                (let ((ch (src-peek-char src)))
                  (when (digit? ch)
                    (if (or seen-nonzero (not (char=? ch #\0)))
                        (begin
                          (set! seen-nonzero #t)
                          (set! significant (+ significant 1))
                          (when (> significant 4)
                            (json-raise "JSON exponent is too large")))
                        #f)
                    (consume!)
                    (loop))))))
          (let ((s (get-output-string out))
                (mode (json-number-type)))
            (cond
              ((eq? mode 'raw)
               (%make-json-raw-number s))
              ((eq? mode 'exact)
               (if is-float
                   (guard (e (else (json-raise (if (error-object? e)
                                                   (error-object-message e)
                                                   "failed to parse exact JSON number"))))
                     (string->decimal s))
                   (let ((n (string->number s)))
                     (unless n (json-raise "failed to parse JSON integer"))
                     n)))
              (else
               (let ((n (string->number s)))
                 (unless n (json-raise "failed to parse JSON number"))
                 (if is-float (inexact n) n))))))))

    ;; Streaming token generator (SRFI 180)
    (define json-generator
      (case-lambda
        (() (json-generator (current-input-port)))
        ((port-or-gen)
         (let ((src (make-json-src port-or-gen))
               (stack '())
               (max-depth (json-nesting-depth-limit))
               (done #f))
           (define (push-state! st)
             (when (and (number? max-depth) (> (+ (length stack) 1) max-depth))
               (json-raise "JSON nesting depth limit exceeded"))
             (set! stack (cons st stack)))
           (define (read-value!)
             (json-skip-ws src)
             (let ((ch (src-peek-char src)))
               (cond
                 ((eof-object? ch) (json-raise "unexpected EOF"))
                 ((char=? ch #\{)
                  (src-read-char src)
                  (push-state! 'object-start)
                  'object-start)
                 ((char=? ch #\[)
                  (src-read-char src)
                  (push-state! 'array-start)
                  'array-start)
                 ((char=? ch #\") (read-json-string src))
                 ((char=? ch #\t) (expect-literal src "true" #t))
                 ((char=? ch #\f) (expect-literal src "false" #f))
                 ((char=? ch #\n) (expect-literal src "null" (json-null)))
                 ((or (char=? ch #\-) (digit? ch)) (read-json-number src))
                 (else (json-raise "unexpected character in JSON")))))
           (lambda ()
             (if done
                 (eof-object)
                 (if (null? stack)
                     (begin
                       (json-skip-ws src)
                       (if (eof-object? (src-peek-char src))
                           (begin (set! done #t) (eof-object))
                           (let ((v (read-value!)))
                             (when (null? stack) (set! done #t))
                             v)))
                     (let ((top (car stack)))
                       (json-skip-ws src)
                       (case top
                         ((array-start)
                          (if (and (char? (src-peek-char src))
                                   (char=? (src-peek-char src) #\]))
                              (begin
                                (src-read-char src)
                                (set! stack (cdr stack))
                                (when (null? stack) (set! done #t))
                                'array-end)
                              (begin
                                (set-car! stack 'array-next)
                                (read-value!))))
                         ((array-next)
                          (let ((ch (src-peek-char src)))
                            (cond
                              ((and (char? ch) (char=? ch #\]))
                               (src-read-char src)
                               (set! stack (cdr stack))
                               (when (null? stack) (set! done #t))
                               'array-end)
                              ((and (char? ch) (char=? ch #\,))
                               (src-read-char src)
                               (read-value!))
                              (else (json-raise "expected ',' or ']' in array")))))
                         ((object-start)
                          (let ((ch (src-peek-char src)))
                            (cond
                              ((and (char? ch) (char=? ch #\}))
                               (src-read-char src)
                               (set! stack (cdr stack))
                               (when (null? stack) (set! done #t))
                               'object-end)
                              ((and (char? ch) (char=? ch #\"))
                               (set-car! stack 'object-colon)
                               (read-json-string src))
                              (else (json-raise "expected string key or '}' in object")))))
                         ((object-colon)
                          (let ((ch (src-read-char src)))
                            (unless (and (char? ch) (char=? ch #\:))
                              (json-raise "expected ':' after object key"))
                            (set-car! stack 'object-next)
                            (read-value!)))
                         ((object-next)
                          (let ((ch (src-peek-char src)))
                            (cond
                              ((and (char? ch) (char=? ch #\}))
                               (src-read-char src)
                               (set! stack (cdr stack))
                               (when (null? stack) (set! done #t))
                               'object-end)
                              ((and (char? ch) (char=? ch #\,))
                               (src-read-char src)
                               (json-skip-ws src)
                               (unless (and (char? (src-peek-char src))
                                            (char=? (src-peek-char src) #\"))
                                 (json-raise "expected string key after ','"))
                               (set-car! stack 'object-colon)
                               (read-json-string src))
                              (else (json-raise "expected ',' or '}' in object"))))))))))))))

    (define json-fold
      (case-lambda
        ((proc array-start array-end object-start object-end seed)
         (json-fold proc array-start array-end object-start object-end seed
                    (current-input-port)))
        ((proc array-start array-end object-start object-end seed port-or-gen)
         (let ((gen (json-generator port-or-gen)))
           (let loop ((seeds (list seed)))
             (let ((tok (gen)))
               (cond
                 ((eof-object? tok) (car seeds))
                 ((eq? tok 'array-start)
                  (loop (cons (array-start (car seeds)) seeds)))
                 ((eq? tok 'array-end)
                  (let ((finished (array-end (car seeds))))
                    (loop (cons (proc finished (cadr seeds)) (cddr seeds)))))
                 ((eq? tok 'object-start)
                  (loop (cons (object-start (car seeds)) seeds)))
                 ((eq? tok 'object-end)
                  (let ((finished (object-end (car seeds))))
                    (loop (cons (proc finished (cadr seeds)) (cddr seeds)))))
                 (else
                  (loop (cons (proc tok (car seeds)) (cdr seeds)))))))))))

    (define (read-datum src depth)
      (let ((max-depth (json-nesting-depth-limit)))
        (when (and (number? max-depth) (> depth max-depth))
          (json-raise "JSON nesting depth limit exceeded")))
      (json-skip-ws src)
      (let ((ch (src-peek-char src)))
        (cond
          ((eof-object? ch) (eof-object))
          ((char=? ch #\") (read-json-string src))
          ((char=? ch #\t) (expect-literal src "true" #t))
          ((char=? ch #\f) (expect-literal src "false" #f))
          ((char=? ch #\n) (expect-literal src "null" (json-null)))
          ((or (char=? ch #\-) (digit? ch)) (read-json-number src))
          ((char=? ch #\[)
           (src-read-char src)
           (json-skip-ws src)
           (if (and (char? (src-peek-char src)) (char=? (src-peek-char src) #\]))
               (begin (src-read-char src) '#())
               (let loop ((acc '()))
                 (let ((v (read-datum src (+ depth 1))))
                   (when (eof-object? v) (json-raise "unexpected EOF in array"))
                   (json-skip-ws src)
                   (let ((sep (src-read-char src)))
                     (cond
                       ((and (char? sep) (char=? sep #\]))
                        (list->vector (reverse (cons v acc))))
                       ((and (char? sep) (char=? sep #\,))
                        (loop (cons v acc)))
                       (else (json-raise "expected ',' or ']' in array"))))))))
          ((char=? ch #\{)
           (src-read-char src)
           (json-skip-ws src)
           (if (and (char? (src-peek-char src)) (char=? (src-peek-char src) #\}))
               (begin (src-read-char src) '())
               (let ((key-type (json-object-key-type)))
                 (let loop ((acc '()))
                   (json-skip-ws src)
                   (let* ((kstr (read-json-string src))
                          (key (if (eq? key-type 'string) kstr (string->symbol kstr))))
                     (json-skip-ws src)
                     (let ((colon (src-read-char src)))
                       (unless (and (char? colon) (char=? colon #\:))
                         (json-raise "expected ':' in object")))
                     (let ((v (read-datum src (+ depth 1))))
                       (when (eof-object? v) (json-raise "unexpected EOF in object"))
                       (json-skip-ws src)
                       (let ((sep (src-read-char src)))
                         (cond
                           ((and (char? sep) (char=? sep #\}))
                            (reverse (cons (cons key v) acc)))
                           ((and (char? sep) (char=? sep #\,))
                            (loop (cons (cons key v) acc)))
                           (else (json-raise "expected ',' or '}' in object"))))))))))
          (else (json-raise "unexpected character in JSON")))))

    (define json-read
      (case-lambda
        (() (json-read (current-input-port)))
        ((port-or-gen)
         (read-datum (make-json-src port-or-gen) 0))))

    (define (string->json str)
      (let* ((src (make-json-src (open-input-string str)))
             (v (read-datum src 0)))
        (when (eof-object? v) (json-raise "empty JSON input"))
        (json-skip-ws src)
        (unless (eof-object? (src-peek-char src))
          (json-raise "trailing characters after JSON value"))
        v))

    (define json-lines-read
      (case-lambda
        (() (json-lines-read (current-input-port)))
        ((port-or-gen)
         (let ((src (make-json-src port-or-gen)))
           (lambda ()
             (src-count-set! src 0)
             (read-datum src 0))))))

    (define json-sequence-read
      (case-lambda
        (() (json-sequence-read (current-input-port)))
        ((port-or-gen)
         (let ((src (make-json-src port-or-gen)))
           (lambda ()
             (src-count-set! src 0)
             (let skip-rs ()
               (json-skip-ws src)
               (let ((ch (src-peek-char src)))
                 (when (and (char? ch) (= (char->integer ch) 30))
                   (src-read-char src)
                   (skip-rs))))
             (read-datum src 0))))))

    ;; ---- Writer ----

    (define hex-chars "0123456789abcdef")

    (define (write-hex4 n sink)
      (sink-write-char (string-ref hex-chars (remainder (quotient n 4096) 16)) sink)
      (sink-write-char (string-ref hex-chars (remainder (quotient n 256) 16)) sink)
      (sink-write-char (string-ref hex-chars (remainder (quotient n 16) 16)) sink)
      (sink-write-char (string-ref hex-chars (remainder n 16)) sink))

    (define (write-json-string str sink)
      (sink-write-char #\" sink)
      (let ((len (string-length str)))
        (let loop ((i 0) (run-start 0))
          (if (>= i len)
              (when (< run-start len)
                (sink-write-substring str run-start len sink))
              (let* ((ch (string-ref str i))
                     (cp (char->integer ch)))
                (if (or (char=? ch #\")
                        (char=? ch json-escape-char)
                        (< cp #x20))
                    (begin
                      (when (< run-start i)
                        (sink-write-substring str run-start i sink))
                      (cond
                        ((char=? ch #\") (sink-write-string "\\\"" sink))
                        ((char=? ch json-escape-char) (sink-write-string "\\\\" sink))
                        ((char=? ch #\backspace) (sink-write-string "\\b" sink))
                        ((= cp 12) (sink-write-string "\\f" sink))
                        ((char=? ch #\newline) (sink-write-string "\\n" sink))
                        ((char=? ch #\return) (sink-write-string "\\r" sink))
                        ((char=? ch #\tab) (sink-write-string "\\t" sink))
                        (else
                         (sink-write-string "\\u" sink)
                         (write-hex4 cp sink)))
                      (loop (+ i 1) (+ i 1)))
                    (loop (+ i 1) run-start))))))
      (sink-write-char #\" sink))

    ;; Exact non-integer rationals are serialized through their finite
    ;; inexact value, preserving the existing NPL behavior; do the conversion
    ;; during preflight so an overflowing rational is rejected before any
    ;; output is emitted.  This policy is shared by json-write and
    ;; json-accumulator/write-json-scalar.
    (define (json-number-value obj)
      (unless (and (number? obj) (real? obj))
        (json-raise "JSON number must be a real number"))
      (let ((n (if (and (exact? obj) (not (integer? obj)))
                   (inexact obj)
                   obj)))
        (unless (and (real? n) (finite? n))
          (json-raise "JSON number must convert to a finite real number"))
        n))

    (define (write-json-scalar obj sink null-val)
      (cond
        ((eq? obj null-val) (sink-write-string "null" sink))
        ((eq? obj #t) (sink-write-string "true" sink))
        ((eq? obj #f) (sink-write-string "false" sink))
        ((decimal? obj)
         (sink-write-string (decimal->string obj) sink))
        ((json-raw-number? obj)
         (sink-write-string (json-raw-number-string obj) sink))
        ((number? obj)
         (sink-write-string (number->string (json-number-value obj)) sink))
        ((string? obj) (write-json-string obj sink))
        (else (json-raise "unsupported scalar value in JSON writer"))))

    ;; Validate entire datum before emitting any bytes (SRFI 180 requirement).
    (define (validate-datum-at obj null-val depth)
      (let ((max-depth (json-nesting-depth-limit)))
        (when (and (number? max-depth) (> depth max-depth))
          (json-raise "JSON nesting depth limit exceeded while writing")))
      (cond
        ((or (eq? obj null-val) (boolean? obj) (string? obj)) #t)
        ((or (decimal? obj) (json-raw-number? obj)) #t)
        ((number? obj)
         (json-number-value obj)
         #t)
        ((vector? obj)
         (let ((len (vector-length obj)))
           (let loop ((i 0))
             (when (< i len)
               (validate-datum-at (vector-ref obj i) null-val (+ depth 1))
               (loop (+ i 1)))))
         #t)
        ((null? obj) #t)
        ((pair? obj)
         (let loop ((xs obj))
           (unless (null? xs)
             (unless (pair? xs)
               (json-raise "JSON object must be a proper alist"))
             (let ((entry (car xs)))
               (unless (pair? entry)
                 (json-raise "JSON object must be an alist"))
               (unless (or (symbol? (car entry)) (string? (car entry)))
                 (json-raise "JSON object key must be symbol or string"))
               (validate-datum-at (cdr entry) null-val (+ depth 1)))
             (loop (cdr xs))))
         #t)
        (else (json-raise "unsupported datum in json-write"))))

    (define (write-datum-at obj sink null-val)
      (cond
        ((eq? obj null-val) (sink-write-string "null" sink))
        ((eq? obj #t) (sink-write-string "true" sink))
        ((eq? obj #f) (sink-write-string "false" sink))
        ((decimal? obj)
         (sink-write-string (decimal->string obj) sink))
        ((json-raw-number? obj)
         (sink-write-string (json-raw-number-string obj) sink))
        ((number? obj)
         (sink-write-string (number->string (json-number-value obj)) sink))
        ((string? obj) (write-json-string obj sink))
        ((vector? obj)
         (sink-write-char #\[ sink)
         (let ((len (vector-length obj)))
           (let loop ((i 0))
             (when (< i len)
               (when (> i 0) (sink-write-char #\, sink))
               (write-datum-at (vector-ref obj i) sink null-val)
               (loop (+ i 1)))))
         (sink-write-char #\] sink))
        ((null? obj) (sink-write-string "{}" sink))
        ((pair? obj)
         (sink-write-char #\{ sink)
         (let loop ((xs obj) (first #t))
           (unless (null? xs)
             (unless first (sink-write-char #\, sink))
             (let* ((entry (car xs))
                    (k (car entry)))
               (write-json-string (if (symbol? k) (symbol->string k) k) sink)
               (sink-write-char #\: sink)
               (write-datum-at (cdr entry) sink null-val))
             (loop (cdr xs) #f)))
         (sink-write-char #\} sink))))

    ;; Streaming event-based JSON writer (SRFI 180)
    (define (json-accumulator port-or-acc)
      (let ((sink (validate-sink port-or-acc))
            (null-val (json-null))
            (stack '())
            (done #f)
            (eof-delivered #f))
        (define (check-container-depth!)
          (let ((max-depth (json-nesting-depth-limit)))
            (when (and (number? max-depth)
                       (> (+ (length stack) 1) max-depth))
              (json-raise "JSON nesting depth limit exceeded while writing"))))
        (define (emit-value! obj)
          (cond
            ((eq? obj 'array-start)
             (check-container-depth!)
             (sink-write-char #\[ sink)
             (set! stack (cons 'array-start stack)))
            ((eq? obj 'object-start)
             (check-container-depth!)
             (sink-write-char #\{ sink)
             (set! stack (cons 'object-start stack)))
            ((or (eq? obj 'array-end) (eq? obj 'object-end))
             (json-raise "unexpected container end token in json-accumulator"))
            (else
             (write-json-scalar obj sink null-val))))
        (lambda (obj)
          (cond
            ((eof-object? obj)
             (unless (and (null? stack) done)
               (json-raise "unexpected EOF in json-accumulator"))
             (if (and (procedure? sink) (not eof-delivered))
                 (begin
                   (set! eof-delivered #t)
                   (sink obj))
                 (if #f #f)))
            (done
             (json-raise "json-accumulator already finished a top-level value"))
            ((null? stack)
             (emit-value! obj)
             (when (null? stack) (set! done #t)))
            (else
             (case (car stack)
               ((array-start)
                (if (eq? obj 'array-end)
                    (begin
                      (sink-write-char #\] sink)
                      (set! stack (cdr stack))
                      (when (null? stack) (set! done #t)))
                    (begin
                      (set-car! stack 'array-next)
                      (emit-value! obj))))
               ((array-next)
                (if (eq? obj 'array-end)
                    (begin
                      (sink-write-char #\] sink)
                      (set! stack (cdr stack))
                      (when (null? stack) (set! done #t)))
                    (begin
                      (sink-write-char #\, sink)
                      (emit-value! obj))))
               ((object-start)
                (cond
                  ((eq? obj 'object-end)
                   (sink-write-char #\} sink)
                   (set! stack (cdr stack))
                   (when (null? stack) (set! done #t)))
                  ((string? obj)
                   (write-json-string obj sink)
                   (sink-write-char #\: sink)
                   (set-car! stack 'object-val))
                  (else
                   (json-raise "expected string key or 'object-end in json-accumulator"))))
               ((object-key)
                (cond
                  ((eq? obj 'object-end)
                   (sink-write-char #\} sink)
                   (set! stack (cdr stack))
                   (when (null? stack) (set! done #t)))
                  ((string? obj)
                   (sink-write-char #\, sink)
                   (write-json-string obj sink)
                   (sink-write-char #\: sink)
                   (set-car! stack 'object-val))
                  (else
                   (json-raise "expected string key or 'object-end in json-accumulator"))))
               ((object-val)
                (set-car! stack 'object-key)
                (emit-value! obj))))))))

    (define json-write
      (case-lambda
        ((obj) (json-write obj (current-output-port)))
        ((obj port-or-acc)
         (let ((sink (validate-sink port-or-acc))
               (null-val (json-null)))
           (validate-datum-at obj null-val 0)
           (write-datum-at obj sink null-val)))))

    (define (json->string obj)
      (let ((out (open-output-string)))
        (json-write obj out)
        (get-output-string out)))
    ;; ---- RFC 8785 JSON Canonicalization Scheme (JCS) ----

    (define (string->utf16-units str)
      (let ((n (string-length str)))
        (let loop ((i 0) (acc '()))
          (if (= i n)
              (reverse acc)
              (let ((cp (char->integer (string-ref str i))))
                (if (< cp #x10000)
                    (loop (+ i 1) (cons cp acc))
                    (let* ((u (- cp #x10000))
                           (hi (+ #xD800 (quotient u 1024)))
                           (lo (+ #xDC00 (remainder u 1024))))
                      (loop (+ i 1) (cons lo (cons hi acc))))))))))

    (define (utf16<? a b)
      (let loop ((xs (string->utf16-units a))
                 (ys (string->utf16-units b)))
        (cond
          ((null? xs) (pair? ys))
          ((null? ys) #f)
          ((< (car xs) (car ys)) #t)
          ((> (car xs) (car ys)) #f)
          (else (loop (cdr xs) (cdr ys))))))

    (define (sort-entries-jcs entries)
      ;; Insertion sort by UTF-16 code unit order of key string
      (let loop ((rest entries) (sorted '()))
        (if (null? rest)
            sorted
            (let* ((item (car rest))
                   (k (if (symbol? (car item)) (symbol->string (car item)) (car item))))
              (loop (cdr rest)
                    (let ins ((s sorted))
                      (if (null? s)
                          (list (cons k (cdr item)))
                          (if (utf16<? k (caar s))
                              (cons (cons k (cdr item)) s)
                              (cons (car s) (ins (cdr s)))))))))))

    (define (jcs-write-string str out)
      (write-char #\" out)
      (let ((n (string-length str)))
        (do ((i 0 (+ i 1))) ((= i n))
          (let* ((ch (string-ref str i))
                 (cp (char->integer ch)))
            (cond
              ((char=? ch #\") (write-string "\\\"" out))
              ((= (char->integer ch) #x5c) (write-string "\\\\" out))
              ((= cp #x08) (write-string "\\b" out))
              ((= cp #x0C) (write-string "\\f" out))
              ((= cp #x0A) (write-string "\\n" out))
              ((= cp #x0D) (write-string "\\r" out))
              ((= cp #x09) (write-string "\\t" out))
              ((< cp #x20)
               (let ((hex (number->string cp 16)))
                 (write-string "\\u00" out)
                 (when (= (string-length hex) 1) (write-char #\0 out))
                 (write-string (string-downcase hex) out)))
              (else (write-char ch out))))))
      (write-char #\" out))

    ;; RFC 8785 §3.2.2.3 (ECMAScript Number::toString) for finite IEEE 754 binary64.
    (define (jcs-format-flonum x)
      (unless (finite? x)
        (json-raise "json-canonicalize: non-finite number"))
      (if (= x 0.0)
          "0"
          (let* ((neg? (< x 0.0))
                 (ax (if neg? (- x) x))
                 (raw (number->string ax))
                 (rlen (string-length raw)))
            ;; Parse raw shortest-roundtrip representation into significant digits and exp10.
            (let loop ((i 0) (digits '()) (dot-pos #f) (exp-pos #f))
              (cond
                ((= i rlen)
                 (let* ((exp-val (if exp-pos
                                     (string->number (substring raw (+ exp-pos 1) rlen))
                                     0))
                        (dlist (reverse digits))
                        ;; Count leading zeros before first non-zero digit
                        (frac-digits (if dot-pos
                                         (- (or exp-pos rlen) dot-pos 1)
                                         0))
                        ;; Strip leading zeros
                        (trimmed-lead
                          (let lp ((ds dlist))
                            (if (and (pair? ds) (char=? (car ds) #\0))
                                (lp (cdr ds))
                                ds)))
                        ;; Strip trailing zeros and count them
                        (rtrim
                          (let lp ((ds (reverse trimmed-lead)) (tz 0))
                            (if (and (pair? ds) (char=? (car ds) #\0))
                                (lp (cdr ds) (+ tz 1))
                                (cons (reverse ds) tz))))
                        (sig-chars (car rtrim))
                        (tz (cdr rtrim))
                        (k (length sig-chars))
                        (d (list->string sig-chars))
                        ;; Value = (integer d) * 10^(exp-val - frac-digits + tz)
                        ;; In ES2015 notation: value = 0.d * 10^n where n = exp-val - frac-digits + tz + k
                        (n (+ exp-val (- frac-digits) tz k))
                        (prefix (if neg? "-" "")))
                   (cond
                     ((and (<= k n) (<= n 21))
                      (string-append prefix d (make-string (- n k) #\0)))
                     ((and (> n 0) (<= n 21))
                      (string-append prefix (substring d 0 n) "." (substring d n k)))
                     ((and (> n -6) (<= n 0))
                      (string-append prefix "0." (make-string (- n) #\0) d))
                     (else
                      (let* ((e (- n 1))
                             (es (string-append (if (>= e 0) "e+" "e-")
                                                (number->string (abs e)))))
                        (if (= k 1)
                            (string-append prefix d es)
                            (string-append prefix (substring d 0 1) "." (substring d 1 k) es)))))))
                (else
                 (let ((ch (string-ref raw i)))
                   (cond
                     ((or (char=? ch #\e) (char=? ch #\E))
                      (loop rlen digits dot-pos i))
                     ((char=? ch #\.)
                      (loop (+ i 1) digits i exp-pos))
                     (else
                      (loop (+ i 1) (cons ch digits) dot-pos exp-pos))))))))))

    (define (jcs-format-number n)
      (cond
        ((decimal? n)
         (jcs-format-flonum (inexact (decimal->exact-rational n))))
        ((json-raw-number? n)
         (let ((v (string->number (%json-raw-number-lexeme n))))
           (unless (and (real? v) (finite? v))
             (json-raise "json-canonicalize: non-finite or unsupported raw number"))
           (jcs-format-flonum (inexact v))))
        ((exact-integer? n)
         (if (and (>= n -9007199254740991) (<= n 9007199254740991))
             (number->string n)
             (jcs-format-flonum (inexact n))))
        ((and (real? n) (finite? n))
         (jcs-format-flonum (inexact n)))
        (else (json-raise "json-canonicalize: non-finite or unsupported number"))))

    (define (jcs-write-val obj out null-val seen)
      (cond
        ((eq? obj null-val) (write-string "null" out))
        ((eq? obj #t) (write-string "true" out))
        ((eq? obj #f) (write-string "false" out))
        ((or (number? obj) (decimal? obj) (json-raw-number? obj))
         (write-string (jcs-format-number obj) out))
        ((string? obj) (jcs-write-string obj out))
        ((vector? obj)
         (when (memq obj seen) (json-raise "json-canonicalize: cyclic structure detected"))
         (let ((nseen (cons obj seen))
               (len (vector-length obj)))
           (write-char #\[ out)
           (do ((i 0 (+ i 1))) ((= i len))
             (when (> i 0) (write-char #\, out))
             (jcs-write-val (vector-ref obj i) out null-val nseen))
           (write-char #\] out)))
        ((null? obj) (write-string "{}" out))
        ((pair? obj)
         (when (memq obj seen) (json-raise "json-canonicalize: cyclic structure detected"))
         ;; Validate cycle-free proper alist with symbol/string keys
         (let loop ((slow obj) (fast obj))
           (unless (null? fast)
             (unless (and (pair? fast) (pair? (car fast))
                          (or (symbol? (caar fast)) (string? (caar fast))))
               (json-raise "json-canonicalize: object must be an alist of symbol/string keys"))
             (let ((next (cdr fast)))
               (unless (null? next)
                 (unless (and (pair? next) (pair? (car next))
                              (or (symbol? (caar next)) (string? (caar next))))
                   (json-raise "json-canonicalize: object must be an alist of symbol/string keys"))
                 (let ((fast2 (cdr next))
                       (slow2 (cdr slow)))
                   (when (eq? fast2 slow2)
                     (json-raise "json-canonicalize: cyclic object list detected"))
                   (loop slow2 fast2))))))
         (let ((sorted (sort-entries-jcs obj))
               (nseen (cons obj seen)))
           ;; RFC 8785 requires unique property names after key normalization
           (let dup-check ((xs sorted))
             (when (and (pair? xs) (pair? (cdr xs)))
               (when (string=? (caar xs) (caar (cdr xs)))
                 (json-raise "json-canonicalize: duplicate object key"))
               (dup-check (cdr xs))))
           (write-char #\{ out)
           (let loop ((xs sorted) (first? #t))
             (unless (null? xs)
               (unless first? (write-char #\, out))
               (jcs-write-string (caar xs) out)
               (write-char #\: out)
               (jcs-write-val (cdar xs) out null-val nseen)
               (loop (cdr xs) #f)))
           (write-char #\} out)))
        (else (json-raise "json-canonicalize: unsupported JSON value"))))

    (define (json->canonical-string obj)
      (let ((out (open-output-string)))
        (jcs-write-val obj out (json-null) '())
        (get-output-string out)))

    (define json-canonicalize json->canonical-string)

    ;; ---- RFC 6901 JSON Pointer ----

    (define-record-type <json-pointer-error>
      (make-json-pointer-error reason)
      json-pointer-error?
      (reason json-pointer-error-reason))

    (define (jp-raise msg)
      (raise (make-json-pointer-error msg)))

    (define (jp-unescape tok)
      (let ((n (string-length tok))
            (out (open-output-string)))
        (let loop ((i 0))
          (if (>= i n)
              (get-output-string out)
              (let ((ch (string-ref tok i)))
                (if (char=? ch #\~)
                    (if (>= (+ i 1) n)
                        (jp-raise "json-pointer-parse: trailing '~' escape")
                        (let ((nxt (string-ref tok (+ i 1))))
                          (cond
                            ((char=? nxt #\0) (write-char #\~ out) (loop (+ i 2)))
                            ((char=? nxt #\1) (write-char #\/ out) (loop (+ i 2)))
                            (else (jp-raise "json-pointer-parse: invalid escape sequence")))))
                    (begin
                      (write-char ch out)
                      (loop (+ i 1)))))))))

    (define (jp-escape tok)
      (unless (string? tok)
        (jp-raise "json-pointer-format: reference token must be a string"))
      (let ((n (string-length tok))
            (out (open-output-string)))
        (do ((i 0 (+ i 1))) ((= i n) (get-output-string out))
          (let ((ch (string-ref tok i)))
            (cond
              ((char=? ch #\~) (write-string "~0" out))
              ((char=? ch #\/) (write-string "~1" out))
              (else (write-char ch out)))))))

    (define (json-pointer-parse ptr)
      (unless (string? ptr)
        (jp-raise "json-pointer-parse: expected string"))
      (let ((n (string-length ptr)))
        (cond
          ((= n 0) '())
          ((not (char=? (string-ref ptr 0) #\/))
           (jp-raise "json-pointer-parse: non-empty pointer must start with '/'"))
          (else
           (let loop ((i 1) (start 1) (acc '()))
             (cond
               ((= i n)
                (reverse (cons (jp-unescape (substring ptr start i)) acc)))
               ((char=? (string-ref ptr i) #\/)
                (loop (+ i 1) (+ i 1)
                      (cons (jp-unescape (substring ptr start i)) acc)))
               (else (loop (+ i 1) start acc))))))))

    (define (json-pointer-format tokens)
      (unless (list? tokens)
        (jp-raise "json-pointer-format: expected list of strings"))
      (if (null? tokens)
          ""
          (let ((out (open-output-string)))
            (for-each
              (lambda (t)
                (write-char #\/ out)
                (write-string (jp-escape t) out))
              tokens)
            (get-output-string out))))

    (define (jp-parse-array-index tok)
      (let ((n (string-length tok)))
        (cond
          ((= n 0) #f)
          ((string=? tok "0") 0)
          ((char=? (string-ref tok 0) #\0) #f) ;; RFC 6901 forbids leading zeros
          (else
           (let loop ((i 0) (acc 0))
             (if (= i n)
                 acc
                 (let ((cp (char->integer (string-ref tok i))))
                   (if (and (>= cp 48) (<= cp 57))
                       (loop (+ i 1) (+ (* acc 10) (- cp 48)))
                       #f))))))))

    ;; Compare keys without interning query tokens, and fail on duplicate names (RFC 6901).
    (define (jp-obj-lookup alist key-str not-found)
      (let loop ((xs alist) (found? #f) (val not-found))
        (cond
          ((null? xs) (if found? val not-found))
          ((not (pair? xs)) not-found)
          ((not (pair? (car xs))) not-found)
          (else
           (let* ((k (caar xs))
                  (match? (cond
                            ((string? k) (string=? k key-str))
                            ((symbol? k) (string=? (symbol->string k) key-str))
                            (else #f))))
             (if match?
                 (if found?
                     not-found ;; ambiguous duplicate member name
                     (loop (cdr xs) #t (cdar xs)))
                 (loop (cdr xs) found? val)))))))

    (define json-pointer-get
      (case-lambda
        ((doc ptr)
         (let* ((sentinel (list 'not-found))
                (res (json-pointer-get doc ptr sentinel)))
           (if (eq? res sentinel)
               (jp-raise (string-append "json-pointer-get: path not found: "
                                        (if (string? ptr) ptr (json-pointer-format ptr))))
               res)))
        ((doc ptr default)
         (let ((tokens (if (string? ptr) (json-pointer-parse ptr) ptr))
               (sentinel (list 'not-found))
               (null-val (json-null)))
           (let loop ((cur doc) (ts tokens))
             (if (null? ts)
                 cur
                 (let ((tok (car ts)))
                   (cond
                     ((eq? cur null-val) default)
                     ((vector? cur)
                      (let ((idx (jp-parse-array-index tok)))
                        (if (and idx (< idx (vector-length cur)))
                            (loop (vector-ref cur idx) (cdr ts))
                            default)))
                     ((pair? cur)
                      (let ((v (jp-obj-lookup cur tok sentinel)))
                        (if (eq? v sentinel)
                            default
                            (loop v (cdr ts)))))
                     (else default)))))))))))

