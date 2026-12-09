;; Pure-NPL path manipulation utilities included by (npl fs).
;; Reuses path-separator?, path-join, path-normalize, and path-absolute? from (npl util).

(define (strip-trailing-seps path)
  (let ((len (string-length path)))
    (let loop ((i (- len 1)))
      (cond
        ((<= i 0) (substring path 0 (+ i 1)))
        ((and (cond-expand
                (windows (and (= i 2) (char=? (string-ref path 1) #\:)))
                (else #f))
              (path-separator? (string-ref path i)))
         (substring path 0 (+ i 1)))
        ((path-separator? (string-ref path i))
         (loop (- i 1)))
        (else (substring path 0 (+ i 1)))))))

(define (last-sep-index path)
  (let loop ((i (- (string-length path) 1)))
    (cond
      ((< i 0) #f)
      ((path-separator? (string-ref path i)) i)
      (else (loop (- i 1))))))

(define (path-dirname path)
  (let ((trimmed (strip-trailing-seps path)))
    (let ((sep (last-sep-index trimmed)))
      (cond
        ((not sep) ".")
        ((= sep 0) (substring trimmed 0 1))
        ((cond-expand
           (windows (and (= sep 2) (char=? (string-ref trimmed 1) #\:)))
           (else #f))
         (substring trimmed 0 3))
        (else (substring trimmed 0 sep))))))

(define (path-basename path)
  (let ((trimmed (strip-trailing-seps path)))
    (let ((sep (last-sep-index trimmed)))
      (if (not sep)
          trimmed
          (substring trimmed (+ sep 1) (string-length trimmed))))))

(define (path-split path)
  (let ((len (string-length path)))
    (let loop ((start 0) (i 0) (acc '()))
      (cond
        ((= i len)
         (let ((part (substring path start i)))
           (reverse (if (string=? part "") acc (cons part acc)))))
        ((path-separator? (string-ref path i))
         (let ((part (substring path start i)))
           (loop (+ i 1) (+ i 1)
                 (cond
                   ((and (= i 0) (null? acc)) (cons "/" acc))
                   ;; A drive-letter absolute path has a root of its own:
                   ;; `C:\a\b` splits to `("C:\\" "a" "b")`, not
                   ;; `("C:" "a" "b")`, so joining the parts back gives the
                   ;; same absolute path. `C:foo` (drive-relative) keeps
                   ;; `"C:"` because it names a directory on that drive.
                   ((and (cond-expand
                           (windows (and (= i 2) (char=? (string-ref path 1) #\:)))
                           (else #f))
                         (null? acc))
                    (cons (substring path 0 3) acc))
                   ((string=? part "") acc)
                   (else (cons part acc))))))
        (else (loop start (+ i 1) acc))))))

(define (path-extension path)
  (let* ((base (path-basename path))
         (len (string-length base)))
    (let loop ((i (- len 1)))
      (cond
        ((<= i 0) #f)
        ((char=? (string-ref base i) #\.)
         (substring base (+ i 1) len))
        (else (loop (- i 1)))))))

(define (path-replace-extension path new-ext)
  (let* ((trimmed (strip-trailing-seps path))
         (base (path-basename trimmed))
         (blen (string-length base))
         (plen (string-length trimmed))
         (prefix-len (- plen blen))
         (dot (let loop ((i (- blen 1)))
                (cond
                  ((<= i 0) #f)
                  ((char=? (string-ref base i) #\.) i)
                  (else (loop (- i 1))))))
         (stem (if dot
                   (substring trimmed 0 (+ prefix-len dot))
                   trimmed)))
    (cond
      ((or (not new-ext) (string=? new-ext "")) stem)
      ((char=? (string-ref new-ext 0) #\.) (string-append stem new-ext))
      (else (string-append stem "." new-ext)))))
