;; Differential expect fixture for (npl alloc arena), (npl dbi)/(npl dbi sqlite3),
;; and (npl log) across native (nplc, statically linked) and REPL (npli, FFI .so).
(define (report name value) (write (list name value)) (newline))

;; 1. (npl alloc arena): bump arena + mark/rewind + UAF guard + slab pool
(with-arena 64
  (lambda (a)
    (let ((s (arena-alloc a 24 16)))
      (arena-u8-set! s 0 42)
      (arena-i32-set! s 4 -12345)
      (arena-i64-set! s 8 9876543210)
      (arena-copy-in! s 16 #u8(1 2 3 4))
      (let* ((aligned (= 0 (modulo (arena-slice-address s) 16)))
             (u8v (arena-u8-ref s 0))
             (i32v (arena-i32-ref s 4))
             (i64v (arena-i64-ref s 8))
             (bvv (arena-copy-out s 16 4))
             (m (arena-mark a))
             (used0 (arena-used a)))
        (arena-alloc a 128 8)
        (arena-rewind! a m)
        (let ((uaf-guarded (guard (e (else (error-object? e)))
                             (arena-u8-ref s 0)
                             #f)))
          (report 'arena (list aligned u8v i32v i64v bvv (= used0 (arena-used a)) uaf-guarded)))))))

(with-pool 16 2
  (lambda (p)
    (let* ((b1 (pool-alloc p))
           (b2 (pool-alloc p))
           (b3 (pool-alloc p)))
      (arena-i32-set! b1 0 77)
      (pool-free! p b1)
      (let ((b4 (pool-alloc p)))
        (report 'pool (list (pool-capacity p)
                            (not b3)
                            (= 2 (pool-used p))
                            (= 0 (arena-i32-ref b4 0))))))))

;; 2. (npl dbi) + (npl dbi sqlite3): CRUD, types, and transaction rollback
(dbi-with-connection 'sqlite3 ":memory:"
  (lambda (conn)
    (dbi-exec conn "CREATE TABLE t (id INTEGER PRIMARY KEY, name TEXT, raw BLOB)")
    (dbi-exec conn "INSERT INTO t (name, raw) VALUES (?, ?)" (list "alpha" #u8(0 255)))
    (dbi-with-transaction conn
      (lambda (c)
        (dbi-exec c "INSERT INTO t (name, raw) VALUES (?, ?)" (list "beta" #u8()))))
    (unless (guard (e ((and (error-object? e)
                            (string=? (error-object-message e) "abort"))
                       #t)
                      (else (raise e)))
              (dbi-with-transaction conn
                (lambda (c)
                  (dbi-exec c "INSERT INTO t (name, raw) VALUES (?, ?)"
                            (list "rolled" #u8(9)))
                  (unless (dbi-query-one c "SELECT name FROM t WHERE name = ?"
                                         (list "rolled"))
                    (error "rolled row missing"))
                  (error "abort")))
              #f)
      (error "transaction returned without abort"))
    (report 'dbi (list (sqlite3-available?)
                       (dbi-query-alist conn "SELECT id, name, raw FROM t ORDER BY id")))))

;; 3. (npl log): child logger, level filter, and JSON output parsed by (npl json)
(let* ((out (open-output-string))
       (root (make-logger "app" 'warn (list (make-port-log-handler out log-format-json)) '((env . "prod"))))
       (child (logger-child root "db" 'env "staging")))
  (logger-log child 'info "ignored")
  (logger-log child 'error "failed\nline2" 'code 500 'ok #f)
  (let* ((parsed (string->json (get-output-string out)))
         (get (lambda (k) (cdr (assq k parsed)))))
    (report 'log (list (get 'level) (get 'logger) (get 'msg) (get 'env) (get 'code) (get 'ok)))))
