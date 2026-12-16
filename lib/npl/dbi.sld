;; (npl dbi) — Driver-Agnostic Database Interface.
;;
;; Provides a unified connection, prepared-statement, query, and transaction
;; API over registered backend drivers (such as (npl dbi sqlite3)).
(define-library (npl dbi)
  (export dbi-register-driver!
          dbi-driver
          dbi-drivers
          make-dbi-driver
          dbi-driver?
          dbi-driver-name
          dbi-open
          dbi-close
          dbi-connection?
          dbi-connection-open?
          dbi-connection-driver
          dbi-exec
          dbi-prepare
          dbi-statement?
          dbi-finalize
          dbi-bind!
          dbi-step
          dbi-column-names
          dbi-query
          dbi-query-all
          dbi-query-one
          dbi-query-alist
          dbi-changes
          dbi-last-insert-id
          dbi-with-connection
          dbi-with-transaction)
  (import (scheme base)
          (scheme case-lambda))
  (begin
    ;; ---- Driver Descriptor & Registry ----

    (define-record-type <dbi-driver>
      (make-dbi-driver name open-fn close-fn exec-fn prepare-fn
                       finalize-fn bind-fn step-fn colnames-fn
                       changes-fn last-id-fn)
      dbi-driver?
      (name dbi-driver-name)
      (open-fn %drv-open)
      (close-fn %drv-close)
      (exec-fn %drv-exec)
      (prepare-fn %drv-prepare)
      (finalize-fn %drv-finalize)
      (bind-fn %drv-bind)
      (step-fn %drv-step)
      (colnames-fn %drv-colnames)
      (changes-fn %drv-changes)
      (last-id-fn %drv-last-id))

    (define *dbi-drivers* '())

    (define (dbi-register-driver! drv)
      (unless (dbi-driver? drv)
        (error 'dbi-register-driver! "expected a dbi-driver" drv))
      (let ((name (dbi-driver-name drv)))
        (set! *dbi-drivers*
              (cons (cons name drv)
                    (let loop ((xs *dbi-drivers*) (acc '()))
                      (cond
                        ((null? xs) (reverse acc))
                        ((eq? (caar xs) name) (loop (cdr xs) acc))
                        (else (loop (cdr xs) (cons (car xs) acc)))))))))

    (define (dbi-driver name)
      (let ((entry (assq name *dbi-drivers*)))
        (and entry (cdr entry))))

    (define (dbi-drivers)
      (map car *dbi-drivers*))

    ;; ---- Connection & Statement Records ----

    (define-record-type <dbi-connection>
      (%make-dbi-connection driver handle open?)
      dbi-connection?
      (driver %conn-driver)
      (handle %conn-handle %conn-set-handle!)
      (open? dbi-connection-open? %conn-set-open!))

    (define-record-type <dbi-statement>
      (%make-dbi-statement conn handle open?)
      dbi-statement?
      (conn %stmt-conn)
      (handle %stmt-handle %stmt-set-handle!)
      (open? %stmt-open? %stmt-set-open!))

    (define (check-conn who c)
      (unless (dbi-connection? c) (error who "expected a dbi-connection" c))
      (unless (dbi-connection-open? c) (error who "database connection is closed" c))
      c)

    (define (check-stmt who s)
      (unless (dbi-statement? s) (error who "expected a dbi-statement" s))
      (unless (%stmt-open? s) (error who "database statement is finalized" s))
      s)

    (define (dbi-connection-driver conn)
      (unless (dbi-connection? conn)
        (error 'dbi-connection-driver "expected a dbi-connection" conn))
      (dbi-driver-name (%conn-driver conn)))

    ;; ---- Core Operations ----

    (define (dbi-open driver-name dsn . opts)
      (let ((drv (dbi-driver driver-name)))
        (unless drv
          (error 'dbi-open "unknown DBI driver (did you import its driver library?)" driver-name))
        (let ((handle (apply (%drv-open drv) dsn opts)))
          (%make-dbi-connection drv handle #t))))

    (define (dbi-close conn)
      (unless (dbi-connection? conn)
        (error 'dbi-close "expected a dbi-connection" conn))
      (when (dbi-connection-open? conn)
        (%conn-set-open! conn #f)
        ((%drv-close (%conn-driver conn)) (%conn-handle conn))
        (%conn-set-handle! conn #f)))

    (define (dbi-prepare conn sql)
      (check-conn 'dbi-prepare conn)
      (unless (string? sql) (error 'dbi-prepare "expected SQL string" sql))
      (let ((h ((%drv-prepare (%conn-driver conn)) (%conn-handle conn) sql)))
        (%make-dbi-statement conn h #t)))

    (define (dbi-finalize stmt)
      (unless (dbi-statement? stmt)
        (error 'dbi-finalize "expected a dbi-statement" stmt))
      (when (%stmt-open? stmt)
        (%stmt-set-open! stmt #f)
        ((%drv-finalize (%conn-driver (%stmt-conn stmt))) (%stmt-handle stmt))
        (%stmt-set-handle! stmt #f)))

    (define (dbi-bind! stmt params)
      (check-stmt 'dbi-bind! stmt)
      ((%drv-bind (%conn-driver (%stmt-conn stmt))) (%stmt-handle stmt) params))

    (define (dbi-step stmt)
      (check-stmt 'dbi-step stmt)
      ((%drv-step (%conn-driver (%stmt-conn stmt))) (%stmt-handle stmt)))

    (define (dbi-column-names stmt)
      (check-stmt 'dbi-column-names stmt)
      ((%drv-colnames (%conn-driver (%stmt-conn stmt))) (%stmt-handle stmt)))

    (define dbi-exec
      (case-lambda
        ((conn sql)
         (check-conn 'dbi-exec conn)
         (unless (string? sql) (error 'dbi-exec "expected SQL string" sql))
         ((%drv-exec (%conn-driver conn)) (%conn-handle conn) sql))
        ((conn sql params)
         (let ((stmt (dbi-prepare conn sql)))
           (dynamic-wind
             (lambda () #f)
             (lambda ()
               (dbi-bind! stmt params)
               (let loop ()
                 (when (dbi-step stmt) (loop)))
               #t)
             (lambda () (dbi-finalize stmt)))))))

    (define dbi-query-all
      (case-lambda
        ((conn sql) (dbi-query-all conn sql '()))
        ((conn sql params)
         (let ((stmt (dbi-prepare conn sql)))
           (dynamic-wind
             (lambda () #f)
             (lambda ()
               (dbi-bind! stmt params)
               (let loop ((rows '()))
                 (let ((r (dbi-step stmt)))
                   (if r
                       (loop (cons r rows))
                       (reverse rows)))))
             (lambda () (dbi-finalize stmt)))))))

    (define dbi-query dbi-query-all)

    (define dbi-query-one
      (case-lambda
        ((conn sql) (dbi-query-one conn sql '()))
        ((conn sql params)
         (let ((stmt (dbi-prepare conn sql)))
           (dynamic-wind
             (lambda () #f)
             (lambda ()
               (dbi-bind! stmt params)
               (dbi-step stmt))
             (lambda () (dbi-finalize stmt)))))))

    (define dbi-query-alist
      (case-lambda
        ((conn sql) (dbi-query-alist conn sql '()))
        ((conn sql params)
         (let ((stmt (dbi-prepare conn sql)))
           (dynamic-wind
             (lambda () #f)
             (lambda ()
               (dbi-bind! stmt params)
               (let* ((cols (dbi-column-names stmt))
                      (n (vector-length cols)))
                 (let loop ((rows '()))
                   (let ((r (dbi-step stmt)))
                     (if (not r)
                         (reverse rows)
                         (let cloop ((i 0) (acc '()))
                           (if (= i n)
                               (loop (cons (reverse acc) rows))
                               (cloop (+ i 1)
                                      (cons (cons (vector-ref cols i)
                                                  (vector-ref r i))
                                            acc)))))))))
             (lambda () (dbi-finalize stmt)))))))

    (define (dbi-changes conn)
      (check-conn 'dbi-changes conn)
      ((%drv-changes (%conn-driver conn)) (%conn-handle conn)))

    (define (dbi-last-insert-id conn)
      (check-conn 'dbi-last-insert-id conn)
      ((%drv-last-id (%conn-driver conn)) (%conn-handle conn)))

    (define (dbi-with-connection driver-name dsn proc)
      (let ((conn (dbi-open driver-name dsn)))
        (dynamic-wind
          (lambda () #f)
          (lambda () (proc conn))
          (lambda () (dbi-close conn)))))

    (define (dbi-with-transaction conn proc)
      (check-conn 'dbi-with-transaction conn)
      (dbi-exec conn "BEGIN")
      (guard (err
              (else
               (guard (_ (else #f)) (dbi-exec conn "ROLLBACK"))
               (raise err)))
        (let ((res (proc conn)))
          (dbi-exec conn "COMMIT")
          res)))))
