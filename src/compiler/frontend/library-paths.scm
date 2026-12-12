(define LIBRARY-INPUT-HOOK (cell #f))
(define LIBRARY-LOAD-HOOK (cell #f))
(define LIBRARY-MAP (cell #f))

(define (record-library-input! key path)
  (if (cell-get LIBRARY-INPUT-HOOK) ((cell-get LIBRARY-INPUT-HOOK) key path)))

(define (library-map-path key entries)
  (cond
    ((null? entries) #f)
    ((string=? (datum-string-text (car (car entries))) key)
     (datum-string-text (car (cdr (car entries)))))
    (else (library-map-path key (cdr entries)))))

(define (library-path-for-key key)
  (if (not (cell-get LIBRARY-MAP))
      (let ((path (get-environment-variable "NPL_PROJECT_MAP")))
        (cell-set! LIBRARY-MAP (if (and path (> (string-length path) 0))
                                  (parse-source-file path) ()))))
  (let ((mapped (library-map-path key (cell-get LIBRARY-MAP))))
    (if mapped mapped
        (string-append
          (if (library-installed-key? key)
              (cell-get LIBRARY-STANDARD-ROOT)
              (cell-get LIBRARY-ROOT))
          (string-append key ".sld")))))
