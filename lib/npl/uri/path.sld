;; (npl uri path) — SRFI 275 Basic Paths.
(define-library (npl uri path)
  (export empty-path
          empty-absolute-path
          build-path
          list->relative-path
          list->absolute-path
          string->path
          string->relative-path
          string->absolute-path
          path?
          path-string?
          relative-path?
          (rename uri-path-absolute? absolute-path?)
          empty-path?
          rfc3987-path-rootless?
          rfc3987-path-noscheme?
          rfc3987-path-abempty?
          rfc3987-path-absolute?
          path-length
          path-ref
          path-update
          path=?
          remove-dot-segments
          merge-paths
          path->string
          path-segments
          char-set:path)
  (import (scheme base)
          (scheme case-lambda)
          (npl char-set)
          (only (npl string) string-index string-join))
  (begin
    (define char-set:path
      (char-set-union
        char-set:letter+digit
        (string->char-set "-._~!$&'()*+,;=:@/%")
        (ucs-range->char-set #xA0 #xD800)
        (ucs-range->char-set #xF900 #xFDD0)
        (ucs-range->char-set #xFDF0 #xFFEF)
        (ucs-range->char-set #x10000 #xEFFFF)))

    (define-record-type <uri-path>
      (%make-path abs? segments)
      path?
      (abs? path-abs?)
      (segments path-segs))

    (define empty-path (%make-path #f '()))
    (define empty-absolute-path (%make-path #t '()))

    (define (valid-segment? s)
      (and (string? s)
           (not (string-index s #\/))))

    (define (check-segments who segs)
      (for-each (lambda (s)
                  (unless (valid-segment? s)
                    (error who "invalid path segment" s)))
                segs)
      segs)

    (define (list->relative-path segs)
      (%make-path #f (check-segments 'list->relative-path segs)))

    (define (list->absolute-path segs)
      (%make-path #t (check-segments 'list->absolute-path segs)))

    (define (build-path . args)
      (cond
        ((null? args) empty-path)
        ((and (string? (car args)) (string=? (car args) "/"))
         (list->absolute-path (cdr args)))
        (else
         (list->relative-path args))))

    (define (split-on-slash str start)
      (let ((len (string-length str)))
        (if (= start len)
            '()
            (let loop ((i start) (seg-start start) (acc '()))
              (cond
                ((= i len)
                 (reverse (cons (substring str seg-start len) acc)))
                ((char=? (string-ref str i) #\/)
                 (loop (+ i 1) (+ i 1) (cons (substring str seg-start i) acc)))
                (else (loop (+ i 1) seg-start acc)))))))

    (define (path-string? s)
      (and (string? s)
           (let ((n (string-length s)))
             (let loop ((i 0))
               (or (= i n)
                   (and (char-set-contains? char-set:path (string-ref s i))
                        (loop (+ i 1))))))))

    (define (string->path s)
      (unless (string? s)
        (error 'string->path "expected string" s))
      (let ((len (string-length s)))
        (cond
          ((= len 0) empty-path)
          ((char=? (string-ref s 0) #\/)
           (%make-path #t (split-on-slash s 1)))
          (else
           (%make-path #f (split-on-slash s 0))))))

    (define (string->relative-path s)
      (let ((p (string->path s)))
        (when (path-abs? p)
          (error 'string->relative-path "expected relative path" s))
        p))

    (define (string->absolute-path s)
      (let ((p (string->path s)))
        (unless (path-abs? p)
          (error 'string->absolute-path "expected absolute path" s))
        p))

    (define (relative-path? p)
      (and (path? p) (not (path-abs? p))))

    (define (uri-path-absolute? p)
      (and (path? p) (path-abs? p)))

    (define (empty-path? p)
      (and (path? p) (not (path-abs? p)) (null? (path-segs p))))

    (define (rfc3987-path-abempty? p)
      (and (path? p) (or (empty-path? p) (path-abs? p))))

    (define (rfc3987-path-absolute? p)
      (and (path? p) (path-abs? p)
           (or (null? (path-segs p))
               (not (string=? (car (path-segs p)) "")))))

    (define (rfc3987-path-rootless? p)
      (and (path? p) (not (path-abs? p))
           (pair? (path-segs p))
           (not (string=? (car (path-segs p)) ""))))

    (define (rfc3987-path-noscheme? p)
      (and (rfc3987-path-rootless? p)
           (not (string-index (car (path-segs p)) #\:))))

    (define (path-segments p)
      (unless (path? p) (error 'path-segments "expected path" p))
      (path-segs p))

    (define (path-length p)
      (length (path-segments p)))

    (define (path-ref p k)
      (list-ref (path-segments p) k))

    (define (path-update p k seg)
      (unless (path? p) (error 'path-update "expected path" p))
      (unless (valid-segment? seg) (error 'path-update "invalid segment" seg))
      (let loop ((xs (path-segs p)) (i 0) (acc '()))
        (cond
          ((null? xs) (error 'path-update "index out of range" k))
          ((= i k) (%make-path (path-abs? p) (append (reverse acc) (cons seg (cdr xs)))))
          (else (loop (cdr xs) (+ i 1) (cons (car xs) acc))))))

    (define (path=? p1 p2)
      (unless (and (path? p1) (path? p2))
        (error 'path=? "expected paths" p1 p2))
      (and (eq? (path-abs? p1) (path-abs? p2))
           (equal? (path-segs p1) (path-segs p2))))

    (define (path->string p)
      (unless (path? p) (error 'path->string "expected path" p))
      (let ((body (string-join (path-segs p) "/")))
        (if (path-abs? p)
            (string-append "/" body)
            body)))

    ;; RFC 3986 Section 5.2.4 remove_dot_segments over <uri-path>.
    (define (remove-dot-segments p)
      (unless (path? p) (error 'remove-dot-segments "expected path" p))
      (let ((abs? (path-abs? p))
            (segs (path-segs p)))
        (if (null? segs)
            p
            (let loop ((xs segs) (out '()))
              (if (null? xs)
                  (%make-path abs? (reverse out))
                  (let ((seg (car xs))
                        (last? (null? (cdr xs))))
                    (cond
                      ((string=? seg ".")
                       (loop (cdr xs) (if last? (cons "" out) out)))
                      ((string=? seg "..")
                       (let ((popped (if (pair? out) (cdr out) out)))
                         (loop (cdr xs) (if last? (cons "" popped) popped))))
                      (else
                       (loop (cdr xs) (cons seg out))))))))))

    (define (merge-paths base-has-authority? base-path rel-path)
      (unless (and (path? base-path) (path? rel-path))
        (error 'merge-paths "expected paths" base-path rel-path))
      (cond
        ((path-abs? rel-path) rel-path)
        ((and base-has-authority? (empty-path? base-path))
         (%make-path #t (path-segs rel-path)))
        (else
         (let* ((bsegs (path-segs base-path))
                (prefix (if (null? bsegs)
                            '()
                            (reverse (cdr (reverse bsegs))))))
           (%make-path (path-abs? base-path)
                       (append prefix (path-segs rel-path)))))))))
