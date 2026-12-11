(define-library (npl lsp transport)
  (export lsp-read-message
          lsp-write-message
          lsp-reply
          lsp-reply-error
          lsp-notify
          lsp-alist-ref)
  (import (scheme base)
          (scheme char)
          (scheme write)
          (npl json))
  (begin
    (define (lsp-alist-ref key alist default)
      (if (list? alist)
          (let ((pair (assq key alist)))
            (if pair (cdr pair) default))
          default))

    (define (string-ci-prefix? prefix s)
      (let ((plen (string-length prefix))
            (slen (string-length s)))
        (and (>= slen plen)
             (let loop ((i 0))
               (or (= i plen)
                   (and (char-ci=? (string-ref prefix i) (string-ref s i))
                        (loop (+ i 1))))))))

    (define (read-header-line port)
      (let loop ((acc '()))
        (let ((b (read-u8 port)))
          (cond
            ((eof-object? b)
             (if (null? acc) b (utf8->string (apply bytevector (reverse acc)))))
            ((= b 10)
             (let ((bytes (if (and (pair? acc) (= (car acc) 13))
                              (reverse (cdr acc))
                              (reverse acc))))
               (utf8->string (apply bytevector bytes))))
            (else (loop (cons b acc)))))))

    (define (read-exact-bytes port n)
      (let ((bv (make-bytevector n 0)))
        (let loop ((offset 0))
          (if (>= offset n)
              bv
              (let ((got (read-bytevector! bv port offset n)))
                (if (eof-object? got)
                    #f
                    (loop (+ offset got))))))))

    (define (lsp-read-message port)
      (let loop ((content-length #f))
        (let ((line (read-header-line port)))
          (cond
            ((eof-object? line) #f)
            ((= (string-length line) 0)
             (if (and content-length (>= content-length 0))
                 (let ((bv (read-exact-bytes port content-length)))
                   (and bv (string->json (utf8->string bv))))
                 #f))
            ((string-ci-prefix? "Content-Length:" line)
             (let* ((rest (substring line 15 (string-length line)))
                    (trimmed (let trim ((i 0))
                               (if (and (< i (string-length rest))
                                        (char-whitespace? (string-ref rest i)))
                                   (trim (+ i 1))
                                   (substring rest i (string-length rest))))))
               (loop (string->number trimmed))))
            (else (loop content-length))))))

    (define (lsp-write-message port obj)
      (let* ((body (json->string obj))
             (bv (string->utf8 body))
             (hdr (string-append "Content-Length: "
                                 (number->string (bytevector-length bv))
                                 "\r\n\r\n"))
             (hbv (string->utf8 hdr)))
        (write-bytevector hbv port)
        (write-bytevector bv port)
        (flush-output-port port)))

    (define (lsp-reply port id result)
      (lsp-write-message port
        (list (cons 'jsonrpc "2.0")
              (cons 'id id)
              (cons 'result result))))

    (define (lsp-reply-error port id code message)
      (lsp-write-message port
        (list (cons 'jsonrpc "2.0")
              (cons 'id id)
              (cons 'error (list (cons 'code code)
                                 (cons 'message message))))))

    (define (lsp-notify port method params)
      (lsp-write-message port
        (list (cons 'jsonrpc "2.0")
              (cons 'method method)
              (cons 'params params))))))
