;; (npl uri normalize) — SRFI 275 URI/IRI conversion, resolution, relativization, and normalization.
(define-library (npl uri normalize)
  (export iri->uri
          uri->iri
          resolve-iri
          relativize-iri
          resolve-uri
          relativize-uri
          normalize-iri-case
          normalize-iri-escape
          normalize-iri-path
          normalize-uri-case
          normalize-uri-escape
          normalize-uri-path)
  (import (scheme base)
          (scheme char)
          (npl char-set)
          (npl ascii)
          (npl uri path)
          (npl uri iri)
          (npl uri rfc3986)
          (npl uri utils))
  (begin
    (define (upper-pct-hex str)
      (let ((n (string-length str))
            (out (open-output-string)))
        (let loop ((i 0))
          (cond
            ((= i n) (get-output-string out))
            ((and (char=? (string-ref str i) #\%) (< (+ i 2) n))
             (write-char #\% out)
             (write-char (ascii-upcase (string-ref str (+ i 1))) out)
             (write-char (ascii-upcase (string-ref str (+ i 2))) out)
             (loop (+ i 3)))
            (else
             (write-char (string-ref str i) out)
             (loop (+ i 1)))))))

    (define (ascii-downcase-str str)
      (let* ((n (string-length str))
             (out (make-string n)))
        (let loop ((i 0))
          (if (= i n)
              out
              (begin
                (string-set! out i (ascii-downcase (string-ref str i)))
                (loop (+ i 1)))))))

    (define (map-path-segments p fn)
      (let ((segs (map fn (path-segments p))))
        (if (absolute-path? p)
            (list->absolute-path segs)
            (list->relative-path segs))))

    (define (normalize-iri-case i)
      (%make-iri
        (and (iri-scheme i) (ascii-downcase-str (iri-scheme i)))
        (and (iri-user i) (upper-pct-hex (iri-user i)))
        (and (iri-host i) (upper-pct-hex (ascii-downcase-str (iri-host i))))
        (iri-port i)
        (map-path-segments (iri-path i) upper-pct-hex)
        (and (iri-query i) (upper-pct-hex (iri-query i)))
        (and (iri-fragment i) (upper-pct-hex (iri-fragment i)))))

    (define (normalize-uri-case u)
      (normalize-iri-case u))

    (define (norm-comp str unreserved-cs allowed-cs)
      (and str
           (let ((decoded (decode-string str (char-set-complement unreserved-cs))))
             (encode-string decoded (char-set-complement allowed-cs)))))

    (define (normalize-iri-escape i)
      (%make-iri
        (iri-scheme i)
        (norm-comp (iri-user i) char-set:iri-unreserved char-set:iri-userinfo)
        (norm-comp (iri-host i) char-set:iri-unreserved char-set:iri-reg-name)
        (iri-port i)
        (map-path-segments (iri-path i)
                           (lambda (s) (norm-comp s char-set:iri-unreserved char-set:iri-segment)))
        (norm-comp (iri-query i) char-set:iri-unreserved char-set:iri-query)
        (norm-comp (iri-fragment i) char-set:iri-unreserved char-set:iri-fragment)))

    (define (normalize-uri-escape u)
      (%make-iri
        (iri-scheme u)
        (norm-comp (iri-user u) char-set:uri-unreserved char-set:uri-userinfo)
        (norm-comp (iri-host u) char-set:uri-unreserved char-set:uri-reg-name)
        (iri-port u)
        (map-path-segments (iri-path u)
                           (lambda (s) (norm-comp s char-set:uri-unreserved char-set:uri-segment)))
        (norm-comp (iri-query u) char-set:uri-unreserved char-set:uri-query)
        (norm-comp (iri-fragment u) char-set:uri-unreserved char-set:uri-fragment)))

    (define (normalize-iri-path i)
      (if (relative-iri? i)
          i
          (update-iri-path i (remove-dot-segments (iri-path i)))))

    (define (normalize-uri-path u)
      (normalize-iri-path u))

    (define (iri->uri i)
      (let ((non-ascii (char-set-complement char-set:ascii)))
        (%make-iri
          (iri-scheme i)
          (and (iri-user i) (encode-string (iri-user i) non-ascii))
          (and (iri-host i) (encode-string (iri-host i) non-ascii))
          (iri-port i)
          (map-path-segments (iri-path i) (lambda (s) (encode-string s non-ascii)))
          (and (iri-query i) (encode-string (iri-query i) non-ascii))
          (and (iri-fragment i) (encode-string (iri-fragment i) non-ascii)))))

    (define (uri->iri u)
      (let ((keep (char-set-complement char-set:ucschar)))
        (%make-iri
          (iri-scheme u)
          (and (iri-user u) (decode-string (iri-user u) keep))
          (and (iri-host u) (decode-string (iri-host u) keep))
          (iri-port u)
          (map-path-segments (iri-path u) (lambda (s) (decode-string s keep)))
          (and (iri-query u) (decode-string (iri-query u) keep))
          (and (iri-fragment u) (decode-string (iri-fragment u) keep)))))

    ;; RFC 3986 Section 5.2.2 Transform References
    (define (resolve-iri ref base)
      (unless (non-relative-iri? base)
        (error 'resolve-iri "base must be a non-relative IRI" base))
      (cond
        ((iri-scheme ref)
         (update-iri-path ref (remove-dot-segments (iri-path ref))))
        ((iri-host ref)
         (%make-iri (iri-scheme base)
                    (iri-user ref) (iri-host ref) (iri-port ref)
                    (remove-dot-segments (iri-path ref))
                    (iri-query ref)
                    (iri-fragment ref)))
        ((empty-path? (iri-path ref))
         (%make-iri (iri-scheme base)
                    (iri-user base) (iri-host base) (iri-port base)
                    (iri-path base)
                    (or (iri-query ref) (iri-query base))
                    (iri-fragment ref)))
        (else
         (let ((tpath (if (absolute-path? (iri-path ref))
                          (remove-dot-segments (iri-path ref))
                          (remove-dot-segments
                            (merge-paths (and (iri-host base) #t)
                                         (iri-path base)
                                         (iri-path ref))))))
           (%make-iri (iri-scheme base)
                      (iri-user base) (iri-host base) (iri-port base)
                      tpath
                      (iri-query ref)
                      (iri-fragment ref))))))

    (define (resolve-uri ref base)
      (resolve-iri ref base))

    (define (relativize-iri target base)
      (unless (and (non-relative-iri? target) (non-relative-iri? base))
        (error 'relativize-iri "both target and base must be non-relative IRIs"))
      (if (not (and (equal? (iri-scheme target) (iri-scheme base))
                    (equal? (iri-user target) (iri-user base))
                    (equal? (iri-host target) (iri-host base))
                    (equal? (iri-port target) (iri-port base))))
          target
          (let ((tp (iri-path target))
                (bp (iri-path base)))
            (if (path=? tp bp)
                (%make-iri #f #f #f #f empty-path
                           (if (equal? (iri-query target) (iri-query base)) #f (iri-query target))
                           (iri-fragment target))
                (let* ((tseg (path-segments tp))
                       (bseg (path-segments bp))
                       (bdir (if (null? bseg) '() (reverse (cdr (reverse bseg))))))
                  (let loop ((b bdir) (t tseg))
                    (cond
                      ((and (pair? b) (pair? t) (string=? (car b) (car t)))
                       (loop (cdr b) (cdr t)))
                      (else
                       (let* ((ups (let u ((xs b) (acc '()))
                                     (if (null? xs) acc (u (cdr xs) (cons ".." acc)))))
                              (rel (append ups t))
                              (rp (if (null? rel) empty-path (list->relative-path rel))))
                         (%make-iri #f #f #f #f rp (iri-query target) (iri-fragment target)))))))))))

    (define (relativize-uri target base)
      (relativize-iri target base))))
