; Tokenization, string/character escapes, and delimiter validation.

; ---------------- lexer ----------------
; tokens: (kind . payload)

; Character classification goes through runtime hooks so the self-hosted
; side never juggles raw byte values: c is a TAGGED fixnum byte code.
;
; class codes: 0 ws  1 \' ;\'  2 (  3 )  4 quote  5 str-delim
;              6 digit  7 symchar  8 other/bad

(define (lex-cls? c k)       ; is char-class == k ?
  (npl_lex_class_w c k))

(define (lex-skip-ws s i len)
  ; advance past whitespace/comment-start position by position
  (if (< i len)
      (if (lex-cls? (string-byte-ref s i) 0)
          (+ i 1)
          i)
      i))

(define (scan-comment-end s i len)
  ; at a \' ;\': walk to newline inclusive; caller resumes after it
  (if (and (< i len) (not (= (string-byte-ref s i) 10)))
      (scan-comment-end s (+ i 1) len)
      i))

(define (sym-run-end s j)     ; end of consecutive symchars from j (tagged j)
  (npl_lex_scan_sym_end s j))

(define (num-run-end s j)     ; end of consecutive digits from j
  (if (< j (string-length s))
      (if (lex-cls? (string-byte-ref s j) 6)
          (num-run-end s (+ j 1))
          j)
      j))

