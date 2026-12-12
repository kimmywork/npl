(define (dependency-import-key spec)
  (if (or (raw-form? spec "only") (raw-form? spec "except")
          (raw-form? spec "prefix") (raw-form? spec "rename"))
      (dependency-import-key (car (cdr spec)))
      (library-name-key spec)))

(define (dependency-keys specs)
  (if (null? specs) ()
      (cons (dependency-import-key (car specs)) (dependency-keys (cdr specs)))))

(define (driver-dependencies config)
  (if (driver-get config DRIVER-OUTPUT) (driver-error "--emit=deps uses stdout"))
  (library-set-standard-root! (driver-stdlib config))
  (native-package-set-link-mode! (driver-native-mode config))
  (library-set-strict-r7rs! (driver-get config DRIVER-STRICT-R7RS))
  (let ((files (npl_make_hash_table 3 #f #f 0))
        (source (driver-get config DRIVER-SOURCE)))
    (cell-set! LIBRARY-INPUT-HOOK
      (lambda (key path)
        (npl_hash_table_set files key (cons path (npl_hash_table_ref files key ())))))
    (cell-set! LIBRARY-LOAD-HOOK
      (lambda (key imports)
        (write (cons key (cons (rev (npl_hash_table_ref files key ()))
                               (cons (dependency-keys imports) ()))))
        (newline)))
    (expand-source-program
      (expand-includes (parse-source-file source) (path-dir source) (cons source ()))
      (path-dir source)))
  0)
