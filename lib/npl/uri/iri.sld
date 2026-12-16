;; (npl uri iri) — SRFI 275 Internationalized Resource Identifiers (RFC 3987).
(define-library (npl uri iri)
  (export string->iri
          string->non-relative-iri
          string->rfc3987-absolute-iri
          get-iri
          get-non-relative-iri
          get-rfc3987-absolute-iri
          empty-iri
          iri?
          relative-iri?
          non-relative-iri?
          rfc3987-absolute-iri?
          iri=?
          iri->string
          iri-scheme
          iri-user
          iri-host
          iri-port
          iri-authority
          iri-username+password
          iri-path
          iri-query
          iri-fragment
          update-iri-scheme
          update-iri-user
          update-iri-host
          update-iri-port
          update-iri-authority
          update-iri-path
          update-iri-query
          update-iri-fragment
          iri-path-segment-ref
          iri-path-segment-update
          char-set:iri
          char-set:iri-unreserved
          char-set:ucschar
          char-set:iri-private
          char-set:gen-delims
          char-set:sub-delims
          char-set:reserved
          char-set:scheme
          char-set:iri-userinfo
          char-set:iri-reg-name
          char-set:iri-segment
          char-set:iri-query
          char-set:iri-fragment
          ;; Internal constructor shared with (npl uri rfc3986) / (npl uri normalize)
          %make-iri)
  (import (scheme base)
          (scheme char)
          (scheme case-lambda)
          (npl char-set)
          (npl uri path)
          (only (npl string) string-index))
  (begin
    ;; ---- RFC 3986 / 3987 Character Sets ----

    (define char-set:gen-delims (string->char-set ":/?#[]@"))
    (define char-set:sub-delims (string->char-set "!$&'()*+,;="))
    (define char-set:reserved (char-set-union char-set:gen-delims char-set:sub-delims))
    (define char-set:scheme
      (char-set-union char-set:letter+digit (string->char-set "+-.")))

    (define char-set:ucschar
      (char-set-union
        (ucs-range->char-set #xA0 #xD800)
        (ucs-range->char-set #xF900 #xFDD0)
        (ucs-range->char-set #xFDF0 #xFFEF)
        (ucs-range->char-set #x10000 #xEFFFF)))

    (define char-set:iri-private
      (char-set-union
        (ucs-range->char-set #xE000 #xF900)
        (ucs-range->char-set #xF0000 #xFFFFE)
        (ucs-range->char-set #x100000 #x10FFFE)))

    (define char-set:iri-unreserved
      (char-set-union char-set:letter+digit (string->char-set "-._~") char-set:ucschar))

    (define char-set:pct (char-set #\%))

    (define char-set:iri-userinfo
      (char-set-union char-set:iri-unreserved char-set:sub-delims (char-set #\: #\%)))

    (define char-set:iri-reg-name
      (char-set-union char-set:iri-unreserved char-set:sub-delims char-set:pct))

    (define char-set:iri-segment
      (char-set-union char-set:iri-unreserved char-set:sub-delims (string->char-set ":@%")))

    (define char-set:iri-query
      (char-set-union char-set:iri-segment char-set:iri-private (string->char-set "/?")))

    (define char-set:iri-fragment
      (char-set-union char-set:iri-segment (string->char-set "/?")))

    (define char-set:iri
      (char-set-union char-set:iri-unreserved char-set:reserved char-set:iri-private char-set:pct))

    ;; ---- Record ----

    (define-record-type <iri>
      (%make-iri scheme user host port path query fragment)
      iri?
      (scheme iri-scheme)
      (user iri-user)
      (host iri-host)
      (port iri-port)
      (path iri-path)
      (query iri-query)
      (fragment iri-fragment))

    (define empty-iri (%make-iri #f #f #f #f empty-path #f #f))

    ;; ---- Parsing (RFC 3986 / 3987 grammar) ----

    (define (valid-scheme? s)
      (and (string? s)
           (> (string-length s) 0)
           (char-set-contains? char-set:letter (string-ref s 0))
           (let loop ((i 1))
             (or (= i (string-length s))
                 (and (char-set-contains? char-set:scheme (string-ref s i))
                      (loop (+ i 1)))))))

    (define (valid-ipv6? inner)
      ;; Strict RFC 3986 IPv6 validation (reject >1 '::', >8 groups, >4 hex digits).
      (let ((len (string-length inner)))
        (and (> len 0)
             (let* ((parts
                     (let loop ((i 0) (st 0) (acc '()))
                       (cond
                         ((= i len) (reverse (cons (substring inner st len) acc)))
                         ((char=? (string-ref inner i) #\:)
                          (loop (+ i 1) (+ i 1) (cons (substring inner st i) acc)))
                         (else (loop (+ i 1) st acc)))))
                    (has-dc? (let loop ((i 0) (cnt 0))
                               (cond
                                 ((>= (+ i 1) len) cnt)
                                 ((and (char=? (string-ref inner i) #\:)
                                       (char=? (string-ref inner (+ i 1)) #\:))
                                  (loop (+ i 2) (+ cnt 1)))
                                 (else (loop (+ i 1) cnt))))))
               (and (<= has-dc? 1)
                    (not (and (>= len 3)
                              (let loop ((i 0))
                                (and (<= (+ i 2) (- len 1))
                                     (or (and (char=? (string-ref inner i) #\:)
                                              (char=? (string-ref inner (+ i 1)) #\:)
                                              (char=? (string-ref inner (+ i 2)) #\:))
                                         (loop (+ i 1)))))))
                    (let* ((last-seg (car (reverse parts)))
                           (has-v4? (and (string-index last-seg #\.) #t))
                           (hex-segs (if has-v4? (reverse (cdr (reverse parts))) parts))
                           (v4-ok? (or (not has-v4?)
                                       (let* ((octs
                                               (let lp ((i 0) (st 0) (a '()))
                                                 (cond
                                                   ((= i (string-length last-seg))
                                                    (reverse (cons (substring last-seg st i) a)))
                                                   ((char=? (string-ref last-seg i) #\.)
                                                    (lp (+ i 1) (+ i 1) (cons (substring last-seg st i) a)))
                                                   (else (lp (+ i 1) st a))))))
                                         (and (= (length octs) 4)
                                              (let lp ((os octs))
                                                (or (null? os)
                                                    (let ((n (string->number (car os))))
                                                      (and n (exact-integer? n) (<= 0 n 255)
                                                           (lp (cdr os))))))))))
                           (non-empty
                            (let lp ((xs hex-segs) (c 0))
                              (cond
                                ((null? xs) c)
                                ((string=? (car xs) "") (lp (cdr xs) c))
                                ((and (<= (string-length (car xs)) 4)
                                      (let hl ((j 0))
                                        (or (= j (string-length (car xs)))
                                            (and (char-set-contains? char-set:hex-digit
                                                                     (string-ref (car xs) j))
                                                 (hl (+ j 1))))))
                                 (lp (cdr xs) (+ c 1)))
                                (else #f)))))
                      (and v4-ok? non-empty
                           (let ((total (+ non-empty (if has-v4? 2 0))))
                             (if (= has-dc? 1)
                                 (< total 8)
                                 (= total 8))))))))))

    (define (parse-iri-authority auth)
      (let* ((at (string-index auth #\@))
             (user (and at (substring auth 0 at)))
             (hostport (if at (substring auth (+ at 1) (string-length auth)) auth))
             (hlen (string-length hostport)))
        (if (and (> hlen 0) (char=? (string-ref hostport 0) #\[))
            (let ((rb (string-index hostport #\])))
              (unless rb (error 'string->iri "unclosed IP-literal bracket" auth))
              (let ((ip-inner (substring hostport 1 rb))
                    (rest (substring hostport (+ rb 1) hlen)))
                (unless (valid-ipv6? ip-inner)
                  (error 'string->iri "invalid IP-literal" auth))
                (cond
                  ((string=? rest "")
                   (values user (substring hostport 0 (+ rb 1)) #f))
                  ((char=? (string-ref rest 0) #\:)
                   (let ((pstr (substring rest 1 (string-length rest))))
                     (if (string=? pstr "")
                         (values user (substring hostport 0 (+ rb 1)) #f)
                         (let ((p (string->number pstr)))
                           (unless (and p (exact-integer? p) (>= p 0))
                             (error 'string->iri "invalid port" pstr))
                           (values user (substring hostport 0 (+ rb 1)) p)))))
                  (else (error 'string->iri "unexpected trailing characters after IP-literal" auth)))))
            (let ((colon (string-index hostport #\:)))
              (if colon
                  (let ((host (substring hostport 0 colon))
                        (pstr (substring hostport (+ colon 1) hlen)))
                    (if (string=? pstr "")
                        (values user host #f)
                        (let ((p (string->number pstr)))
                          (unless (and p (exact-integer? p) (>= p 0))
                            (error 'string->iri "invalid port" pstr))
                          (values user host p))))
                  (values user hostport #f))))))

    (define (string->iri s)
      (unless (string? s) (error 'string->iri "expected string" s))
      (let* ((len (string-length s))
             (hash (string-index s #\#))
             (before-frag (if hash (substring s 0 hash) s))
             (frag (and hash (substring s (+ hash 1) len)))
             (qmark (string-index before-frag #\?))
             (before-query (if qmark (substring before-frag 0 qmark) before-frag))
             (query (and qmark (substring before-frag (+ qmark 1) (string-length before-frag))))
             (colon (string-index before-query #\:))
             (slash (string-index before-query #\/))
             (has-scheme? (and colon (or (not slash) (< colon slash))
                               (valid-scheme? (substring before-query 0 colon))))
             (scheme (and has-scheme? (substring before-query 0 colon)))
             (hier (if has-scheme?
                       (substring before-query (+ colon 1) (string-length before-query))
                       before-query))
             (hlen (string-length hier)))
        (if (and (>= hlen 2)
                 (char=? (string-ref hier 0) #\/)
                 (char=? (string-ref hier 1) #\/))
            (let* ((after-slashes (substring hier 2 hlen))
                   (pslash (string-index after-slashes #\/))
                   (auth-str (if pslash (substring after-slashes 0 pslash) after-slashes))
                   (path-str (if pslash (substring after-slashes pslash (string-length after-slashes)) "")))
              (let-values (((user host port) (parse-iri-authority auth-str)))
                (%make-iri scheme user host port (string->path path-str) query frag)))
            (%make-iri scheme #f #f #f (string->path hier) query frag))))

    (define (relative-iri? x)
      (and (iri? x) (not (iri-scheme x))))

    (define (non-relative-iri? x)
      (and (iri? x) (string? (iri-scheme x))))

    (define (rfc3987-absolute-iri? x)
      (and (non-relative-iri? x) (not (iri-fragment x))))

    (define (string->non-relative-iri s)
      (let ((i (string->iri s)))
        (unless (non-relative-iri? i)
          (error 'string->non-relative-iri "expected non-relative IRI" s))
        i))

    (define (string->rfc3987-absolute-iri s)
      (let ((i (string->iri s)))
        (unless (rfc3987-absolute-iri? i)
          (error 'string->rfc3987-absolute-iri "expected RFC 3987 absolute IRI" s))
        i))

    (define (read-iri-token port)
      (let ((out (open-output-string)))
        (let loop ()
          (let ((ch (peek-char port)))
            (if (or (eof-object? ch) (char-whitespace? ch))
                (get-output-string out)
                (begin (write-char (read-char port) out) (loop)))))))

    (define get-iri
      (case-lambda
        (() (get-iri (current-input-port)))
        ((port) (string->iri (read-iri-token port)))))

    (define get-non-relative-iri
      (case-lambda
        (() (get-non-relative-iri (current-input-port)))
        ((port) (string->non-relative-iri (read-iri-token port)))))

    (define get-rfc3987-absolute-iri
      (case-lambda
        (() (get-rfc3987-absolute-iri (current-input-port)))
        ((port) (string->rfc3987-absolute-iri (read-iri-token port)))))

    (define (iri=? a b)
      (unless (and (iri? a) (iri? b))
        (error 'iri=? "expected IRIs" a b))
      (and (equal? (iri-scheme a) (iri-scheme b))
           (equal? (iri-user a) (iri-user b))
           (equal? (iri-host a) (iri-host b))
           (equal? (iri-port a) (iri-port b))
           (path=? (iri-path a) (iri-path b))
           (equal? (iri-query a) (iri-query b))
           (equal? (iri-fragment a) (iri-fragment b))))

    (define (iri->string i)
      (unless (iri? i) (error 'iri->string "expected IRI" i))
      (let ((out (open-output-string)))
        (when (iri-scheme i)
          (write-string (iri-scheme i) out)
          (write-char #\: out))
        (when (iri-host i)
          (write-string "//" out)
          (when (iri-user i)
            (write-string (iri-user i) out)
            (write-char #\@ out))
          (write-string (iri-host i) out)
          (when (iri-port i)
            (write-char #\: out)
            (write-string (number->string (iri-port i)) out)))
        (write-string (path->string (iri-path i)) out)
        (when (iri-query i)
          (write-char #\? out)
          (write-string (iri-query i) out))
        (when (iri-fragment i)
          (write-char #\# out)
          (write-string (iri-fragment i) out))
        (get-output-string out)))

    (define (iri-authority i)
      (values (iri-user i) (iri-host i) (iri-port i)))

    (define (iri-username+password i)
      (let ((u (iri-user i)))
        (if (not u)
            (values #f #f)
            (let ((colon (string-index u #\:)))
              (if colon
                  (values (substring u 0 colon)
                          (substring u (+ colon 1) (string-length u)))
                  (values u #f))))))

    ;; ---- Persistent Setters ----

    (define (update-iri-scheme i val)
      (when (and val (not (valid-scheme? val)))
        (error 'update-iri-scheme "invalid scheme" val))
      (%make-iri val (iri-user i) (iri-host i) (iri-port i)
                 (iri-path i) (iri-query i) (iri-fragment i)))

    (define (update-iri-user i val)
      (when (and val (not (iri-host i)))
        (error 'update-iri-user "cannot set user without host" i))
      (%make-iri (iri-scheme i) val (iri-host i) (iri-port i)
                 (iri-path i) (iri-query i) (iri-fragment i)))

    (define (update-iri-host i val)
      (if val
          (%make-iri (iri-scheme i) (iri-user i) val (iri-port i)
                     (iri-path i) (iri-query i) (iri-fragment i))
          (%make-iri (iri-scheme i) #f #f #f
                     (iri-path i) (iri-query i) (iri-fragment i))))

    (define (update-iri-port i val)
      (when (and val (not (iri-host i)))
        (error 'update-iri-port "cannot set port without host" i))
      (when (and val (not (and (exact-integer? val) (>= val 0))))
        (error 'update-iri-port "invalid port" val))
      (%make-iri (iri-scheme i) (iri-user i) (iri-host i) val
                 (iri-path i) (iri-query i) (iri-fragment i)))

    (define (update-iri-authority i user host port)
      (when (and (not host) (or user port))
        (error 'update-iri-authority "cannot set user or port without host"))
      (%make-iri (iri-scheme i) user host port
                 (iri-path i) (iri-query i) (iri-fragment i)))

    (define (update-iri-path i val)
      (unless (path? val) (error 'update-iri-path "expected path" val))
      (%make-iri (iri-scheme i) (iri-user i) (iri-host i) (iri-port i)
                 val (iri-query i) (iri-fragment i)))

    (define (update-iri-query i val)
      (%make-iri (iri-scheme i) (iri-user i) (iri-host i) (iri-port i)
                 (iri-path i) val (iri-fragment i)))

    (define (update-iri-fragment i val)
      (%make-iri (iri-scheme i) (iri-user i) (iri-host i) (iri-port i)
                 (iri-path i) (iri-query i) val))

    (define (iri-path-segment-ref i k)
      (path-ref (iri-path i) k))

    (define (iri-path-segment-update i k seg)
      (update-iri-path i (path-update (iri-path i) k seg)))))