(define LEX-PENDING-SPACE (cell #t))
(define LEX-NEOTERIC (cell #f))
(define LEX-FOLD-CASE (cell #f))

(define (token kind payload)
  ; The tight bit records adjacency to the previous token; the neoteric bit
  ; records whether #!curly-infix was active when this token was read, so a
  ; directive in the middle of a file affects only later data.
  (let ((tight (if (cell-get LEX-PENDING-SPACE) #f #t))
        (neoteric (cell-get LEX-NEOTERIC)))
    (cell-set! LEX-PENDING-SPACE #f)
    (cons kind (cons payload (cons tight neoteric)))))

(define (push-number s i acc)
  (let ((j (sym-run-end s i)))
    (let ((v (npl_number_from_string (substring s i j))))
      (if (eq? v #f) (fatal "invalid exact number"))
      (lex-loop s j (cons (token 5 v) acc)))))

(define (push-radix-number s i acc)
  (let ((j (sym-run-end s (+ i 2))))
    (let ((value (npl_number_from_string (substring s i j))))
      (if (eq? value #f) (fatal "invalid radix number"))
      (lex-loop s j (cons (token 5 value) acc)))))

(define LEX-SRFI-88 (cell #f))

(define (symbol-token nm)
  ; SRFI 88 trailing-colon keywords are opt-in; #:foo is always a keyword.
  ; |foo:| is handled by the bar-symbol token path.
  (let ((nm (if (cell-get LEX-FOLD-CASE)
                (npl_string_full_case nm 2)
                nm)))
    (let ((length (string-length nm)))
      (if (if (cell-get LEX-SRFI-88)
              (if (> length 1)
                  (= (string-byte-ref nm (- length 1)) 58)
                  #f)
              #f)
          (token 23 (substring nm 0 (- length 1)))
          (token 4 nm)))))

; Optional editor index. Keys are lexer tokens from this input only.
(define LEX-SOURCE-SPANS (cell #f))
(define (record-token-span tok start end)
  (let ((table (cell-get LEX-SOURCE-SPANS)))
    (if table (npl_hash_table_set table tok (cons start end)))
    tok))

(define (push-symbol s i acc)
  (let ((j (sym-run-end s i)))
    (let ((nm (substring s i j)))
      (if (and (< j (string-length s))
               (= (string-byte-ref s j) 124))
          (let ((folded (if (cell-get LEX-FOLD-CASE)
                            (npl_string_full_case nm 2)
                            nm)))
            (lex-bar-symbol s (+ j 1) (cons folded ()) acc 19 i))
          (let ((value (npl_number_from_string nm)))
            (if (eq? value #f)
                (if (if (if (= (string-byte-ref s i) 43) #t (= (string-byte-ref s i) 45))
                        (if (< (+ i 1) j) (lex-cls? (string-byte-ref s (+ i 1)) 6) #f)
                        #f)
                    (fatal "invalid exact number")
                    (lex-loop s j (cons (record-token-span (symbol-token nm) i j) acc)))
                (lex-loop s j (cons (token 5 value) acc))))))))

(define (step-token s i acc)
  (cond
    ((lex-cls? (string-byte-ref s i) 0)
     (cell-set! LEX-PENDING-SPACE #t)
     (lex-loop s (+ i 1) acc))
    ((lex-cls? (string-byte-ref s i) 1) (lex-comment s i acc))
    ((= (string-byte-ref s i) 123)
     (lex-loop s (+ i 1) (cons (token 24 ()) acc)))
    ((= (string-byte-ref s i) 125)
     (lex-loop s (+ i 1) (cons (token 25 ()) acc)))
    ((lex-cls? (string-byte-ref s i) 2)
     (lex-loop s (+ i 1)
       (cons (token (if (= (string-byte-ref s i) 91) 21 1) ()) acc)))
    ((lex-cls? (string-byte-ref s i) 3)
     (lex-loop s (+ i 1)
       (cons (token (if (= (string-byte-ref s i) 93) 22 2) ()) acc)))
    ((lex-cls? (string-byte-ref s i) 4)
     (lex-loop s (+ i 1) (cons (token 3 ()) acc)))
    ((lex-cls? (string-byte-ref s i) 5) (lex-string s (+ i 1) () acc))
    ((lex-cls? (string-byte-ref s i) 9) (lex-hash s (+ i 1) acc))
    ((lex-cls? (string-byte-ref s i) 11)
     (lex-loop s (+ i 1) (cons (token 10 ()) acc)))
    ((lex-cls? (string-byte-ref s i) 12)
     (if (if (< (+ i 1) (string-length s))
             (= (string-byte-ref s (+ i 1)) 64)
             #f)
         (lex-loop s (+ i 2) (cons (token 12 ()) acc))
         (lex-loop s (+ i 1) (cons (token 11 ()) acc))))
    ((lex-cls? (string-byte-ref s i) 6) (push-number s i acc))
    ((= (string-byte-ref s i) 124) (lex-bar-symbol s (+ i 1) () acc 19 i))
    ((sym-or-neg s i)
     (if (lex-cls? (string-byte-ref s i) 7)
         (push-symbol s i acc)
         (push-number s i acc)))
    (else (do-bad-char s i))))

; #!curly-infix and the other reader directives are markers, not data.
; A directive name ends at whitespace or any datum delimiter, matching the
; runtime reader's read_directive.
(define (directive-delimiter? code)
  (if (< code 33)
      #t
      (if (= code 34)
          #t
          (if (= code 39)
              #t
              (if (= code 40)
                  #t
                  (if (= code 41)
                      #t
                      (if (= code 44)
                          #t
                          (if (= code 59)
                              #t
                              (if (= code 91)
                                  #t
                                  (if (= code 93)
                                      #t
                                      (if (= code 96)
                                          #t
                                          (if (= code 123)
                                              #t
                                              (if (= code 124)
                                                  #t
                                                  (= code 125))))))))))))))

(define (lex-directive-end s i)
  (if (< i (string-length s))
      (if (directive-delimiter? (string-byte-ref s i))
          i
          (lex-directive-end s (+ i 1)))
      i))

(define (directive-single-arg? args name)
  (if (null? args)
      #f
      (if (null? (cdr args))
          (string=? (car args) name)
          #f)))

; One registry entry for simple and parenthesized directives.  Arguments
; are identifiers; current entries take no argument or one option.
(define (apply-directive name args)
  (cell-set! LEX-PENDING-SPACE #t)
  (cond
    ((string=? name "fold-case")
     (if (not (null? args)) (fatal "directive takes no arguments"))
     (cell-set! LEX-FOLD-CASE #t))
    ((string=? name "no-fold-case")
     (if (not (null? args)) (fatal "directive takes no arguments"))
     (cell-set! LEX-FOLD-CASE #f))
    ((string=? name "curly-infix")
     (cond
       ((or (null? args) (directive-single-arg? args "neoteric"))
        (cell-set! LEX-NEOTERIC #t))
       ((directive-single-arg? args "no-neoteric")
        (cell-set! LEX-NEOTERIC #f))
       (else (fatal "curly-infix directive takes no arguments, neoteric, or no-neoteric"))))
    ((string=? name "no-curly-infix")
     (if (not (null? args)) (fatal "directive takes no arguments"))
     (cell-set! LEX-NEOTERIC #f))
    ((string=? name "srfi-88")
     (if (not (null? args)) (fatal "directive takes no arguments"))
     (cell-set! LEX-SRFI-88 #t))
    ((string=? name "colon-keyword")
     (if (not (null? args)) (fatal "directive takes no arguments"))
     (cell-set! LEX-SRFI-88 #t))
    ((string=? name "no-colon-keyword")
     (if (not (null? args)) (fatal "directive takes no arguments"))
     (cell-set! LEX-SRFI-88 #f))
    (else (fatal "unknown directive"))))

(define (directive-skip-line s i)
  (if (< i (string-length s))
      (if (= (string-byte-ref s i) 10)
          i
          (directive-skip-line s (+ i 1)))
      i))

(define (directive-skip-space s i)
  (if (< i (string-length s))
      (let ((code (string-byte-ref s i)))
        (cond
          ((< code 33) (directive-skip-space s (+ i 1)))
          ((= code 59)
           (directive-skip-space s (directive-skip-line s (+ i 1))))
          ((if (= code 35)
               (if (< (+ i 1) (string-length s))
                   (= (string-byte-ref s (+ i 1)) 124)
                   #f)
               #f)
           (directive-skip-space s (skip-block-comment s (+ i 2) 1)))
          (else i)))
      i))

; Parses (name arg ...) without nested lists; returns (end . atoms).
(define (directive-atoms s i acc)
  (let ((i (directive-skip-space s i)))
    (if (>= i (string-length s)) (fatal "malformed directive"))
    (if (= (string-byte-ref s i) 41)
        (cons (+ i 1) (rev acc))
        (let ((end (sym-run-end s i)))
          (if (= end i) (fatal "malformed directive"))
          (directive-atoms s end (cons (substring s i end) acc))))))

(define (lex-hash-directive s i acc)
  (if (if (< i (string-length s))
          (let ((code (string-byte-ref s i)))
            (if (= code 32) #t (if (= code 47) #t (= code 46))))
          #f)
      (do-bad-char s (- i 1))
      (if (if (< i (string-length s))
              (= (string-byte-ref s i) 40)
              #f)
          (let ((parsed (directive-atoms s (+ i 1) ())))
            (let ((atoms (cdr parsed)))
              (if (null? atoms) (fatal "malformed directive"))
              (apply-directive (npl_string_full_case (car atoms) 2) (cdr atoms)))
            (lex-loop s (car parsed) acc))
          (let ((end (lex-directive-end s i)))
            (apply-directive (npl_string_full_case (substring s i end) 2) ())
            (lex-loop s end acc)))))

(define (lex-hash s j acc)
  (if (not (< j (string-length s))) (fatal "bad # syntax"))
  (case (string-byte-ref s j)
    ((116) (lex-boolean s j "true" 8 acc))
    ((84) (if (cell-get LEX-FOLD-CASE)
              (lex-boolean s j "true" 8 acc)
              (do-bad-char s j)))
    ((102) (lex-boolean s j "false" 9 acc))
    ((70) (if (cell-get LEX-FOLD-CASE)
              (lex-boolean s j "false" 9 acc)
              (do-bad-char s j)))
    ((92) (lex-char s (+ j 1) acc))
    ((98 66 111 79 100 68 120 88 101 69 105 73)
     (push-radix-number s (- j 1) acc))
    ((124) (cell-set! LEX-PENDING-SPACE #t)
     (lex-loop s (skip-block-comment s (+ j 1) 1) acc))
    ((59) (cell-set! LEX-PENDING-SPACE #t)
     (lex-loop s (+ j 1) (cons (token 18 ()) acc)))
    ((40) (lex-loop s (+ j 1) (cons (token 14 ()) acc)))
    ((117) (lex-bytevector-open s j acc))
    ((85) (if (cell-get LEX-FOLD-CASE)
              (lex-bytevector-open s j acc)
              (do-bad-char s j)))
    ((58)
     (if (if (< (+ j 1) (string-length s))
             (= (string-byte-ref s (+ j 1)) 124)
             #f)
         (lex-bar-symbol s (+ j 2) () acc 23 (- j 1))
         (let ((end (sym-run-end s (+ j 1))))
           (if (= end (+ j 1)) (fatal "keyword name is empty"))
           (let ((name (substring s (+ j 1) end)))
             (let ((name (if (cell-get LEX-FOLD-CASE)
                             (npl_string_full_case name 2)
                             name)))
               (lex-loop s end (cons (token 23 name) acc)))))))
    ((33) (cell-set! LEX-PENDING-SPACE #t)
     (lex-hash-directive s (+ j 1) acc))
    (else
      (if (lex-cls? (string-byte-ref s j) 6)
          (lex-array-or-label s j acc)
          (do-bad-char s j)))))

;; #t / #true and #f / #false (R7RS 2.1).
(define (lex-boolean s j long kind acc)
  (let ((end (sym-run-end s (+ j 1))))
    (let ((text (substring s j end)))
      (let ((normalized (if (cell-get LEX-FOLD-CASE)
                            (npl_string_full_case text 2)
                            text)))
        (if (or (= end (+ j 1)) (string=? normalized long))
            (lex-loop s end (cons (token kind ()) acc))
            (fatal "invalid boolean literal"))))))

;; Position after the |# that closes a nested #| comment (R7RS 2.2).
(define (skip-block-comment s i depth)
  (cond
    ((= depth 0) i)
    ((not (< (+ i 1) (string-length s))) (fatal "unterminated block comment"))
    ((if (= (string-byte-ref s i) 124) (= (string-byte-ref s (+ i 1)) 35) #f)
     (skip-block-comment s (+ i 2) (- depth 1)))
    ((if (= (string-byte-ref s i) 35) (= (string-byte-ref s (+ i 1)) 124) #f)
     (skip-block-comment s (+ i 2) (+ depth 1)))
    (else (skip-block-comment s (+ i 1) depth))))

; #<digits>A is the SRFI 47 array literal prefix; #<digits>= and #<digits>#
; remain datum labels.
(define (lex-array-or-label s j acc)
  (let ((end (num-run-end s j)))
    (if (if (< end (string-length s))
            (let ((c (string-byte-ref s end)))
              (if (= c 65) #t (= c 97)))
            #f)
        (lex-loop s (+ end 1)
                  (cons (token 20 (npl_lex_number s j end)) acc))
        (lex-datum-label s j acc))))

(define (lex-datum-label s j acc)
  (let ((end (num-run-end s j)))
    (if (not (< end (string-length s))) (fatal "bad datum label"))
    (let ((label (npl_lex_number s j end)))
      (case (string-byte-ref s end)
        ((61) (lex-loop s (+ end 1) (cons (token 16 label) acc)))
        ((35) (lex-loop s (+ end 1) (cons (token 17 label) acc)))
        (else (fatal "bad datum label"))))))

(define (lex-bytevector-open s j acc)
  (if (if (< (+ j 2) (string-length s))
          (if (= (string-byte-ref s (+ j 1)) 56)
              (= (string-byte-ref s (+ j 2)) 40)
              #f)
          #f)
      (lex-loop s (+ j 3) (cons (token 15 ()) acc))
      (do-bad-char s j)))

(define (hex-digit-value code)
  (cond ((if (< 47 code) (< code 58) #f) (- code 48))
        ((if (< 64 code) (< code 71) #f) (+ 10 (- code 65)))
        ((if (< 96 code) (< code 103) #f) (+ 10 (- code 97)))
        (else 100)))

(define (hex-value s index end value)
  (if (= index end)
      value
      (let ((digit (hex-digit-value (string-byte-ref s index))))
        (if (= digit 100) (fatal "invalid hexadecimal escape"))
        (hex-value s (+ index 1) end (+ (* value 16) digit)))))

; Unicode scalar values: 0..#x10FFFF excluding surrogates.
(define (scalar-value value)
  (if (if (> value 1114111) #t (if (> value 55295) (< value 57344) #f))
      (fatal "character is not a Unicode scalar value")
      value))

(define (character-code name)
  (cond ((string=? name "alarm") 7)
        ((string=? name "backspace") 8)
        ((string=? name "delete") 127)
        ((string=? name "escape") 27)
        ((string=? name "newline") 10)
        ((string=? name "null") 0)
        ((string=? name "nul") 0)
        ((string=? name "return") 13)
        ((string=? name "space") 32)
        ((string=? name "tab") 9)
        ((= (string-length name) 1) (string-byte-ref name 0))
        ((or (= (string-byte-ref name 0) 120) (= (string-byte-ref name 0) 88))
         (scalar-value (hex-value name 1 (string-length name) 0)))
        (else (fatal "unknown character name"))))

(define (lex-char s j acc)
  (if (not (< j (string-length s))) (fatal "empty character literal"))
  (let ((end (sym-run-end s j)))
    (let ((actual-end (if (= end j) (+ j 1) end)))
      (let ((name (substring s j actual-end)))
        (let ((name
                (if (if (cell-get LEX-FOLD-CASE)
                        (> (string-length name) 1)
                        #f)
                    (npl_string_full_case name 2)
                    name)))
          (lex-loop s actual-end
            (cons (token 13 (character-code name)) acc)))))))

(define (sym-or-neg s i)
  (if (lex-cls? (string-byte-ref s i) 7) #t
      (neg-digit s i)))

(define (neg-digit s i)
  ; a '-' immediately followed by a digit starts a number token
  (if (< (+ i 1) (string-length s))
      (if (lex-cls? (string-byte-ref s (+ i 1)) 6) #t #f)
      #f))

(define (lex-comment s i acc)
  ; i sits on the semi-colon
  (cell-set! LEX-PENDING-SPACE #t)
  (if (and (< i (string-length s)) (not (= (string-byte-ref s i) 10)))
      (lex-comment s (+ i 1) acc)
      (if (< i (string-length s))
          (lex-loop s (+ i 1) acc)
          (lex-eof acc))))


(define (lex-eof acc)
  ; token stream in reverse order + eof sentinel
  (rev (cons (token 7 ()) acc)))

(define (skip-intraline s index)
  (if (< index (string-length s))
      (let ((code (string-byte-ref s index)))
        (if (if (= code 32) #t (= code 9))
            (skip-intraline s (+ index 1))
            index))
      index))

(define (finish-line-ending s index)
  (if (not (< index (string-length s)))
      (fatal "string continuation needs a line ending"))
  (let ((code (string-byte-ref s index)))
    (cond ((= code 10) (+ index 1))
          ((= code 13)
           (if (if (< (+ index 1) (string-length s))
                   (= (string-byte-ref s (+ index 1)) 10)
                   #f)
               (+ index 2)
               (+ index 1)))
          (else (fatal "string continuation needs a line ending")))))

(define (string-hex-end s index)
  (if (not (< index (string-length s)))
      (fatal "unterminated hexadecimal string escape"))
  (if (= (string-byte-ref s index) 59)
      index
      (string-hex-end s (+ index 1))))

(define (lex-string-escape s index out acc)
  (if (not (< index (string-length s)))
      (fatal "unterminated string escape"))
  (let ((code (string-byte-ref s index)))
    (case code
      ((97) (lex-string s (+ index 1) (cons (int->string 7) out) acc))
      ((98) (lex-string s (+ index 1) (cons (int->string 8) out) acc))
      ((116) (lex-string s (+ index 1) (cons (int->string 9) out) acc))
      ((110) (lex-string s (+ index 1) (cons (int->string 10) out) acc))
      ((114) (lex-string s (+ index 1) (cons (int->string 13) out) acc))
      ((34 92 124)
       (lex-string s (+ index 1) (cons (int->string code) out) acc))
      ((88 120)
       (let ((end (string-hex-end s (+ index 1))))
         (if (= end (+ index 1))
             (fatal "hexadecimal string escape needs a digit"))
         (let ((value (scalar-value (hex-value s (+ index 1) end 0))))
           (lex-string s (+ end 1)
             (cons (int->string value) out) acc))))
      ((10 13)
       (lex-string s (skip-intraline s (finish-line-ending s index)) out acc))
      ((32 9)
       (let ((line-start (skip-intraline s index)))
         (lex-string s
           (skip-intraline s (finish-line-ending s line-start)) out acc)))
      (else (fatal "unknown string escape")))))

(define (concat-pieces pieces)
  ; pieces are in reverse order; concatenate once at the closing delimiter
  ; instead of repeatedly appending to a growing string (quadratic).
  (if (null? pieces) "" (apply string-append (rev pieces))))

(define (lex-bar-symbol-tail s j out acc kind start)
  (if (not (< j (string-length s)))
      (lex-loop s j (cons (record-token-span (token kind (concat-pieces out)) start j) acc))
      (let ((code (string-byte-ref s j)))
        (cond
          ((= code 124)
           (lex-bar-symbol s (+ j 1) out acc kind start))
          ((or (lex-cls? code 7) (lex-cls? code 6))
           (let ((end (sym-run-end s j)))
             (let ((piece (substring s j end)))
               (let ((folded (if (cell-get LEX-FOLD-CASE)
                                 (npl_string_full_case piece 2)
                                 piece)))
                 (lex-bar-symbol-tail s end (cons folded out) acc kind start)))))
          (else
           (lex-loop s j (cons (record-token-span (token kind (concat-pieces out)) start j) acc)))))))

;; |...| symbols (R7RS 2.1): characters up to the closing bar, with the
;; string escapes \x..; \| \\ \n \t \r \a \b.
(define (lex-bar-symbol s j out acc kind start)
  (if (not (< j (string-length s))) (fatal "unterminated |symbol|"))
  (let ((code (string-byte-ref s j)))
    (cond
      ; token 19: a |...| symbol, which is never the dot of a pair
      ((= code 124)
       (lex-bar-symbol-tail s (+ j 1) out acc kind start))
      ((= code 92)
       (if (not (< (+ j 1) (string-length s))) (fatal "unterminated |symbol|"))
       (let ((escaped (string-byte-ref s (+ j 1))))
         (if (or (= escaped 120) (= escaped 88))
             (let ((end (string-hex-end s (+ j 2))))
               (if (= end (+ j 2)) (fatal "hexadecimal escape needs a digit"))
               (lex-bar-symbol s (+ end 1)
                 (cons (int->string (scalar-value (hex-value s (+ j 2) end 0)))
                       out)
                 acc kind start))
             (lex-bar-symbol s (+ j 2)
               (cons
                 (int->string
                   (case escaped
                     ((110) 10) ((116) 9) ((114) 13) ((97) 7) ((98) 8)
                     ((124 92 34) escaped)
                     (else (fatal "unknown escape in |symbol|"))))
                 out)
               acc kind start))))
      (else
       (lex-bar-symbol s (+ j 1) (cons (int->string code) out) acc kind start)))))

(define (lex-string s j out acc)
  (if (not (< j (string-length s))) (fatal "unterminated string literal"))
  (let ((code (string-byte-ref s j)))
    (cond
      ((= code 34)
       (lex-loop s (+ j 1) (cons (token 6 (concat-pieces out)) acc)))
      ((= code 92)
       (lex-string-escape s (+ j 1) out acc))
      (else
       (lex-string s (+ j 1)
         (cons (int->string code) out) acc)))))

(define (lex-loop s i acc)
  (let ((state (cell-get PROFILE-READING)))
    (if state (profile-lex-step! state i acc)))
  (if (< i (string-length s))
      (step-token s i acc)
      (lex-eof acc)))

(define (check-parens s i line col opens mode)
  (if (< i (string-length s))
      (let ((state (check-parens-block s i line col opens mode 256)))
        (check-parens s (car state)
                      (car (cdr state))
                      (car (cdr (cdr state)))
                      (car (cdr (cdr (cdr state))))
                      (car (cdr (cdr (cdr (cdr state)))))))
      (if (null? opens)
          0
          (paren-open-error (car opens)))))

(define (paren-state i line col opens mode)
  (cons i (cons line (cons col (cons opens (cons mode ()))))))

(define (check-parens-block s i line col opens mode left)
  (if (or (< left 1) (not (< i (string-length s))))
      (paren-state i line col opens mode)
      (let ((code (string-byte-ref s i)))
        (case mode
          ((4)
           ; inside |...|: \ escapes one character, | ends it
           (cond ((= code 92)
                  (check-parens-block s (+ i 2) line (+ col 2) opens 4 (- left 2)))
                 ((= code 124)
                  (check-parens-block s (+ i 1) line (+ col 1) opens 0 (- left 1)))
                 ((= code 10)
                  (check-parens-block s (+ i 1) (+ line 1) 1 opens 4 (- left 1)))
                 (else
                  (check-parens-block s (+ i 1) line (+ col 1) opens 4 (- left 1)))))
          ((3)
           ; inside #| ... |#: skip the whole nested comment at once
           (let ((end (skip-block-comment s i 1)))
             (check-parens-block s end
               (+ line (count-newlines s i end 0)) 1 opens 0 (- left 1))))
          ((2)
           (if (= code 10)
               (check-parens-block s (+ i 1) (+ line 1) 1 opens 0 (- left 1))
               (check-parens-block s (+ i 1) line (+ col 1) opens 2 (- left 1))))
          ((1)
           (cond ((= code 92)
                  (check-parens-block s (+ i 2) line (+ col 2) opens 1 (- left 2)))
                 ((= code 34)
                  (check-parens-block s (+ i 1) line (+ col 1) opens 0 (- left 1)))
                 ((= code 10)
                  (check-parens-block s (+ i 1) (+ line 1) 1 opens 1 (- left 1)))
                 (else
                  (check-parens-block s (+ i 1) line (+ col 1) opens 1 (- left 1)))))
          (else
           (cond ((= code 59)
                  (check-parens-block s (+ i 1) line (+ col 1) opens 2 (- left 1)))
                 ((= code 34)
                  (check-parens-block s (+ i 1) line (+ col 1) opens 1 (- left 1)))
                 ((if (= code 35)
                      (if (< (+ i 1) (string-length s))
                          (= (string-byte-ref s (+ i 1)) 92)
                          #f)
                      #f)
                  (let ((char-index (+ i 2)))
                    (if (not (< char-index (string-length s)))
                        (fatal "empty character literal"))
                    (let ((char-code (string-byte-ref s char-index)))
                      (if (= char-code 10)
                          (check-parens-block s (+ char-index 1)
                            (+ line 1) 1 opens 0 (- left 3))
                          (let ((char-end (sym-run-end s char-index)))
                            (let ((next
                                    (if (= char-end char-index)
                                        (+ char-index 1)
                                        char-end)))
                              (check-parens-block s next line
                                (+ col (- next i)) opens 0
                                (- left (- next i)))))))))
                 ((if (= code 35)
                      (if (< (+ i 1) (string-length s))
                          (= (string-byte-ref s (+ i 1)) 124)
                          #f)
                      #f)
                  (check-parens-block s (+ i 2) line (+ col 2) opens 3 (- left 2)))
                 ((if (= code 35)
                      (if (< (+ i 1) (string-length s))
                          (= (string-byte-ref s (+ i 1)) 59)
                          #f)
                      #f)
                  ; A datum comment is followed by a balanced datum, not a
                  ; line comment. The token parser decides which datum to skip.
                  (check-parens-block s (+ i 2) line (+ col 2) opens 0 (- left 2)))
                 ((= code 124)
                  (check-parens-block s (+ i 1) line (+ col 1) opens 4 (- left 1)))
                 ((or (= code 40) (= code 91) (= code 123))
                  (check-parens-block s (+ i 1) line (+ col 1)
                    (cons (cons line (cons col (cons code ()))) opens)
                    0 (- left 1)))
                 ((or (= code 41) (= code 93) (= code 125))
                  (if (null? opens)
                      (paren-close-error code line col)
                      (let ((open (car opens)))
                        (if (not (= code
                                    (paren-matching-close (car (cdr (cdr open))))))
                            (paren-mismatch-error code line col open)
                            (check-parens-block s (+ i 1) line (+ col 1)
                              (cdr opens) 0 (- left 1))))))
                 ((= code 10)
                  (check-parens-block s (+ i 1) (+ line 1) 1 opens 0 (- left 1)))
                 (else
                  (check-parens-block s (+ i 1) line (+ col 1) opens 0 (- left 1)))))))))

(define (count-newlines s i end count)
  (if (< i end)
      (count-newlines s (+ i 1) end
        (if (= (string-byte-ref s i) 10) (+ count 1) count))
      count))

(define (paren-matching-close code)
  (case code ((40) 41) ((91) 93) (else 125)))

(define (paren-code-text code)
  (case code
    ((40) "(") ((41) ")") ((91) "[") ((93) "]") ((123) "{") (else "}")))

(define (lexer-error-or-exit message)
  (if (null? (cell-get FRONTEND-ERROR-HANDLER))
      (begin
        (display "nplc: " (current-error-port))
        (display message (current-error-port))
        (newline (current-error-port))
        (exit 20))
      (fatal message)))

(define (paren-close-error code line col)
  (lexer-error-or-exit
    (string-append "unmatched " (paren-code-text code)
                   " at line " (number->string line)
                   " col " (number->string col))))

(define (paren-mismatch-error code line col open)
  (lexer-error-or-exit
    (string-append "mismatched " (paren-code-text code)
                   " at line " (number->string line)
                   " col " (number->string col)
                   "; expected "
                   (paren-code-text (paren-matching-close (car (cdr (cdr open)))))
                   " for " (paren-code-text (car (cdr (cdr open))))
                   " at line " (number->string (car open))
                   " col " (number->string (car (cdr open))))))

(define (paren-open-error open)
  (lexer-error-or-exit
    (string-append "unmatched " (paren-code-text (car (cdr (cdr open))))
                   " at line " (number->string (car open))
                   " col " (number->string (car (cdr open)))
                   "; expected "
                   (paren-code-text (paren-matching-close (car (cdr (cdr open)))))
                   " before end of input")))

; The line and column of byte INDEX, scanning from the start of the source.
(define (bad-char-position s index line col)
  (let loop ((position 0) (line 1) (col 1))
    (if (= position index)
        (cons line (cons col ()))
        (if (= (string-byte-ref s position) 10)
            (loop (+ position 1) (+ line 1) 1)
            (loop (+ position 1) line (+ col 1))))))

(define (do-bad-char s index)
  (let ((position (bad-char-position s index 1 1)))
    (let ((message
            (string-append "bad character byte "
                           (number->string (string-byte-ref s index))
                           " at line " (number->string (car position))
                           " col " (number->string (car (cdr position))))))
      (if (null? (cell-get FRONTEND-ERROR-HANDLER))
          (begin
            (display "nplc: " (current-error-port))
            (display message (current-error-port))
            (newline (current-error-port))
            (if (and (= index 1)
                     (= (string-byte-ref s 0) 35)
                     (= (string-byte-ref s index) 33))
                (begin
                  (display "nplc: shebang lines are supported only by npli"
                           (current-error-port))
                  (newline (current-error-port))))
            (exit 20))
          (fatal message)))))
