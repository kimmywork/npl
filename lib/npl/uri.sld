;; (npl uri) — Pure-NPL RFC 3986 URI parser, serializer, resolver, and codec.
;; Inspired by Guile (web uri) and Chibi (chibi uri).
(define-library (npl uri)
  (export uri? build-uri
          uri-scheme uri-userinfo uri-host uri-port
          uri-path uri-query uri-fragment
          string->uri uri->string uri-resolve
          uri-encode uri-decode
          uri-query->alist alist->uri-query)
  (import (scheme base)
          (scheme char)
          (scheme case-lambda))
  (begin
    (define-record-type <uri>
      (%make-uri scheme userinfo host port path query fragment)
      uri?
      (scheme uri-scheme)
      (userinfo uri-userinfo)
      (host uri-host)
      (port uri-port)
      (path uri-path)
      (query uri-query)
      (fragment uri-fragment))

    (define build-uri
      (case-lambda
        ((scheme)
         (%make-uri scheme #f #f #f "" #f #f))
        ((scheme host)
         (%make-uri scheme #f host #f "" #f #f))
        ((scheme host path)
         (%make-uri scheme #f host #f path #f #f))
        ((scheme userinfo host port path query fragment)
         (%make-uri scheme userinfo host port (or path "") query fragment))))

    ;; ---- Percent-encoding (UTF-8) ----

    (define (unreserved-byte? b)
      (or (and (>= b 65) (<= b 90))   ; A-Z
          (and (>= b 97) (<= b 122))  ; a-z
          (and (>= b 48) (<= b 57))   ; 0-9
          (= b 45)                    ; -
          (= b 46)                    ; .
          (= b 95)                    ; _
          (= b 126)))                 ; ~

    (define hex-digits "0123456789ABCDEF")

    (define (hex-val ch)
      (cond
        ((and (char>=? ch #\0) (char<=? ch #\9))
         (- (char->integer ch) (char->integer #\0)))
        ((and (char>=? ch #\A) (char<=? ch #\F))
         (+ 10 (- (char->integer ch) (char->integer #\A))))
        ((and (char>=? ch #\a) (char<=? ch #\f))
         (+ 10 (- (char->integer ch) (char->integer #\a))))
        (else #f)))

    (define uri-encode
      (case-lambda
        ((str) (uri-encode str #f))
        ((str plus-space?)
         (let* ((bv (string->utf8 str))
                (len (bytevector-length bv))
                (out (open-output-string)))
           (let loop ((i 0))
             (when (< i len)
               (let ((b (bytevector-u8-ref bv i)))
                 (cond
                   ((and plus-space? (= b 32))
                    (write-char #\+ out))
                   ((unreserved-byte? b)
                    (write-char (integer->char b) out))
                   (else
                    (write-char #\% out)
                    (write-char (string-ref hex-digits (quotient b 16)) out)
                    (write-char (string-ref hex-digits (remainder b 16)) out))))
               (loop (+ i 1))))
           (get-output-string out)))))

    (define (uri-decode-needs-work? str len plus-space?)
      (let loop ((i 0))
        (cond
          ((>= i len) #f)
          ((char=? (string-ref str i) #\%) #t)
          ((and plus-space? (char=? (string-ref str i) #\+)) #t)
          (else (loop (+ i 1))))))

    (define uri-decode
      (case-lambda
        ((str) (uri-decode str #f))
        ((str plus-space?)
         (let ((len (string-length str)))
           (if (not (uri-decode-needs-work? str len plus-space?))
               str
               (let ((out (open-output-bytevector)))
                 (let loop ((i 0))
                   (when (< i len)
                     (let ((ch (string-ref str i)))
                       (cond
                         ((and plus-space? (char=? ch #\+))
                          (write-u8 32 out)
                          (loop (+ i 1)))
                         ((and (char=? ch #\%) (<= (+ i 3) len))
                          (let ((h1 (hex-val (string-ref str (+ i 1))))
                                (h2 (hex-val (string-ref str (+ i 2)))))
                            (if (and h1 h2)
                                (begin
                                  (write-u8 (+ (* h1 16) h2) out)
                                  (loop (+ i 3)))
                                (begin
                                  (write-u8 37 out)
                                  (loop (+ i 1))))))
                         (else
                          (let ((cp (char->integer ch)))
                            (if (< cp 128)
                                (write-u8 cp out)
                                (write-bytevector (string->utf8 (string ch)) out)))
                          (loop (+ i 1)))))))
                 (utf8->string (get-output-bytevector out))))))))

    ;; ---- RFC 3986 Parsing ----

    (define (string-index-char s ch start end)
      (let loop ((i start))
        (cond
          ((>= i end) #f)
          ((char=? (string-ref s i) ch) i)
          (else (loop (+ i 1))))))

    (define (string-index-char-last s ch start end)
      (let loop ((i (- end 1)))
        (cond
          ((< i start) #f)
          ((char=? (string-ref s i) ch) i)
          (else (loop (- i 1))))))

    (define (string-contains-char? s ch)
      (and (string-index-char s ch 0 (string-length s)) #t))

    (define (scheme-char? ch)
      (or (char-alphabetic? ch)
          (char-numeric? ch)
          (char=? ch #\+)
          (char=? ch #\-)
          (char=? ch #\.)))

    (define (find-scheme s len)
      (and (> len 0)
           (char-alphabetic? (string-ref s 0))
           (let loop ((i 1))
             (cond
               ((>= i len) #f)
               ((char=? (string-ref s i) #\:) i)
               ((scheme-char? (string-ref s i)) (loop (+ i 1)))
               (else #f)))))

    (define (parse-port pstr)
      (if (string=? pstr "")
          #f
          (let ((len (string-length pstr)))
            (let loop ((i 0) (acc 0))
              (if (= i len)
                  (if (<= acc 65535)
                      acc
                      (error "string->uri: port out of range" pstr))
                  (let ((ch (string-ref pstr i)))
                    (unless (and (char>=? ch #\0) (char<=? ch #\9))
                      (error "string->uri: invalid port" pstr))
                    (loop (+ i 1)
                          (+ (* acc 10) (- (char->integer ch) (char->integer #\0))))))))))

    ;; RFC 3986 §3.2: userinfo is everything before the LAST `@` in the
    ;; authority, and the host may not contain one. Finding the first `@`
    ;; turned `http://a@trusted.example@evil.example` into userinfo `a` and
    ;; host `trusted.example@evil.example`, which a resolver that stops at
    ;; the second `@` reads as evil.example -- the classic parser
    ;; differential behind SSRF allowlist bypasses.
    (define (parse-authority auth)
      (let* ((len (string-length auth))
             ;; userinfo cannot contain a literal '@' (RFC 3986 §3.2.1), so
             ;; a second one means the authority is ambiguous.
             (first-at (string-index-char auth #\@ 0 len))
             (at (string-index-char-last auth #\@ 0 len))
             (userinfo
              (and at
                   (begin
                     (when (and first-at (not (= first-at at)))
                       (error "string->uri: multiple '@' in authority" auth))
                     (substring auth 0 at))))
             (hostport (if at (substring auth (+ at 1) len) auth))
             (hlen (string-length hostport)))
        (if (and (> hlen 0) (char=? (string-ref hostport 0) #\[))
            ;; IPv6 literal [::1] or [::1]:port
            (let ((rb (string-index-char hostport #\] 1 hlen)))
              (if (not rb)
                  (error "string->uri: unterminated IPv6 literal" auth)
                  (let ((host (string-downcase (substring hostport 1 rb)))
                        (rest-start (+ rb 1)))
                    (cond
                      ((= rest-start hlen)
                       (values userinfo host #f))
                      ((char=? (string-ref hostport rest-start) #\:)
                       (values userinfo host
                               (parse-port (substring hostport (+ rest-start 1) hlen))))
                      (else
                       (error "string->uri: unexpected characters after IPv6 literal" auth))))))
            (let* ((colon (string-index-char hostport #\: 0 hlen))
                   (raw-host (if colon (substring hostport 0 colon) hostport)))
              ;; Host is case-insensitive (RFC 3986 §3.2.2) and can never
              ;; contain '@': a second one means the authority was built to
              ;; be read two ways.
              (when (string-contains-char? raw-host #\@)
                (error "string->uri: multiple '@' in authority" auth))
              (let ((host (string-downcase raw-host)))
                (if colon
                    (values userinfo host
                            (parse-port (substring hostport (+ colon 1) hlen)))
                    (values userinfo host #f)))))))

    (define (string->uri str)
      (unless (string? str)
        (error "string->uri: expected a string" str))
      (let ((len (string-length str)))
        (let check-ctrl ((i 0))
          (when (< i len)
            (let ((cp (char->integer (string-ref str i))))
              ;; A space is not a control character but is no more legal in
              ;; a URI (RFC 3986 §2), and letting one through puts a request
              ;; target's first space back in play for request-line splitting.
              (when (or (<= cp 32) (= cp 127))
                (error "string->uri: space or control character not allowed in URI"
                       str)))
            (check-ctrl (+ i 1)))))
      (let* ((len (string-length str))
             ;; Fragment (#...)
             (hash (string-index-char str #\# 0 len))
             (fragment (and hash (substring str (+ hash 1) len)))
             (end1 (or hash len))
             ;; Query (?...)
             (qmark (string-index-char str #\? 0 end1))
             (query (and qmark (substring str (+ qmark 1) end1)))
             (end2 (or qmark end1))
             ;; Scheme (scheme:...)
             (colon (find-scheme str end2))
             (scheme (and colon (string-downcase (substring str 0 colon))))
             (pos (if colon (+ colon 1) 0)))
        (if (and (<= (+ pos 2) end2)
                 (char=? (string-ref str pos) #\/)
                 (char=? (string-ref str (+ pos 1)) #\/))
            ;; Authority + path
            (let* ((auth-start (+ pos 2))
                   (slash (string-index-char str #\/ auth-start end2))
                   (auth-end (or slash end2))
                   (auth (substring str auth-start auth-end))
                   (path (if slash (substring str slash end2) "")))
              (call-with-values
                (lambda () (parse-authority auth))
                (lambda (userinfo host port)
                  (%make-uri scheme userinfo host port path query fragment))))
            ;; Path only
            (%make-uri scheme #f #f #f (substring str pos end2) query fragment))))

    (define (uri->string u)
      (unless (uri? u)
        (error "uri->string: expected a uri" u))
      (let ((out (open-output-string)))
        (when (uri-scheme u)
          (write-string (uri-scheme u) out)
          (write-char #\: out))
        (when (or (uri-host u) (uri-userinfo u) (uri-port u))
          (write-string "//" out)
          (when (uri-userinfo u)
            (write-string (uri-userinfo u) out)
            (write-char #\@ out))
          (when (uri-host u)
            (let ((h (uri-host u)))
              (if (string-index-char h #\: 0 (string-length h))
                  (begin (write-char #\[ out) (write-string h out) (write-char #\] out))
                  (write-string h out))))
          (when (uri-port u)
            (write-char #\: out)
            (write-string (number->string (uri-port u)) out)))
        (when (uri-path u)
          (write-string (uri-path u) out))
        (when (uri-query u)
          (write-char #\? out)
          (write-string (uri-query u) out))
        (when (uri-fragment u)
          (write-char #\# out)
          (write-string (uri-fragment u) out))
        (get-output-string out)))

    ;; ---- RFC 3986 §5 Relative Resolution ----

    (define (remove-dot-segments path)
      (let ((len (string-length path)))
        (let loop ((pos 0) (out '()))
          (define (rem) (substring path pos len))
          (define (starts-with? pfx)
            (let ((plen (string-length pfx)))
              (and (<= (+ pos plen) len)
                   (string=? (substring path pos (+ pos plen)) pfx))))
          (cond
            ((>= pos len)
             (apply string-append (reverse out)))
            ((starts-with? "../") (loop (+ pos 3) out))
            ((starts-with? "./")  (loop (+ pos 2) out))
            ((starts-with? "/./") (loop (+ pos 2) out))
            ((and (= (+ pos 2) len) (starts-with? "/."))
             (loop len (cons "/" out)))
            ((starts-with? "/../")
             (loop (+ pos 3) (if (pair? out) (cdr out) out)))
            ((and (= (+ pos 3) len) (starts-with? "/.."))
             (loop len (cons "/" (if (pair? out) (cdr out) out))))
            ((or (string=? (rem) ".") (string=? (rem) ".."))
             (loop len out))
            (else
             (let* ((start (if (char=? (string-ref path pos) #\/) (+ pos 1) pos))
                    (next (string-index-char path #\/ start len))
                    (seg-end (or next len)))
               (loop seg-end (cons (substring path pos seg-end) out))))))))

    (define (merge-paths base-uri rel-path)
      (let ((bp (or (uri-path base-uri) "")))
        (if (and (uri-host base-uri) (string=? bp ""))
            (string-append "/" rel-path)
            (let ((last-slash
                    (let loop ((i (- (string-length bp) 1)))
                      (cond
                        ((< i 0) #f)
                        ((char=? (string-ref bp i) #\/) i)
                        (else (loop (- i 1)))))))
              (if last-slash
                  (string-append (substring bp 0 (+ last-slash 1)) rel-path)
                  rel-path)))))

    (define (uri-resolve base ref)
      (let ((b (if (string? base) (string->uri base) base))
            (r (if (string? ref) (string->uri ref) ref)))
        (cond
          ((uri-scheme r)
           (%make-uri (uri-scheme r) (uri-userinfo r) (uri-host r) (uri-port r)
                      (remove-dot-segments (or (uri-path r) ""))
                      (uri-query r) (uri-fragment r)))
          ((uri-host r)
           (%make-uri (uri-scheme b) (uri-userinfo r) (uri-host r) (uri-port r)
                      (remove-dot-segments (or (uri-path r) ""))
                      (uri-query r) (uri-fragment r)))
          ((string=? (or (uri-path r) "") "")
           (%make-uri (uri-scheme b) (uri-userinfo b) (uri-host b) (uri-port b)
                      (uri-path b)
                      (or (uri-query r) (uri-query b))
                      (uri-fragment r)))
          (else
           (let* ((rp (uri-path r))
                  (tpath (if (and (> (string-length rp) 0)
                                  (char=? (string-ref rp 0) #\/))
                             (remove-dot-segments rp)
                             (remove-dot-segments (merge-paths b rp)))))
             (%make-uri (uri-scheme b) (uri-userinfo b) (uri-host b) (uri-port b)
                        tpath (uri-query r) (uri-fragment r)))))))

    ;; ---- Query string alist helpers ----

    (define (split-on-char s ch)
      (let ((len (string-length s)))
        (if (= len 0)
            '()
            (let loop ((start 0) (i 0) (acc '()))
              (cond
                ((= i len) (reverse (cons (substring s start i) acc)))
                ((char=? (string-ref s i) ch)
                 (loop (+ i 1) (+ i 1) (cons (substring s start i) acc)))
                (else (loop start (+ i 1) acc)))))))

    (define (uri-query->alist q)
      (if (or (not q) (string=? q ""))
          '()
          (map (lambda (part)
                 (let ((eq (string-index-char part #\= 0 (string-length part))))
                   (if eq
                       (cons (uri-decode (substring part 0 eq) #t)
                             (uri-decode (substring part (+ eq 1) (string-length part)) #t))
                       (cons (uri-decode part #t) ""))))
               (split-on-char q #\&))))

    (define (alist->uri-query alist)
      (let ((out (open-output-string)))
        (let loop ((xs alist) (first #t))
          (unless (null? xs)
            (unless first (write-char #\& out))
            (let ((k (caar xs)) (v (cdar xs)))
              (write-string (uri-encode (if (symbol? k) (symbol->string k) k) #t) out)
              (when v
                (write-char #\= out)
                (write-string (uri-encode (if (symbol? v) (symbol->string v) v) #t) out)))
            (loop (cdr xs) #f)))
        (get-output-string out)))))
