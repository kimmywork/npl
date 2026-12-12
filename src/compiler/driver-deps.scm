(define (dependency-import-key spec)
  (if (or (raw-form? spec "only") (raw-form? spec "except")
          (raw-form? spec "prefix") (raw-form? spec "rename"))
      (dependency-import-key (car (cdr spec)))
      (library-name-key spec)))

(define (dependency-keys specs)
  (if (null? specs) ()
      (cons (dependency-import-key (car specs)) (dependency-keys (cdr specs)))))

(define (driver-library-keys forms)
  (if (null? forms)
      ()
      (if (library-definition? (car forms))
          (cons (library-name-key (car (cdr (car forms))))
                (driver-library-keys (cdr forms)))
          (driver-library-keys (cdr forms)))))

(define (driver-pure-library? forms)
  (if (pair? forms)
      (if (null? (cdr forms)) (library-definition? (car forms)) #f)
      #f))

(define (driver-dependencies config)
  (if (driver-get config DRIVER-OUTPUT) (driver-error "--emit=deps uses stdout"))
  (library-set-standard-root! (driver-stdlib config))
  (native-package-set-link-mode! (driver-native-mode config))
  (library-set-strict-r7rs! (driver-get config DRIVER-STRICT-R7RS))
  (driver-init-iface-paths!)
  (let* ((files (npl_make_hash_table 3 #f #f 0))
         (source (driver-get config DRIVER-SOURCE))
         (raw-forms
           (expand-includes (parse-source-file source)
                            (path-dir source) (cons source ())))
         (pure-library? (driver-pure-library? raw-forms))
         (inline-keys (if pure-library? () (driver-library-keys raw-forms)))
         (availability '()))
    (cell-set! LIBRARY-INPUT-HOOK
      (lambda (key path)
        (npl_hash_table_set files key (cons path (npl_hash_table_ref files key ())))))
    (cell-set! LIBRARY-AVAILABILITY-HOOK
      (lambda (key available)
        (set! availability (cons (cons key available) availability))))
    (cell-set! LIBRARY-LOAD-HOOK
      (lambda (key imports)
        (if (not (string-member? key inline-keys))
            (begin
              (write (cons key (cons (rev (npl_hash_table_ref files key ()))
                                     (cons (dependency-keys imports) ()))))
              (newline)))))
    (if pure-library?
        (let ((key (library-name-key (car (cdr (car raw-forms))))))
          (record-library-input! key source)
          (expand-module-unit source))
        (expand-source-program raw-forms (path-dir source)))
    (write (cons 'npl-cond-expand-availability
                 (cons (rev availability) ())))
    (newline))
  0)
