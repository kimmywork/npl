;; (npl precis) — RFC 8264 / RFC 8265 / RFC 7622 PRECIS String Preparation & Enforcement.
;;
;; Fail-closed profiles:
;; - 'identifier: IdentifierClass (RFC 8264 §4.2)
;; - 'freeform:   FreeformClass (RFC 8264 §4.3)
;; - 'username:   UsernameCaseMapped (RFC 8265 §3.3 / RFC 7622 §3.3 JID localpart)
;; - 'nickname:   Nickname (RFC 8266: NFKC, whitespace collapse/trim, FreeformClass)
;; - 'opaque:     OpaqueString (RFC 8265 §4.2 / RFC 7622 §3.4 JID resourcepart)
;;
;; Length limits: non-empty and <= 1023 UTF-8 octets (RFC 7622 §3.3.1 / §3.4.1).
(define-library (npl precis)
  (export precis-error? precis-error-reason precis-error-message
          precis-prepare precis-enforce precis-valid?)
  (import (scheme base)
          (scheme char)
          (npl unicode))
  (begin
    (define-record-type <precis-error>
      (make-precis-error reason message)
      precis-error?
      (reason precis-error-reason)
      (message precis-error-message))

    (define (raise-precis reason msg)
      (raise (make-precis-error reason msg)))

    ;; RFC 8264 IdentifierClass: letters, digits, combining marks, ASCII printable 0x21..0x7E
    ;; Disallows spaces, control, format, surrogate, unassigned, private-use, symbols/punct outside ASCII.
    (define (identifier-char-allowed? ch)
      (let ((cp (char->integer ch))
            (gc (char-general-category ch)))
        (cond
          ;; ASCII printable 0x21..0x7E (RFC 8264 §9.11 ASCII7)
          ((and (>= cp #x21) (<= cp #x7E)) #t)
          ;; Letters, marks, decimal digits (LetterDigits §9.1)
          ((memq gc '(Ll Lu Lo Nd Lm Mn Mc)) #t)
          (else #f))))

    ;; RFC 8264 FreeformClass: IdentifierClass + spaces (Zs -> U+0020) + punctuation + symbols
    ;; Still disallows Cc, Cf, Cs, Co, Cn, Zl, Zp.
    (define (freeform-char-allowed? ch)
      (let ((gc (char-general-category ch)))
        (not (memq gc '(Cc Cf Cs Co Cn Zl Zp)))))

    ;; Map non-ASCII spaces (Zs) to U+0020
    (define (map-spaces-to-ascii str)
      (let ((out (open-output-string))
            (n (string-length str)))
        (do ((i 0 (+ i 1))) ((= i n) (get-output-string out))
          (let ((ch (string-ref str i)))
            (if (eq? (char-general-category ch) 'Zs)
                (write-char #\space out)
                (write-char ch out))))))

    ;; Trim leading/trailing ASCII spaces and collapse internal runs to single U+0020
    (define (collapse-spaces str)
      (let ((out (open-output-string))
            (n (string-length str))
            (in-space? #t)
            (pending-space? #f))
        (do ((i 0 (+ i 1))) ((= i n) (get-output-string out))
          (let ((ch (string-ref str i)))
            (if (char=? ch #\space)
                (unless in-space?
                  (set! pending-space? #t)
                  (set! in-space? #t))
                (begin
                  (when pending-space?
                    (write-char #\space out)
                    (set! pending-space? #f))
                  (write-char ch out)
                  (set! in-space? #f)))))))

    (define (check-class str allowed? profile)
      (let ((n (string-length str)))
        (when (= n 0)
          (raise-precis 'empty (string-append "precis (" (symbol->string profile) "): empty string disallowed")))
        (when (> (bytevector-length (string->utf8 str)) 1023)
          (raise-precis 'too-long (string-append "precis (" (symbol->string profile) "): exceeds 1023 UTF-8 octets")))
        (do ((i 0 (+ i 1))) ((= i n))
          (let ((ch (string-ref str i)))
            (unless (allowed? ch)
              (raise-precis 'disallowed-char
                            (string-append "precis (" (symbol->string profile) "): disallowed character U+"
                                           (number->string (char->integer ch) 16))))))))

    (define (check-bidi str profile)
      (unless (string-bidi-safe? str)
        (raise-precis 'bidi
                      (string-append "precis (" (symbol->string profile) "): violates RFC 5893 Bidi rule"))))

    ;; RFC 8265 §3.3 width mapping: map fullwidth/halfwidth (<wide>/<narrow>)
    ;; characters only (U+3000 and U+FF01..U+FFEE), without applying general NFKC
    ;; decompositions such as circled digits (U+2460).
    (define (precis-width-map str)
      (let ((n (string-length str))
            (out (open-output-string)))
        (do ((i 0 (+ i 1))) ((= i n) (get-output-string out))
          (let* ((ch (string-ref str i))
                 (cp (char->integer ch)))
            (if (or (= cp #x3000) (and (>= cp #xFF01) (<= cp #xFFEE)))
                (write-string (string-normalize (string ch) 'nfkc) out)
                (write-char ch out))))))

    (define (precis-prepare profile str)
      (unless (string? str)
        (error "precis-prepare: expected string" str))
      (cond
        ((eq? profile 'identifier)
         (let ((s (string-normalize str 'nfc)))
           (check-class s identifier-char-allowed? 'identifier)
           (check-bidi s 'identifier)
           s))
        ((eq? profile 'freeform)
         (let ((s (string-normalize str 'nfc)))
           (check-class s freeform-char-allowed? 'freeform)
           s))
        ((eq? profile 'username)
         ;; RFC 8265 §3.3 UsernameCaseMapped: width mapping -> lowercase -> NFC -> IdentifierClass -> Bidi
         (let* ((s1 (precis-width-map str))
                (s2 (string-downcase s1))
                (s3 (string-normalize s2 'nfc)))
           (check-class s3 identifier-char-allowed? 'username)
           (check-bidi s3 'username)
           s3))
        ((eq? profile 'nickname)
         ;; RFC 8266 Nickname: space mapping -> collapse/trim -> NFKC -> FreeformClass
         (let* ((s1 (collapse-spaces (map-spaces-to-ascii str)))
                (s2 (string-normalize s1 'nfkc)))
           (check-class s2 freeform-char-allowed? 'nickname)
           s2))
        ((eq? profile 'opaque)
         ;; RFC 8265 §4.2 / RFC 7622 §3.4 OpaqueString: map Zs->0x20 -> NFC -> FreeformClass
         (let* ((s1 (map-spaces-to-ascii str))
                (s2 (string-normalize s1 'nfc)))
           (check-class s2 freeform-char-allowed? 'opaque)
           s2))
        (else
         (error "precis-prepare: unknown PRECIS profile" profile))))

    ;; RFC 8264 §7 / RFC 8266 §2.1: repeatedly apply preparation until output stabilizes
    ;; (initial pass + up to 3 additional passes for nickname stabilization).
    (define (precis-enforce profile str)
      (let loop ((prev (precis-prepare profile str)) (remaining 3))
        (let ((next (precis-prepare profile prev)))
          (cond
            ((string=? prev next) next)
            ((> remaining 1) (loop next (- remaining 1)))
            (else (raise-precis 'not-idempotent "precis-enforce: profile output is not idempotent"))))))

    (define (precis-valid? profile str)
      (and (string? str)
           (guard (_ (else #f))
             (precis-enforce profile str)
             #t)))))
