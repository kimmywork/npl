;; (npl idna) — RFC 3492 Punycode & UTS#46 / IDNA2008 Non-Transitional Domain Mapping.
;;
;; Scope:
;; - Full RFC 3492 Punycode encode/decode with overflow & malformed-input checks.
;; - Label splitting on U+002E / U+3002 / U+FF0E / U+FF61, case folding, NFC,
;;   ASCII LDH / hyphen rules (no leading/trailing '-', no '--' at pos 2-3 except xn--),
;;   label <= 63 octets, total <= 253 octets, empty label rejection,
;;   RFC 5893 Bidi Rule check via (npl unicode).
(define-library (npl idna)
  (export punycode-encode punycode-decode
          domain->ascii domain->unicode idna-valid?)
  (import (scheme base)
          (scheme char)
          (npl unicode))
  (begin
    ;; ---- RFC 3492 Punycode ----
    (define P-BASE 36)
    (define P-TMIN 1)
    (define P-TMAX 26)
    (define P-SKEW 38)
    (define P-DAMP 700)
    (define P-INITIAL-BIAS 72)
    (define P-INITIAL-N 128)

    (define (adapt delta numpoints first?)
      (let* ((d (if first? (quotient delta P-DAMP) (quotient delta 2)))
             (d (+ d (quotient d numpoints))))
        (let loop ((d d) (k 0))
          (if (<= d (quotient (* (- P-BASE P-TMIN) P-TMAX) 2))
              (+ k (quotient (* (+ (- P-BASE P-TMIN) 1) d) (+ d P-SKEW)))
              (loop (quotient d (- P-BASE P-TMIN)) (+ k P-BASE))))))

    (define (encode-digit d)
      (integer->char (if (< d 26) (+ d 97) (+ (- d 26) 48))))

    (define (decode-digit c)
      (let ((cp (char->integer c)))
        (cond
          ((and (>= cp 48) (<= cp 57))  (+ (- cp 48) 26))
          ((and (>= cp 65) (<= cp 90))  (- cp 65))
          ((and (>= cp 97) (<= cp 122)) (- cp 97))
          (else #f))))

    (define (punycode-encode str)
      (unless (string? str) (error "punycode-encode: expected string" str))
      (let* ((len (string-length str))
             (cps (let ((v (make-vector len)))
                    (do ((i 0 (+ i 1))) ((= i len) v)
                      (vector-set! v i (char->integer (string-ref str i))))))
             (out (open-output-string))
             (b 0))
        ;; Copy basic (< 0x80) code points
        (do ((i 0 (+ i 1))) ((= i len))
          (let ((cp (vector-ref cps i)))
            (when (< cp 128)
              (write-char (integer->char cp) out)
              (set! b (+ b 1)))))
        (when (> b 0) (write-char #\- out))
        (let loop ((n P-INITIAL-N) (delta 0) (bias P-INITIAL-BIAS) (h b))
          (if (= h len)
              (get-output-string out)
              (let ((m (let mloop ((i 0) (best #x110000))
                         (if (= i len)
                             best
                             (let ((cp (vector-ref cps i)))
                               (mloop (+ i 1) (if (and (>= cp n) (< cp best)) cp best)))))))
                (let ((delta (+ delta (* (- m n) (+ h 1))))
                      (n m))
                  (let iloop ((i 0) (delta delta) (bias bias) (h h))
                    (if (= i len)
                        (loop (+ n 1) (+ delta 1) bias h)
                        (let ((cp (vector-ref cps i)))
                          (cond
                            ((< cp n)
                             (iloop (+ i 1) (+ delta 1) bias h))
                            ((= cp n)
                             ;; Emit variable-length integer delta
                             (let qloop ((q delta) (k P-BASE))
                               (let ((t (cond
                                          ((<= k bias) P-TMIN)
                                          ((>= k (+ bias P-TMAX)) P-TMAX)
                                          (else (- k bias)))))
                                 (if (< q t)
                                     (write-char (encode-digit q) out)
                                     (begin
                                       (write-char (encode-digit (+ t (remainder (- q t) (- P-BASE t)))) out)
                                       (qloop (quotient (- q t) (- P-BASE t)) (+ k P-BASE))))))
                             (let ((nbias (adapt delta (+ h 1) (= h b))))
                               (iloop (+ i 1) 0 nbias (+ h 1))))
                            (else (iloop (+ i 1) delta bias h))))))))))))

    (define (punycode-decode str)
      (unless (string? str) (error "punycode-decode: expected string" str))
      (let* ((len (string-length str))
             (delim (let loop ((i (- len 1)))
                      (cond ((< i 0) -1)
                            ((char=? (string-ref str i) #\-) i)
                            (else (loop (- i 1))))))
             (out '()))
        ;; Copy basic code points before last '-'
        (do ((i 0 (+ i 1))) ((>= i delim))
          (let ((cp (char->integer (string-ref str i))))
            (when (>= cp 128)
              (error "punycode-decode: non-ASCII basic code point" str))
            (set! out (cons cp out))))
        (set! out (reverse out))
        (let ((in-idx (if (>= delim 0) (+ delim 1) 0)))
          (let loop ((n P-INITIAL-N) (i 0) (bias P-INITIAL-BIAS) (pos in-idx) (chars out) (clen (length out)))
            (if (>= pos len)
                (list->string (map integer->char chars))
                (let ((oldi i))
                  (let dloop ((w 1) (k P-BASE) (i i) (pos pos))
                    (when (>= pos len)
                      (error "punycode-decode: truncated punycode sequence" str))
                    (let ((digit (decode-digit (string-ref str pos))))
                      (unless digit
                        (error "punycode-decode: invalid punycode digit" (string-ref str pos)))
                      (let* ((i (+ i (* digit w)))
                             (t (cond
                                  ((<= k bias) P-TMIN)
                                  ((>= k (+ bias P-TMAX)) P-TMAX)
                                  (else (- k bias)))))
                        (if (< digit t)
                            (let* ((nbias (adapt (- i oldi) (+ clen 1) (= oldi 0)))
                                   (n (+ n (quotient i (+ clen 1))))
                                   (idx (remainder i (+ clen 1))))
                              (when (or (> n #x10FFFF) (and (>= n #xD800) (<= n #xDFFF)))
                                (error "punycode-decode: invalid decoded code point" n))
                              ;; Insert n at position idx
                              (let ((nchars
                                      (let ins ((xs chars) (j 0) (acc '()))
                                        (if (= j idx)
                                            (append (reverse acc) (cons n xs))
                                            (ins (cdr xs) (+ j 1) (cons (car xs) acc))))))
                                (loop n (+ idx 1) nbias (+ pos 1) nchars (+ clen 1))))
                            (dloop (* w (- P-BASE t)) (+ k P-BASE) i (+ pos 1))))))))))))

    ;; ---- IDNA / UTS#46 Label Processing ----
    (define (idna-dot? ch)
      (let ((cp (char->integer ch)))
        (or (= cp #x2E) (= cp #x3002) (= cp #xFF0E) (= cp #xFF61))))

    (define (split-labels str)
      (let ((len (string-length str)))
        (let loop ((i 0) (start 0) (acc '()))
          (cond
            ((= i len) (reverse (cons (substring str start i) acc)))
            ((idna-dot? (string-ref str i))
             (loop (+ i 1) (+ i 1) (cons (substring str start i) acc)))
            (else (loop (+ i 1) start acc))))))

    (define (all-ascii? str)
      (let ((len (string-length str)))
        (let loop ((i 0))
          (cond
            ((= i len) #t)
            ((< (char->integer (string-ref str i)) 128) (loop (+ i 1)))
            (else #f)))))

    (define (ascii-ldh-valid? label)
      (let ((n (string-length label)))
        (and (> n 0)
             (<= n 63)
             (not (char=? (string-ref label 0) #\-))
             (not (char=? (string-ref label (- n 1)) #\-))
             (let loop ((i 0))
               (if (= i n)
                   #t
                   (let ((cp (char->integer (string-ref label i))))
                     (if (or (and (>= cp 97) (<= cp 122)) ;; a-z
                             (and (>= cp 48) (<= cp 57))  ;; 0-9
                             (= cp 45))                    ;; -
                         (loop (+ i 1))
                         #f)))))))

    (define (has-prefix-ci? s pfx)
      (and (>= (string-length s) (string-length pfx))
           (string=? (string-downcase (substring s 0 (string-length pfx))) pfx)))


    ;; RFC 5892 Appendix A.1 (ZWNJ U+200C) and A.2 (ZWJ U+200D) ContextJ rules
    (define (contextj-valid? label i cp)
      (let ((n (string-length label)))
        (cond
          ((= cp #x200D)
           ;; A.2 ZWJ: must be immediately preceded by Virama (CCC == 9)
           (and (> i 0) (= (char-combining-class (string-ref label (- i 1))) 9)))
          ((= cp #x200C)
           ;; A.1 ZWNJ: either preceded by Virama (CCC == 9), OR
           ;; RegExpMatch: ((Joining_Type:{L,D})(Joining_Type:T)*) ZWNJ ((Joining_Type:T)*(Joining_Type:{R,D}))
           (or (and (> i 0) (= (char-combining-class (string-ref label (- i 1))) 9))
               (and
                 ;; Scan backward skipping T, must find L or D
                 (let back ((j (- i 1)))
                   (and (>= j 0)
                        (let ((jt (char-joining-type (string-ref label j))))
                          (cond
                            ((eq? jt 'T) (back (- j 1)))
                            ((or (eq? jt 'L) (eq? jt 'D)) #t)
                            (else #f)))))
                 ;; Scan forward skipping T, must find R or D
                 (let fwd ((j (+ i 1)))
                   (and (< j n)
                        (let ((jt (char-joining-type (string-ref label j))))
                          (cond
                            ((eq? jt 'T) (fwd (+ j 1)))
                            ((or (eq? jt 'R) (eq? jt 'D)) #t)
                            (else #f))))))))
          (else #t))))

    (define (validate-unicode-label label)
      (let ((n (string-length label)))
        (when (= n 0) (error "idna: empty domain label"))
        (when (or (char=? (string-ref label 0) #\-)
                  (char=? (string-ref label (- n 1)) #\-))
          (error "idna: label cannot start or end with hyphen" label))
        (when (and (>= n 4)
                   (char=? (string-ref label 2) #\-)
                   (char=? (string-ref label 3) #\-))
          (error "idna: invalid '--' at positions 3-4" label))
        (when (memq (char-general-category (string-ref label 0)) '(Mn Mc Me))
          (error "idna: label cannot start with combining mark" label))
        (do ((i 0 (+ i 1))) ((= i n))
          (let* ((ch (string-ref label i))
                 (gc (char-general-category ch)))
            (let ((cp (char->integer ch)))
              (when (and (memq gc '(Cc Cf Cs Co Cn Zs Zl Zp))
                         (not (= cp #x200C))
                         (not (= cp #x200D)))
                (error "idna: disallowed character in label" ch))
              (when (or (= cp #x200C) (= cp #x200D))
                (unless (contextj-valid? label i cp)
                  (error "idna: ContextJ rule violated for ZWJ/ZWNJ" label))))))
        (unless (string-bidi-safe? label)
          (error "idna: label violates RFC 5893 Bidi rule" label))))

    (define (label-has-rtl? label)
      (let ((n (string-length label)))
        (let loop ((i 0))
          (and (< i n)
               (or (memq (char-bidi-class (string-ref label i)) '(R AL AN))
                   (loop (+ i 1)))))))

    ;; RFC 5893 §2 Rules 1, 5, 6 for an LTR label inside a Bidi domain.
    (define (ltr-label-bidi-valid? label)
      (let ((n (string-length label)))
        (and (> n 0)
             (eq? (char-bidi-class (string-ref label 0)) 'L)
             (let loop ((i 0) (last-non-nsm #f))
               (if (= i n)
                   (and (memq last-non-nsm '(L EN)) #t)
                   (let ((c (char-bidi-class (string-ref label i))))
                     (and (memq c '(L EN ES CS ET ON BN NSM))
                          (loop (+ i 1) (if (eq? c 'NSM) last-non-nsm c)))))))))

    (define (validate-bidi-domain! u-labels)
      (when (let loop ((xs u-labels))
              (and (pair? xs)
                   (or (label-has-rtl? (car xs)) (loop (cdr xs)))))
        (for-each
          (lambda (u)
            (let ((ok (if (label-has-rtl? u)
                          (string-bidi-safe? u)
                          (ltr-label-bidi-valid? u))))
              (unless ok
                (error "idna: label violates RFC 5893 Bidi rule in bidi domain" u))))
          u-labels)))

    (define (uts46-prepare str who)
      (let ((mapped (string-uts46-map str)))
        (unless mapped
          (error (string-append who ": contains UTS #46 disallowed character") str))
        (string-normalize mapped 'nfc)))

    ;; Returns (values ascii-label u-label) for a single prepared label.
    (define (convert-label raw-label)
      (let ((mapped (uts46-prepare raw-label "domain->ascii")))
        (when (= (string-length mapped) 0)
          (error "domain->ascii: empty label"))
        (cond
          ((has-prefix-ci? mapped "xn--")
           ;; Reject oversized A-label BEFORE Punycode decoding
           (when (> (string-length mapped) 63)
             (error "domain->ascii: label exceeds 63 octets" mapped))
           ;; Validate A-label by decoding to U-label and re-encoding
           (let* ((payload (substring mapped 4 (string-length mapped)))
                  (u (punycode-decode payload)))
             ;; RFC 5890 §2.3.2.1: decoded U-label must contain at least one non-ASCII char
             (when (all-ascii? u)
               (error "domain->ascii: A-label decodes to ASCII only" mapped))
             ;; UTS #46: decoded U-label characters must be valid/deviation without mapping or removal
             (let ((check-map (string-uts46-map u)))
               (unless (and check-map (string=? check-map u))
                 (error "domain->ascii: decoded A-label contains disallowed or unmapped UTS #46 characters" mapped)))
             (validate-unicode-label u)
             (unless (string=? (string-normalize u 'nfc) u)
               (error "domain->ascii: A-label does not decode to NFC" mapped))
             (let ((re-enc (string-append "xn--" (punycode-encode u))))
               (unless (string=? re-enc mapped)
                 (error "domain->ascii: non-canonical A-label" mapped))
               (values mapped u))))
          ((all-ascii? mapped)
           (when (and (>= (string-length mapped) 4)
                      (char=? (string-ref mapped 2) #\-)
                      (char=? (string-ref mapped 3) #\-))
             (error "domain->ascii: invalid '--' at positions 3-4" mapped))
           (unless (ascii-ldh-valid? mapped)
             (error "domain->ascii: invalid ASCII LDH label" mapped))
           (values mapped mapped))
          (else
           (validate-unicode-label mapped)
           ;; Safe pre-encoding bound: each scalar yields >= 1 ASCII octet plus "xn--"
           (when (> (+ 4 (string-length mapped)) 63)
             (error "domain->ascii: encoded label exceeds 63 octets" mapped))
           (let ((alabel (string-append "xn--" (punycode-encode mapped))))
             (unless (<= (string-length alabel) 63)
               (error "domain->ascii: encoded label exceeds 63 octets" alabel))
             (values alabel mapped))))))

    (define (join-with-dots xs)
      (if (null? xs)
          ""
          (let ((out (open-output-string)))
            (write-string (car xs) out)
            (for-each (lambda (s) (write-char #\. out) (write-string s out)) (cdr xs))
            (get-output-string out))))

    (define (convert-domain domain who)
      (unless (string? domain) (error (string-append who ": expected string") domain))
      (when (= (string-length domain) 0)
        (error (string-append who ": empty domain")))
      (let* ((prepared (uts46-prepare domain who))
             (labels (split-labels prepared)))
        (let loop ((rest labels) (a-acc '()) (u-acc '()))
          (if (null? rest)
              (let* ((a-labels (reverse a-acc))
                     (u-labels (reverse u-acc))
                     (ascii-dom (join-with-dots a-labels)))
                (validate-bidi-domain! u-labels)
                (when (> (string-length ascii-dom) 253)
                  (error (string-append who ": domain exceeds 253 octets") ascii-dom))
                (values ascii-dom (join-with-dots u-labels)))
              (let-values (((a u) (convert-label (car rest))))
                (loop (cdr rest) (cons a a-acc) (cons u u-acc)))))))

    (define (domain->ascii domain)
      (let-values (((a _u) (convert-domain domain "domain->ascii")))
        a))

    (define (domain->unicode domain)
      (let-values (((_a u) (convert-domain domain "domain->unicode")))
        u))

    (define (idna-valid? domain)
      (and (string? domain)
           (guard (_ (else #f))
             (domain->ascii domain)
             #t)))))
