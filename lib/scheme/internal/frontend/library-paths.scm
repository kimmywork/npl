(define LIBRARY-INPUT-HOOK (cell #f))
(define LIBRARY-LOAD-HOOK (cell #f))
(define LIBRARY-MAP (cell #f))
(define LIBRARY-PACKAGE-CONTEXT (cell #f))

(define (record-library-input! key path)
  (if (cell-get LIBRARY-INPUT-HOOK) ((cell-get LIBRARY-INPUT-HOOK) key path)))

(define (library-map-ensure!)
  (if (not (cell-get LIBRARY-MAP))
      (let ((path (get-environment-variable "NPL_PROJECT_MAP")))
        (cell-set! LIBRARY-MAP
          (if (and path (> (string-length path) 0))
              (parse-source-file path)
              ()))))
  (cell-get LIBRARY-MAP))

(define (library-replace-backslashes path i len start acc)
  (cond
    ((>= i len)
     (if (null? acc)
         path
         (let ((tail (if (< start len) (cons (substring path start len) acc) acc)))
           (let loop ((parts tail) (res ""))
             (if (null? parts)
                 res
                 (loop (cdr parts) (string-append (car parts) res)))))))
    ((and (npl_platform_feature "windows") (= (string-byte-ref path i) 92))
     (let ((acc1 (if (> i start) (cons (substring path start i) acc) acc)))
       (library-replace-backslashes path (+ i 1) len (+ i 1) (cons "/" acc1))))
    (else
     (library-replace-backslashes path (+ i 1) len start acc))))

(define (library-normalize-path-key path)
  (if (npl_platform_feature "windows")
      (let* ((slashed (library-replace-backslashes path 0 (string-length path) 0 ()))
             (len (string-length slashed))
             (lowered
              (if (and (>= len 2)
                       (= (string-byte-ref slashed 1) 58)
                       (>= (string-byte-ref slashed 0) 65)
                       (<= (string-byte-ref slashed 0) 90))
                  (string-append
                    (npl_make_string 1 (integer->char (+ (string-byte-ref slashed 0) 32)))
                    (substring slashed 1 len))
                  slashed)))
        (library-strip-trailing-sep lowered))
      (library-strip-trailing-sep path)))

(define (library-strip-trailing-sep path)
  (let ((len (string-length path)))
    (if (and (> len 1) (path-separator-byte? (string-byte-ref path (- len 1))))
        (library-strip-trailing-sep (substring path 0 (- len 1)))
        path)))

(define (library-path-under? candidate dir)
  (let ((c (library-normalize-path-key candidate))
        (d (library-normalize-path-key dir)))
    (let ((clen (string-length c)) (dlen (string-length d)))
      (cond
        ((= clen dlen) (string=? c d))
        ((> clen dlen)
         (and (string=? (substring c 0 dlen) d)
              (path-separator-byte? (string-byte-ref c dlen))))
        (else #f)))))

(define (library-map-has-packages? entries)
  (cond
    ((null? entries) #f)
    ((string=? (datum-string-text (car (car entries))) "npl-pkg-visible") #t)
    (else (library-map-has-packages? (cdr entries)))))

(define (library-map-root entries)
  (cond
    ((null? entries) #f)
    ((string=? (datum-string-text (car (car entries))) "npl-pkg-root")
     (datum-string-text (car (cdr (car entries)))))
    (else (library-map-root (cdr entries)))))

(define (library-map-visible-entries pkg entries)
  (cond
    ((null? entries) #f)
    ((and (string=? (datum-string-text (car (car entries))) "npl-pkg-visible")
          (string=? (library-normalize-path-key
                      (datum-string-text (car (cdr (car entries)))))
                    (library-normalize-path-key pkg)))
     (cdr (cdr (car entries))))
    (else (library-map-visible-entries pkg (cdr entries)))))

(define (library-map-owner-for-base base entries best)
  (if (null? entries)
      best
      (let ((row (car entries)))
        (if (string=? (datum-string-text (car row)) "npl-pkg-visible")
            (let ((pkg (datum-string-text (car (cdr row)))))
              (if (and (library-path-under? base pkg)
                       (or (not best)
                           (> (string-length pkg) (string-length best))))
                  (library-map-owner-for-base base (cdr entries) pkg)
                  (library-map-owner-for-base base (cdr entries) best)))
            (library-map-owner-for-base base (cdr entries) best)))))

(define (library-owner-package-for-base base)
  (let ((entries (library-map-ensure!)))
    (if (library-map-has-packages? entries)
        (library-map-owner-for-base base entries #f)
        #f)))

(define (library-current-package entries)
  (let ((ctx (cell-get LIBRARY-PACKAGE-CONTEXT)))
    (if ctx ctx (library-map-root entries))))

(define (library-map-path key entries)
  (cond
    ((null? entries) #f)
    ((let ((tag (datum-string-text (car (car entries)))))
       (and (not (string=? tag "npl-pkg-root"))
            (not (string=? tag "npl-pkg-visible"))
            (string=? tag key)))
     (datum-string-text (car (cdr (car entries)))))
    (else (library-map-path key (cdr entries)))))

(define (library-fallback-path key)
  (string-append
    (if (library-installed-key? key)
        (cell-get LIBRARY-STANDARD-ROOT)
        (cell-get LIBRARY-ROOT))
    (string-append key ".sld")))

(define (library-path-for-key key)
  (let ((entries (library-map-ensure!)))
    (if (library-map-has-packages? entries)
        (let ((pkg (library-current-package entries)))
          (let ((visible (if pkg (library-map-visible-entries pkg entries) #f))
                (private-path
                  (if pkg
                      (string-append (library-strip-trailing-sep pkg)
                        (string-append "/lib/" (string-append key ".sld")))
                      #f)))
            (let ((mapped (if visible (library-map-path key visible) #f))
                  (has-private (and private-path (file-exists? private-path))))
              (cond
                ((and mapped has-private
                      (not (string=? (library-normalize-path-key mapped)
                                     (library-normalize-path-key private-path))))
                 (fatal (string-append
                          "private library conflicts with visible public library: "
                          key)))
                (mapped mapped)
                (has-private private-path)
                (else (library-fallback-path key))))))
        (let ((mapped (library-map-path key entries)))
          (if mapped mapped (library-fallback-path key))))))

(define (library-check-cached-visibility! key found)
  (let ((entries (library-map-ensure!)))
    (if (not (library-map-has-packages? entries))
        found
        (let ((path (library-path-for-key key))
              (base (library-entry-base found)))
          (cond
            ((and (null? (library-entry-form found)) (= (string-length base) 0))
             found)
            ((string=? (library-normalize-path-key (path-dir path))
                       (library-normalize-path-key base))
             found)
            ((file-exists? path)
             (fatal (string-append
                      "conflicting library files for: " key)))
            ((or (library-path-under? base (cell-get LIBRARY-STANDARD-ROOT))
                 (let ((owner (library-map-owner-for-base base entries #f))
                       (pkg (library-current-package entries)))
                   (or (not owner)
                       (and pkg
                            (string=? (library-normalize-path-key owner)
                                      (library-normalize-path-key pkg))))))
             found)
            (else
             (fatal (string-append
                      "library not visible in current package: " key))))))))

(define (with-library-package-context base thunk)
  (let ((owner (library-owner-package-for-base base)))
    (if (not owner)
        (thunk)
        (let ((previous (cell-get LIBRARY-PACKAGE-CONTEXT)))
          (dynamic-wind
            (lambda () (cell-set! LIBRARY-PACKAGE-CONTEXT owner))
            thunk
            (lambda () (cell-set! LIBRARY-PACKAGE-CONTEXT previous)))))))
